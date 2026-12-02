"""The row protocol (task 2.4), the layer runner with fake layer commands (task 2.5) and the
delegation hop (task 2.6)."""

from __future__ import annotations

import json
import os
import pathlib
import signal
import subprocess
import tempfile
import textwrap
import threading
import time
import unittest
from typing import Any

import caphelp
import caplib
import registry
import runner


def layer(**changes: Any) -> registry.Layer:
    base: dict[str, Any] = {
        "id": "alpha",
        "mode": "verify",
        "host": "server",
        "command": ["true"],
        "kind": "rows",
        "checks": ["one", "two"],
        "timeout": 30,
    }
    return registry.parse({"layer": [base | changes]}).layers[0]


REGISTRY = registry.parse(
    {
        "layer": [
            {"id": "alpha", "mode": "verify", "host": "server", "command": ["true"], "kind": "rows", "checks": ["one"], "timeout": 5},
            {"id": "drill", "mode": "proof", "host": "server", "command": ["true"], "kind": "rows", "checks": ["x"], "timeout": 5},
        ]
    }
)


class RowsTest(unittest.TestCase):
    def test_valid_malformed_and_absent_rows(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            path = pathlib.Path(tmp, "rows.jsonl")
            self.assertEqual(caplib.parse_rows_file(path), ([], []))
            path.write_text(
                '{"v":1,"check":"one","status":"pass","seconds":1,"detail":""}\n'
                "not json\n"
                '{"check":"two","status":"pass"}\n'
                '{"v":1,"check":"three","status":"odd","seconds":0}\n'
                '{"v":1,"check":"four","status":"fail","seconds":2.5,"detail":"why"}\n',
                encoding="utf-8",
            )
            rows, problems = caplib.parse_rows_file(path)
        self.assertEqual([r["check"] for r in rows], ["one", "four"])
        self.assertEqual(rows[1]["seconds"], 2.5)
        self.assertEqual(len(problems), 3)
        self.assertIn('lacks "v":1', problems[1])

    def test_rows_from_the_shared_helper_parse(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            path = pathlib.Path(tmp, "rows.jsonl")
            script = f'source "{caphelp.ROOT}/scripts/lib/report.sh"; check alpha true; skip_check beta "not here"'
            subprocess.run(["bash", "-c", script], env=dict(os.environ, VERIFY_ROWS=str(path)), check=True, capture_output=True)
            rows, problems = caplib.parse_rows_file(path)
        self.assertEqual(problems, [])
        self.assertEqual([(r["check"], r["status"]) for r in rows], [("alpha", "pass"), ("beta", "skip")])


class AssembleTest(unittest.TestCase):
    def test_prefixes_and_keeps_ids_that_name_a_layer(self) -> None:
        raw = [
            {"check": "one", "status": "pass", "seconds": 1, "detail": ""},
            {"check": "drill.x", "status": "pass", "seconds": 0, "detail": "proof"},
        ]
        rows = runner.assemble(layer(checks=["one"]), REGISTRY, raw, [], 0, 1.0)
        self.assertEqual([r.check for r in rows], ["alpha.one", "drill.x"])
        self.assertFalse(rows[1].declared)

    def test_missing_declared_check_fails_not_reported(self) -> None:
        rows = runner.assemble(layer(), REGISTRY, [{"check": "one", "status": "pass", "seconds": 0}], [], 0, 1.0)
        self.assertEqual([(r.check, r.status, r.detail) for r in rows if r.status == "fail"], [("alpha.two", "fail", "not reported")])

    def test_undeclared_failing_row_counts(self) -> None:
        raw = [
            {"check": "one", "status": "pass", "seconds": 0},
            {"check": "two", "status": "pass", "seconds": 0},
            {"check": "example:x/denied.yaml", "status": "fail", "seconds": 0, "detail": "admitted"},
        ]
        rows = runner.assemble(layer(), REGISTRY, raw, [], 1, 1.0)
        failed = [r for r in rows if r.status == "fail"]
        self.assertEqual([r.check for r in failed], ["alpha.example:x/denied.yaml"])

    def test_skip_is_a_failure_unless_allowed(self) -> None:
        raw = [
            {"check": "one", "status": "skip", "seconds": 0, "detail": "no CRD"},
            {"check": "two", "status": "skip", "seconds": 0, "detail": "off"},
        ]
        rows = runner.assemble(layer(may_skip=["two"]), REGISTRY, raw, [], 0, 1.0)
        self.assertEqual([r.status for r in rows], ["fail", "skip"])
        self.assertIn("may not skip", rows[0].detail)

    def test_bad_row_fails_the_layer(self) -> None:
        rows = runner.assemble(layer(), REGISTRY, [], ["line 1 is not JSON"], 0, 1.0)
        self.assertEqual(rows[-1].check, "alpha.(layer)")
        self.assertIn("bad row", rows[-1].detail)

    def test_crash_without_failing_row(self) -> None:
        raw = [{"check": "one", "status": "pass", "seconds": 0}, {"check": "two", "status": "pass", "seconds": 0}]
        rows = runner.assemble(layer(), REGISTRY, raw, [], 3, 1.0)
        self.assertEqual((rows[-1].check, rows[-1].status), ("alpha.(layer)", "fail"))

    def test_exit_layer_rows_inherit_the_status(self) -> None:
        rows = runner.assemble(layer(kind="exit", checks=["a", "b"]), REGISTRY, [], [], 1, 2.0)
        self.assertEqual([(r.check, r.status) for r in rows], [("alpha.(layer)", "fail"), ("alpha.a", "fail"), ("alpha.b", "fail")])

    def test_warn_never_fails(self) -> None:
        raw = [{"check": "one", "status": "warn", "seconds": 0, "detail": "slow"}, {"check": "two", "status": "pass", "seconds": 0}]
        rows = runner.assemble(layer(), REGISTRY, raw, [], 0, 1.0)
        self.assertFalse(any(r.status == "fail" for r in rows))


class NoSweep(runner.Sweeper):
    def __init__(self) -> None:
        super().__init__(True, caphelp.FakeKube(), caphelp.FakeRunner())
        self.swept: list[tuple[str, str]] = []

    def sweep(self, layer: registry.Layer, when: str) -> list[str]:
        self.swept.append((layer.id, when))
        return []


class LayerRunnerTest(unittest.TestCase):
    def setUp(self) -> None:
        self.tmp = tempfile.TemporaryDirectory()
        self.dir = pathlib.Path(self.tmp.name)
        self.sweeper = NoSweep()
        self.runner = runner.LayerRunner(REGISTRY, self.sweeper, self.dir / "logs", "server", grace=1)

    def tearDown(self) -> None:
        self.tmp.cleanup()

    def script(self, body: str) -> list[str]:
        path = self.dir / "layer.sh"
        row = 'row() { printf \'{"v":1,"check":"%s","status":"%s","seconds":0,"detail":"%s"}\\n\' "$1" "$2" "${3:-}" >>"$VERIFY_ROWS"; }\n'
        path.write_text("#!/usr/bin/env bash\n" + row + textwrap.dedent(body), encoding="utf-8")
        path.chmod(0o755)
        return [str(path)]

    def run_layer(self, body: str, **changes: Any) -> list[caplib.Row]:
        return self.runner.run(layer(command=self.script(body), **changes))

    def test_pass(self) -> None:
        rows = self.run_layer("row one pass; row two pass\n")
        self.assertEqual([r.status for r in rows], ["pass", "pass"])
        self.assertEqual(self.sweeper.swept, [("alpha", "before"), ("alpha", "after")])
        self.assertEqual(self.runner.runs[0].returncode, 0)

    def test_fail_and_warn(self) -> None:
        rows = self.run_layer("row one fail 'denied'; row two warn 'slow'; exit 1\n")
        self.assertEqual([(r.status, r.detail) for r in rows], [("fail", "denied"), ("warn", "slow")])

    def test_missing_check(self) -> None:
        rows = self.run_layer("row one pass\n")
        self.assertEqual(rows[1].detail, "not reported")

    def test_timeout_runs_the_trap_then_reports(self) -> None:
        marker = self.dir / "trapped"
        rows = self.run_layer(f"trap 'touch {marker}; exit 143' TERM\nrow one pass\nsleep 30 & wait\n", timeout=1)
        self.assertTrue(marker.exists(), "the layer's TERM trap did not run")
        self.assertEqual(rows[0].status, "pass")
        self.assertEqual(rows[1].detail, "timeout after 1s")
        self.assertTrue(self.runner.runs[0].timed_out)

    def test_a_layers_own_grace_lets_a_slow_restore_finish(self) -> None:
        marker = self.dir / "restored"
        slow_trap = f"trap 'sleep 2; touch {marker}; exit 143' TERM\nrow one pass\nsleep 30 & wait\n"
        layer_runner = runner.LayerRunner(REGISTRY, self.sweeper, self.dir / "logs", "server")  # no override: the layer's grace
        layer_runner.run(layer(command=self.script(slow_trap), timeout=1, grace=1))
        self.assertFalse(marker.exists(), "a 1 s grace should have cut the 2 s restore short")
        rows = layer_runner.run(layer(command=self.script(slow_trap), timeout=1, grace=6))
        self.assertTrue(marker.exists(), "the layer's 6 s grace did not let its 2 s restore finish")
        self.assertEqual(rows[1].detail, "timeout after 1s")

    def test_crash(self) -> None:
        rows = self.run_layer("exit 3\n")
        self.assertEqual([r.detail for r in rows], ["not reported", "not reported", "exited 3 without a failing row"])

    def test_missing_command(self) -> None:
        rows = self.runner.run(layer(command=["/nonexistent/verify-thing"]))
        self.assertTrue(all(r.status == "fail" for r in rows))

    def test_ctrl_c_stops_the_layer_and_sweeps(self) -> None:
        marker = self.dir / "stopped"
        command = self.script(f"trap 'touch {marker}; exit 143' TERM\nsleep 30 & wait\n")

        def interrupt() -> None:
            time.sleep(0.5)
            os.kill(os.getpid(), signal.SIGINT)

        threading.Thread(target=interrupt, daemon=True).start()
        with self.assertRaises(runner.Interrupted):
            self.runner.run(layer(command=command))
        self.assertTrue(marker.exists())
        self.assertIn(("alpha", "after an interrupt"), self.sweeper.swept)


class SweeperTest(unittest.TestCase):
    def test_sweeps_matching_namespaces_and_reports_residue(self) -> None:
        kube = caphelp.FakeKube(
            {
                "get namespaces -o name": "namespace/falco-test\nnamespace/default\nnamespace/guardrails-test-ab12\n",
                "get namespaces -l oss-platform.dev/verify=capstone -o name": "namespace/verify-capstone-1a2b3c\n",
            }
        )
        sweeper = runner.Sweeper(True, kube, caphelp.FakeRunner())
        reg = registry.parse(
            {
                "layer": [
                    {
                        "id": "x",
                        "mode": "verify",
                        "host": "server",
                        "command": ["true"],
                        "kind": "exit",
                        "timeout": 5,
                        "residue": [
                            "namespace:falco-test",
                            "namespace-prefix:guardrails-test-",
                            "namespace-label:oss-platform.dev/verify=capstone",
                        ],
                    }
                ]
            }
        )
        swept = sweeper.sweep(reg.layers[0], "before")
        self.assertEqual(swept, ["falco-test", "guardrails-test-ab12", "verify-capstone-1a2b3c"])
        deletes = [c for c in kube.calls if c[:2] == ("delete", "namespace")]
        self.assertEqual(len(deletes), 3)
        row = runner.residue_row(sweeper, reg.layers)
        self.assertEqual(row.status, "fail")
        self.assertIn("falco-test", row.detail)

    def test_recipe_selector_runs_the_recipe(self) -> None:
        fake = caphelp.FakeRunner()
        sweeper = runner.Sweeper(False, caphelp.FakeKube(), fake)
        reg = registry.parse(
            {
                "layer": [
                    {
                        "id": "x",
                        "mode": "verify",
                        "host": "workstation",
                        "command": ["true"],
                        "kind": "exit",
                        "timeout": 5,
                        "residue": ["recipe:delete-probe"],
                    }
                ]
            }
        )
        sweeper.sweep(reg.layers[0], "after")
        self.assertEqual(fake.calls, [["just", "delete-probe"]])


class HopTest(unittest.TestCase):
    def test_bound_is_the_sum_of_timeouts_and_graces_plus_the_allowance(self) -> None:
        reg = registry.load()
        layers = reg.select(["platform-foundation", "policy-guardrails"])
        self.assertEqual(runner.hop_bound(layers), 600 + 900 + 2 * registry.DEFAULT_GRACE + runner.HOP_ALLOWANCE)
        drill = reg.get("drill")
        self.assertEqual(runner.hop_bound([drill]), drill.timeout + drill.grace + runner.HOP_ALLOWANCE)

    def test_without_ids_the_server_runs_verify_layers_only(self) -> None:
        reg = registry.load()
        default = runner.server_layers([], reg)
        self.assertTrue(default)
        self.assertEqual([layer for layer in default if layer.mode == "proof"], [])
        self.assertEqual([layer for layer in default if layer.host == "workstation"], [])
        self.assertEqual(
            [layer.id for layer in default], [layer.id for layer in reg.select([], "verify") if layer.host != "workstation"]
        )
        # prove-capstone names its proof phases explicitly
        self.assertEqual([layer.id for layer in runner.server_layers(["team-lifecycle", "drill"], reg)], ["team-lifecycle", "drill"])

    def fake_popen(self, stdout: str, sleep: float = 0) -> Any:
        def popen(argv: list[str], **kwargs: Any) -> subprocess.Popen[str]:
            self.argv = argv
            script = f"sleep {sleep}; cat <<'EOF'\n{stdout}\nEOF\n"
            return subprocess.Popen(["bash", "-c", script], stdout=subprocess.PIPE, text=True, start_new_session=True)

        return popen

    def test_rows_between_markers_are_merged(self) -> None:
        doc = {
            "rows": [
                caplib.Row("alpha", "alpha.one", "pass", 1.0, "").to_json(),
                caplib.Row("runner", "runner.no-residue", "pass").to_json(),
            ],
            "layers": [{"layer": "alpha", "host": "server", "returncode": 0, "seconds": 1.0, "timed_out": False, "log": ""}],
        }
        stdout = f"synced\n{caplib.BEGIN_MARK}\n{json.dumps(doc)}\n{caplib.END_MARK}\ntrailing noise"
        rows, runs = runner.run_hop([REGISTRY.get("alpha")], REGISTRY, popen=self.fake_popen(stdout))
        self.assertEqual(self.argv, ["just", "verify-layers", "alpha"])
        self.assertEqual([r.check for r in rows], ["alpha.one", "runner.no-residue"])
        self.assertEqual(runs[0].layer, "alpha")

    def test_hung_hop_fails_every_unreported_check(self) -> None:
        rows, _ = runner.run_hop([REGISTRY.get("alpha")], REGISTRY, bound=1, popen=self.fake_popen("", sleep=30))
        self.assertEqual([(r.check, r.status, r.detail) for r in rows], [("alpha.one", "fail", "timeout after 1s")])

    def test_broken_hop(self) -> None:
        rows, _ = runner.run_hop([REGISTRY.get("alpha")], REGISTRY, popen=self.fake_popen("ssh: connect failed"))
        self.assertIn("no rows from the server", rows[0].detail)

    def test_merge_residue(self) -> None:
        rows = [
            caplib.Row("runner", "runner.no-residue", "pass"),
            caplib.Row("a", "a.b", "pass"),
            caplib.Row("runner", "runner.no-residue", "fail", 0, "left behind: falco-test"),
        ]
        merged = runner.merge_residue(rows)
        self.assertEqual([(r.check, r.status) for r in merged], [("a.b", "pass"), ("runner.no-residue", "fail")])


if __name__ == "__main__":
    unittest.main()
