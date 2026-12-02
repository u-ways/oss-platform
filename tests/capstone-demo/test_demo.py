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


def fake_run_layers(fail: str = "") -> Any:
    order: list[str] = []

    def run(layers: Any) -> tuple[list[Row], list[Any]]:
        ids = [layer.id for layer in layers]
        order.append(",".join(ids))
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
        prover, _, recipes = self.prover(rebuild=True)
        prover.run()
        self.assertEqual(recipes, ["delete-cluster", "create-platform", "apply-drill", "apply-releases"])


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
