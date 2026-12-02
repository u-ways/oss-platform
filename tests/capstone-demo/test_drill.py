"""The capstone drill (tasks 5.1 and 5.2): the load loop against a local HTTP server, the binding
built from the committed record, the restore table, and the whole drill against a simulated
Rollout (failure at the split, Ctrl+C during the automatic abort, no token)."""

from __future__ import annotations

import collections
import http.server
import json
import os
import threading
import unittest
from collections.abc import Mapping
from typing import Any

import caphelp
import caplib
import canary_drill
import cluster
from canary_drill import Drill, State

RECORD: dict[str, Any] = {
    "apiVersion": "openchoreo.dev/v1alpha1",
    "kind": "ReleaseBinding",
    "metadata": {"name": "osp-smoke-api-production", "namespace": "team-payments"},
    "spec": {
        "owner": {"projectName": "payments", "componentName": "osp-smoke-api"},
        "environment": "production",
        "releaseName": "osp-smoke-api-r2",
        "componentTypeEnvironmentConfigs": {"replicas": 4},
        "workloadOverrides": {"container": {"env": [{"key": "OIDC_AUDIENCE", "value": "oss-platform-automation"}]}},
    },
}


class PureTest(unittest.TestCase):
    def test_fault_override_keeps_the_records_entries(self) -> None:
        built = canary_drill.build_binding(RECORD, env={"FAULT_EVERY": "2"})
        self.assertEqual(
            built["spec"]["workloadOverrides"]["container"]["env"],
            [{"key": "OIDC_AUDIENCE", "value": "oss-platform-automation"}, {"key": "FAULT_EVERY", "value": "2"}],
        )
        self.assertEqual(
            RECORD["spec"]["workloadOverrides"]["container"]["env"], [{"key": "OIDC_AUDIENCE", "value": "oss-platform-automation"}]
        )
        rebound = canary_drill.build_binding(RECORD, release="osp-smoke-api-r1")
        self.assertEqual(rebound["spec"]["releaseName"], "osp-smoke-api-r1")
        self.assertEqual(canary_drill.overrides(rebound), canary_drill.overrides(RECORD))

    def test_restore_table(self) -> None:
        healthy = State("Healthy", None, False, "a", "a", 0, 4)
        paused = State("Paused", 1, False, "b", "a", 1, 3)
        aborted = State("Degraded", 1, True, "b", "a", 0, 4)
        aborted_back = State("Degraded", 1, True, "a", "a", 0, 4)
        self.assertEqual(canary_drill.restore_actions(healthy), [])
        self.assertEqual(canary_drill.restore_actions(paused), ["promote-full"])
        self.assertEqual(canary_drill.restore_actions(aborted), ["retry"])
        self.assertEqual(canary_drill.restore_actions(aborted_back), [])

    def test_state_counts_ready_pods_by_hash(self) -> None:
        rollout = {"status": {"phase": "Paused", "currentStepIndex": 1, "currentPodHash": "c", "stableRS": "s"}}
        ready = {"status": {"conditions": [{"type": "Ready", "status": "True"}]}}
        pods = [{"metadata": {"labels": {"rollouts-pod-template-hash": h}}, **ready} for h in ("c", "s", "s", "s")]
        pods.append({"metadata": {"labels": {"rollouts-pod-template-hash": "s"}, "deletionTimestamp": "x"}, **ready})
        self.assertTrue(canary_drill.state(rollout, pods).paused_first)

    def test_share(self) -> None:
        self.assertEqual(canary_drill.share({"a": 50, "b": 150}, "a"), 0.25)
        self.assertEqual(canary_drill.share({}, "a"), 0.0)


class Handler(http.server.BaseHTTPRequestHandler):
    """Two builds in a 1:3 ratio on /health; /greetings needs a bearer token."""

    count = 0
    lock = threading.Lock()
    seen_tokens: list[str] = []

    def log_message(self, *args: Any) -> None:
        return

    def do_GET(self) -> None:  # noqa: N802 (http.server's name)
        if self.path.endswith("/health"):
            with Handler.lock:
                Handler.count += 1
                build = "canary" if Handler.count % 4 == 0 else "stable"
            self.reply(200, {"status": "UP", "metadata": {"buildSha": build}})
        elif self.headers.get("Authorization", "").startswith("Bearer "):
            Handler.seen_tokens.append(self.headers["Authorization"])
            self.reply(200, {"greeting": "hello"})
        else:
            self.reply(401, {"detail": "missing token"})

    def reply(self, status: int, body: Mapping[str, Any]) -> None:
        data = json.dumps(body).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)


class TrafficTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls) -> None:
        cls.server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Handler)
        cls.thread = threading.Thread(target=cls.server.serve_forever, daemon=True)
        cls.thread.start()

    @classmethod
    def tearDownClass(cls) -> None:
        cls.server.shutdown()
        cls.server.server_close()

    def get(self, host: str, prefix: str, path: str, token: str | None = None) -> cluster.Response:
        headers = {"Authorization": f"Bearer {token}"} if token else {}
        return cluster.request(("127.0.0.1", self.server.server_address[1]), "GET", prefix + path, host=host, headers=headers)

    def test_split_counted_by_build_on_new_connections(self) -> None:
        Handler.count = 0
        traffic = canary_drill.Traffic("production-team-payments.openchoreoapis.localhost", "/osp-smoke-api-http", self.get)
        counts = traffic.identities(200)
        self.assertEqual(counts, collections.Counter({"stable": 150, "canary": 50}))
        self.assertEqual(canary_drill.share(counts, "canary"), 0.25)

    def test_load_loop_sends_the_token_and_it_is_redacted(self) -> None:
        traffic = canary_drill.Traffic("h", "", self.get)
        loop = canary_drill.LoadLoop(traffic, "/greetings/capstone", "secret-token-value", rate=20)
        loop.start(workers=2)
        threading.Event().wait(0.5)
        counts = loop.stop()
        self.assertGreater(counts.get(200, 0), 2)
        self.assertNotIn(401, counts)
        self.assertIn("Bearer secret-token-value", Handler.seen_tokens)
        caplib.add_secret("secret-token-value")
        try:
            self.assertNotIn("secret-token-value", caplib.redact("load with Bearer secret-token-value"))
        finally:
            caplib.clear_secrets()


class SimulatedDrill(Drill):
    """The drill against a simulated Rollout: templates are (release, env) pairs."""

    def __init__(self, split_ok: bool = True, token_ok: bool = True, interrupt_at: str = "") -> None:
        writer = caplib.RowWriter(path="", out=open(os.devnull, "w"))
        super().__init__(caplib.load_settings(), caphelp.FakeKube(), writer, sleep=lambda s: None, token=self.fake_token)
        self.split_ok = split_ok
        self.token_ok = token_ok
        self.interrupt_at = interrupt_at
        self.recorded_tpl = ("osp-smoke-api-r2", (("OIDC_AUDIENCE", "oss-platform-automation"),))
        self.stable = self.recorded_tpl
        self.desired = self.recorded_tpl
        self.aborted = False
        self.applied: list[dict[str, Any]] = []
        self.live = json.loads(json.dumps(RECORD))
        self._traffic = canary_drill.Traffic("h", "", self.fake_get)
        self.calls: list[str] = []

    def fake_token(self) -> str:
        if not self.token_ok:
            raise caplib.CheckFailed("ThunderID gave no token")
        return "token"

    def fake_get(self, host: str, prefix: str, path: str, token: str | None = None) -> cluster.Response:
        if path == "/health":
            canary = self.desired != self.stable and not self.aborted
            share = (self.split_n.__next__() % 4 == 0) if canary and self.split_ok else False
            env = dict(self.desired[1]) if share else dict(self.stable[1])
            return cluster.Response(
                200, json.dumps({"status": "WARN" if "FAULT_EVERY" in env else "UP", "metadata": {"buildSha": "b" * 40}}), {}
            )
        return cluster.Response(200, "{}", {})

    split_n = iter(range(10**6))

    # the cluster
    def load_record(self) -> None:
        self.record = json.loads(json.dumps(RECORD))
        self.recorded = "osp-smoke-api-r2"
        self.record_digest = "d"

    def digest(self) -> str:
        return "d"

    def binding(self) -> dict[str, Any]:
        return json.loads(json.dumps(self.live))

    def releases(self) -> list[dict[str, Any]]:
        return [
            {
                "metadata": {"name": "osp-smoke-api-r2"},
                "spec": {
                    "owner": {"componentName": "osp-smoke-api"},
                    "workload": {"container": {"image": "ghcr.io/u-ways/osp-smoke-api:" + "b" * 40}},
                },
            }
        ]

    def rollout(self) -> dict[str, Any]:
        return {"metadata": {"name": "osp-smoke-api-production-1", "namespace": "dp-ns"}}

    def current(self) -> State:
        canary = str(hash(self.desired))
        stable = str(hash(self.stable))
        if self.aborted:
            return State("Degraded", 1, True, canary, stable, 0, 4)
        if self.desired == self.stable:
            return State("Healthy", None, False, stable, stable, 0, 4)
        return State("Paused", 1, False, canary, stable, 1, 3)

    def apply(self, binding: Mapping[str, Any]) -> None:
        self.applied.append(json.loads(json.dumps(binding)))
        self.live = json.loads(json.dumps(binding))
        spec = binding["spec"]
        env = tuple((e["key"], e["value"]) for e in canary_drill.overrides(binding))
        self.desired = (spec["releaseName"], env)
        if self.aborted and self.desired == self.stable:
            self.aborted = False
        if self.interrupt_at and ("FAULT_EVERY", "2") in env:
            raise canary_drill.Interrupted("SIGINT")

    def recipe(self, *args: str, timeout: float = 600) -> caplib.Result:
        self.calls.append(args[0])
        if args[0] == "promote-rollout":
            self.stable = self.desired
        elif args[0] == "abort-rollout":
            self.aborted = True
        elif args[0] == "apply-release":
            self.apply(self.record)
        return caplib.Result(list(args), 0, "", "")

    def plugin(self, *args: str) -> caplib.Result:
        self.calls.append(" ".join(args))
        if args[0] == "promote":
            self.stable = self.desired
        elif args[0] == "retry":
            self.aborted = False
        return caplib.Result(list(args), 0, "", "")

    def until(self, what: str, predicate: Any, timeout: float = 300, interval: float = 5) -> State:
        if what.startswith("the analysis aborting"):
            self.aborted = True
        got = self.current()
        if not predicate(got):
            raise caplib.CheckFailed(f"{what} not reached ({got})")
        return got


class DrillRunTest(unittest.TestCase):
    def setUp(self) -> None:
        self.kube_items = caphelp.FakeKube.items

        def items(fake: Any, *args: str) -> list[dict[str, Any]]:
            if args and args[0] == "analysisruns.argoproj.io":
                return [{"metadata": {"name": "run-1", "labels": {"rollouts-pod-template-hash": "*"}}, "status": {"phase": "Failed"}}]
            return []

        caphelp.FakeKube.items = items  # type: ignore[method-assign]

    def tearDown(self) -> None:
        caphelp.FakeKube.items = self.kube_items  # type: ignore[method-assign]

    def assert_restored(self, drill: SimulatedDrill) -> None:
        self.assertEqual(drill.stable, drill.recorded_tpl)
        self.assertEqual(drill.desired, drill.recorded_tpl)
        self.assertFalse(drill.aborted)
        self.assertEqual(canary_drill.overrides(drill.live), canary_drill.overrides(RECORD))

    def test_failure_at_the_split_ends_healthy_on_the_recorded_release(self) -> None:
        drill = SimulatedDrill(split_ok=False)
        self.assertEqual(drill.run(), 1)
        self.assertEqual(drill.failed[0], "split-measured")
        self.assert_restored(drill)

    def test_interrupt_during_the_automatic_abort_restores_and_exits_130(self) -> None:
        drill = SimulatedDrill(interrupt_at="auto-abort")
        self.assertEqual(drill.run(), 130)
        self.assert_restored(drill)
        faulty = [b for b in drill.applied if {"key": "FAULT_EVERY", "value": "2"} in canary_drill.overrides(b)]
        self.assertEqual(len(faulty), 1)
        self.assertIn({"key": "OIDC_AUDIENCE", "value": "oss-platform-automation"}, canary_drill.overrides(faulty[0]))

    def test_no_token_fails_before_the_faulty_canary_starts(self) -> None:
        drill = SimulatedDrill(token_ok=False)
        drill.run()
        self.assertIn("auto-abort-on-errors", drill.failed)
        faulty = [b for b in drill.applied if {"key": "FAULT_EVERY", "value": "2"} in canary_drill.overrides(b)]
        self.assertEqual(faulty, [])
        self.assert_restored(drill)


if __name__ == "__main__":
    unittest.main()
