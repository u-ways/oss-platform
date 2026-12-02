"""The demo (tasks 7.1 to 7.3) and the end-to-end proof with its evidence snapshot (tasks 6.5 and
6.6), with fake processes, a fake cluster and fake reports."""

from __future__ import annotations

import contextlib
import io
import json
import os
import pathlib
import tempfile
import unittest
from typing import Any
from unittest import mock

import caphelp
import caplib
import demo
import prove
import registry
from caplib import Row

REG = registry.load()


def quiet(fn: Any, *args: Any) -> tuple[Any, str]:
    out = io.StringIO()
    with contextlib.redirect_stdout(out):
        result = fn(*args)
    return result, out.getvalue()


class RunDemoTest(unittest.TestCase):
    def test_no_step_lists_them_all(self) -> None:
        status, text = quiet(demo.main, [])
        self.assertEqual(status, 0)
        for step in demo.STEPS:
            self.assertIn(step, text)

    def test_falco_runs_with_the_terminal_attached(self) -> None:
        seen: list[tuple[list[str], dict[str, Any]]] = []

        def call(argv: list[str], **kwargs: Any) -> int:
            seen.append((argv, kwargs))
            return 0

        self.assertEqual(demo.main(["falco"], call=call), 0)
        argv, kwargs = seen[0]
        self.assertEqual(argv, ["just", "start-falco-demo"])
        for stream in ("stdin", "stdout", "stderr", "capture_output"):
            self.assertNotIn(stream, kwargs)

    def test_cluster_steps_delegate(self) -> None:
        seen: list[list[str]] = []
        demo.main(["auto-abort"], call=lambda argv, **k: seen.append(argv) or 0)
        self.assertEqual(seen, [["just", "run-demo-step", "auto-abort"]])

    def test_unknown_step(self) -> None:
        with self.assertRaises(caplib.UsageError):
            demo.main(["dance"])


class DemoStepTest(unittest.TestCase):
    def test_denials_dry_run_three_manifests_in_a_throwaway_namespace(self) -> None:
        class Denying(caphelp.FakeKube):
            def run(self, *args: str, input: str | None = None, timeout: float = 120) -> caplib.Result:
                self.calls.append(args)
                if args[0] == "apply":
                    return caplib.Result(list(args), 1, "", "admission webhook denied the request: [policy] denied")
                return caplib.Result(list(args), 0, "", "")

        kube = Denying()
        status, text = quiet(demo.demo_denials, kube)
        self.assertEqual(status, 0)
        self.assertEqual(text.count("DENIED"), 3)
        self.assertEqual(kube.calls[0][0], "create")
        self.assertEqual(kube.calls[-1][:2], ("delete", "namespace"))

    def test_teams_reports_the_restore_time(self) -> None:
        class Restoring(caphelp.FakeKube):
            reads = 0

            def get(self, *args: str) -> dict[str, Any] | None:
                Restoring.reads += 1
                labels = {} if Restoring.reads == 2 else {"app.kubernetes.io/managed-by": "oss-platform-teams"}
                return {"metadata": {"labels": labels}}

        clock = iter(range(100))
        status, text = quiet(lambda: demo.demo_teams(Restoring(), sleep=lambda s: None, clock=lambda: float(next(clock))))
        self.assertEqual(status, 0)
        self.assertIn("restored after", text)


def two_releases() -> Any:
    """The simulated drill of test_drill with a previous release (another image) before the recorded one."""
    import test_drill

    class TwoReleases(test_drill.SimulatedDrill):
        def releases(self) -> list[dict[str, Any]]:
            def release(name: str, sha: str) -> dict[str, Any]:
                image = "ghcr.io/u-ways/osp-smoke-api:" + sha
                return {"metadata": {"name": name}, "spec": {"owner": {"componentName": "osp-smoke-api"},
                                                            "workload": {"container": {"image": image}}}}

            return [release("osp-smoke-api-r1", "a" * 40), release("osp-smoke-api-r2", "b" * 40)]

    return TwoReleases()


class ResetTest(unittest.TestCase):
    AUDIENCE = (("OIDC_AUDIENCE", "oss-platform-automation"),)

    def reset(self, drill: Any) -> str:
        drill.load_record()
        drill.snapshot = drill.binding()
        status, text = quiet(demo.demo_reset, drill)
        self.assertEqual(status, 0)
        return str(text)

    def test_the_recorded_release_is_the_paused_canary_over_the_previous_one(self) -> None:
        drill = two_releases()
        text = self.reset(drill)
        previous = ("osp-smoke-api-r1", self.AUDIENCE)
        self.assertEqual(drill.live["spec"]["releaseName"], "osp-smoke-api-r2")
        self.assertEqual(drill.stable, previous)
        self.assertEqual(drill.desired, drill.recorded_tpl)
        now = drill.current()
        self.assertTrue(now.paused_first)
        self.assertEqual((now.canary, now.stable), (str(hash(drill.recorded_tpl)), str(hash(previous))))
        self.assertIn("osp-smoke-api-r2 as the canary over osp-smoke-api-r1", text)
        # the demo's promote step then ends where releases/ says production is
        drill.promote_completes()
        self.assertEqual(drill.stable, drill.recorded_tpl)
        self.assertEqual(drill.live["spec"]["releaseName"], "osp-smoke-api-r2")

    def test_a_single_release_gets_a_marked_canary(self) -> None:
        import test_drill

        drill = test_drill.SimulatedDrill()
        self.reset(drill)
        self.assertTrue(drill.current().paused_first)
        self.assertEqual(drill.live["spec"]["releaseName"], "osp-smoke-api-r2")
        self.assertIn({"key": "FAULT_EVERY", "value": "1000000"}, drill.live["spec"]["workloadOverrides"]["container"]["env"])


class PrepareTest(unittest.TestCase):
    def test_closed_grafana_tunnel_exits_1_and_names_the_command(self) -> None:
        ok = caplib.Result(["x"], 0, "", "")
        status, text = quiet(
            demo.prepare, lambda: ok, lambda name: "connection refused" if name == "grafana" else None, lambda: None, lambda: ok
        )
        self.assertEqual(status, 1)
        self.assertIn("FAIL grafana is not ready (connection refused): run just open-tunnels grafana", text)

    def test_ready(self) -> None:
        ok = caplib.Result(["x"], 0, "", "")
        status, text = quiet(demo.prepare, lambda: ok, lambda name: None, lambda: None, lambda: ok)
        self.assertEqual(status, 0)
        self.assertIn("Ready.", text)
        self.assertIn("fast verify layers (docs, evidence, capstone)", text)

    def test_fast_layers_accept_the_paused_start_state(self) -> None:
        # progressive-delivery fails every production Rollout that is not Healthy, and the reset
        # leaves production paused at step 1 on purpose; the capstone layer accepts that state
        # (test_checks.PausedStartStateTest runs its rows against it).
        verify = {layer.id for layer in REG.select([], "verify")}
        self.assertTrue(set(demo.FAST_LAYERS) <= verify)
        self.assertNotIn("progressive-delivery", demo.FAST_LAYERS)
        self.assertIn("capstone", demo.FAST_LAYERS)


class LatestVerifyTest(unittest.TestCase):
    def write(self, base: pathlib.Path, name: str, layers: list[str], partial: bool = False) -> None:
        folder = base / name
        folder.mkdir()
        rows = [{"layer": layer, "check": f"{layer}.x", "status": "pass"} for layer in layers]
        data = {"kind": "verify", "started": name[:16], "partial": partial, "rows": rows, "result": "PASS", "counts": {}}
        if not name.endswith("old"):
            data["selected"] = layers
        (folder / "report.json").write_text(json.dumps(data), encoding="utf-8")

    def test_a_subset_or_partial_run_never_stands_in_for_the_full_verify(self) -> None:
        every = [layer.id for layer in REG.select([], "verify")]
        with tempfile.TemporaryDirectory() as tmp:
            base = pathlib.Path(tmp)
            self.assertIsNone(demo.full_verify_report(base))
            self.write(base, "20261201T090000Z-verify-old", every)  # an older report without "selected"
            self.write(base, "20261202T090000Z-verify", every)
            self.write(base, "20261202T100000Z-verify", list(demo.FAST_LAYERS))
            self.write(base, "20261202T110000Z-verify", every, partial=True)
            (base / "20261202T120000Z-verify-layers").mkdir()
            found = demo.full_verify_report(base)
        assert found is not None
        self.assertEqual(found[0].parent.name, "20261202T090000Z-verify")


def fake_run_layers(fail: str = "", tokens: list[str] | None = None) -> Any:
    order: list[str] = []

    def run(layers: Any) -> tuple[list[Row], list[Any]]:
        ids = [layer.id for layer in layers]
        order.append(",".join(ids))
        if tokens is not None:
            tokens.append(os.environ.get(prove.TOKEN_ENV, ""))
        rows = [Row(layer.id, check, "fail" if layer.id == fail else "pass") for layer in layers for check in layer.declared]
        return rows, []

    return run, order


class ProveTest(unittest.TestCase):
    def prover(
        self, rebuild: bool = False, confirm: bool = True, fail: str = "", repo: bool = True
    ) -> tuple[prove.Prover, list[str], list[str]]:
        run, order = fake_run_layers(fail)
        recipes: list[str] = []
        prover = prove.Prover(
            REG, rebuild, confirm, run, lambda step: recipes.append(step[0]) or caplib.Result(list(step), 0, "", ""), lambda: repo
        )
        return prover, order, recipes

    def test_phase_order_with_a_platform_only_first_phase(self) -> None:
        prover, order, _ = self.prover()
        self.assertEqual(prover.run(), 0)
        platform = [layer.id for layer in REG.select([]) if layer.platform]
        self.assertEqual(order[0], ",".join(platform))
        self.assertNotIn("capstone", order[0].split(","))
        self.assertEqual(order[1:4], ["golden-path-run", "team-lifecycle", "drill"])
        self.assertNotIn("evidence", order[4].split(","))
        self.assertIn("capstone", order[4].split(","))

    def test_a_failed_proof_phase_stops_the_others_but_not_the_final_verify(self) -> None:
        prover, order, _ = self.prover(fail="golden-path-run")
        self.assertEqual(prover.run(), 1)
        self.assertEqual(len(order), 3)
        self.assertEqual(order[1], "golden-path-run")
        self.assertEqual([p.status for p in prover.phases if p.name in ("team-lifecycle", "drill")], ["fail", "fail"])
        self.assertTrue(any(r.check == "drill.reset-healthy" and "not run" in r.detail for r in prover.rows))

    def test_confirmation_gate(self) -> None:
        with self.assertRaises(caplib.UsageError):
            self.prover(rebuild=True, confirm=False)[0].run()
        with self.assertRaises(caplib.UsageError):
            self.prover(confirm=False, repo=False)[0].run()

    def test_rebuild_order(self) -> None:
        tokens: list[str] = []
        run, order = fake_run_layers(tokens=tokens)
        events: list[str] = []
        counter = iter(range(1, 100))

        def login() -> str:
            events.append("login")
            return f"token-{next(counter)}"

        prover = prove.Prover(
            REG, True, True, run, lambda step: events.append(step[0]) or caplib.Result(list(step), 0, "", ""), lambda: True,
            login=login,
        )
        with mock.patch.dict(os.environ, {prove.TOKEN_ENV: "the operator's stale token"}):
            self.assertEqual(prover.run(), 0)
        self.assertEqual(events[:5], ["delete-cluster", "create-platform", "apply-drill", "apply-releases", "login"])
        self.assertEqual([p.name for p in prover.phases][:5],
                         ["rebuild:delete-cluster", "rebuild:create-platform", "rebuild:apply-drill", "rebuild:apply-releases",
                          "rebuild:login"])
        # every phase, the platform verify first, runs with a token fetched for it from the new secret
        self.assertEqual(len(tokens), len(order))
        self.assertTrue(all(t.startswith("token-") for t in tokens), tokens)
        self.assertEqual(len(set(tokens)), len(tokens))

    def test_a_failed_login_after_the_rebuild_stops_before_the_phases(self) -> None:
        run, order = fake_run_layers()

        def login() -> str:
            raise caplib.CheckFailed("ThunderID gave no token")

        prover = prove.Prover(REG, True, True, run, lambda step: caplib.Result(list(step), 0, "", ""), lambda: True, login=login)
        with mock.patch.dict(os.environ, {}):
            self.assertEqual(prover.run(), 1)
        self.assertEqual(order, [])
        self.assertEqual((prover.phases[-1].name, prover.phases[-1].status), ("rebuild:login", "fail"))

    def test_no_rebuild_keeps_the_operators_own_login(self) -> None:
        tokens: list[str] = []
        run, _ = fake_run_layers(tokens=tokens)
        prover = prove.Prover(REG, False, True, run, lambda step: caplib.Result(list(step), 0, "", ""), lambda: True,
                              login=lambda: "never")
        with mock.patch.dict(os.environ, {}):
            os.environ.pop(prove.TOKEN_ENV, None)
            prover.run()
        self.assertEqual(set(tokens), {""})


def report(result: str = "PASS", partial: bool = False, detail: str = "ok") -> dict[str, Any]:
    rows = [
        {"layer": layer.id, "check": check, "status": "pass", "seconds": 1, "detail": detail}
        for layer in REG.layers
        for check in layer.declared
    ]
    if result == "FAIL":
        rows[0]["status"] = "fail"
    return {
        "kind": "prove",
        "started": "2026-12-02T12:00:00Z",
        "commit": "1a2b3c4",
        "seconds": 3600,
        "result": result,
        "partial": partial,
        "rows": rows,
        "rubric": [],
        "phases": [],
        "_path": "x",
    }


class RecordEvidenceTest(unittest.TestCase):
    def test_refuses_failed_and_partial_runs(self) -> None:
        self.assertEqual(prove.refusal(report(), REG), [])
        self.assertTrue(prove.refusal(report("FAIL"), REG))
        self.assertIn("the run was partial (interrupted)", prove.refusal(report(partial=True), REG))
        skipped = report()
        skipped["rows"] = [r for r in skipped["rows"] if not r["check"].startswith("golden-path-run.")]
        self.assertTrue(any(p.startswith("golden-path-run did not pass") for p in prove.refusal(skipped, REG)))

    def test_home_paths_are_redacted_and_the_self_check_passes(self) -> None:
        env = {"HOME": "/home/alice", "USER": "alice", "OSS_PLATFORM_SERVER": "lab-box"}
        with mock.patch.dict(os.environ, env):
            text, document = prove.render_evidence(report(detail="log at /home/alice/x on lab-box"), {"OPENCHOREO_VERSION": "1.3.3"})
            self.assertNotIn("/home/alice", text)
            self.assertIn("~/x on <server>", text)
            self.assertEqual(caplib.leaks(text + json.dumps(document)), [])

    def test_public_image_and_commit_are_labelled_separately(self) -> None:
        image = "ghcr.io/u-ways/osp-smoke-api"
        commit = "ab" * 20
        markdown, document = prove.render_evidence(report(detail=f"admitted {image}:{commit}"), {})
        labelled = f"{image} (commit {commit})"
        self.assertIn(labelled, markdown)
        self.assertEqual(document["rows"][0]["detail"], f"admitted {labelled}")

    def test_a_planted_home_path_is_refused(self) -> None:
        with tempfile.TemporaryDirectory() as tmp, mock.patch.dict(os.environ, {"HOME": "/home/alice", "USER": "alice"}):
            base = pathlib.Path(tmp)
            (base / "20261202T120000Z-prove").mkdir()
            (base / "20261202T120000Z-prove" / "report.json").write_text(json.dumps(report()), encoding="utf-8")
            md, js = base / "proof.md", base / "proof.json"
            planted = mock.patch.object(prove, "render_evidence", lambda data, versions: ("written by /home/alice", {}))
            with (
                mock.patch.object(prove, "latest_prove", lambda: dict(report(), _path="x")),
                planted,
                mock.patch.object(prove, "EVIDENCE_MD", md),
                mock.patch.object(prove, "EVIDENCE_JSON", js),
            ):
                status, text = quiet(prove.record_main, [])
            self.assertEqual(status, 1)
            self.assertIn("a home directory path", text)
            self.assertFalse(md.exists())


if __name__ == "__main__":
    unittest.main()
