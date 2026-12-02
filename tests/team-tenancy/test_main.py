"""The commands (task 4.5): validate and render-source over JSON lines, plan against a recorded
observation, status formatting, and a graceful SIGTERM of run within one second."""

import json
import os
import signal
import subprocess
import sys
import tempfile
import time
import unittest
from datetime import UTC, datetime

import tthelp
from teams_controller.__main__ import format_status
from teams_controller.model import render_snapshot

ENV = dict(os.environ, PYTHONPATH=str(tthelp.CONTROLLER))


def run(*args, stdin=""):
    return subprocess.run(
        [sys.executable, "-B", "-m", "teams_controller", *args], input=stdin, capture_output=True, text=True, env=ENV, cwd=tthelp.ROOT
    )


def line(name, **doc):
    return json.dumps({"file": f"{name}.yaml", "document": {"name": name, "displayName": name.title(), "codeowners": ["u-ways"], **doc}})


class Commands(unittest.TestCase):
    def test_validate(self):
        result = run("validate", "--input", "-", stdin=line("payments") + "\n" + line("catalogue") + "\n")
        self.assertEqual((result.returncode, result.stdout), (0, "valid: catalogue\nvalid: payments\n"))
        result = run("validate", "--input", "-", stdin="")
        self.assertEqual((result.returncode, result.stdout), (0, "no teams\n"))
        result = run("validate", "--input", "-", stdin=line("payments", quota={"pods": 0}))
        self.assertEqual(result.returncode, 1)
        self.assertIn("payments.yaml: quota.pods", result.stderr)

    def test_render_source(self):
        result = run("render-source", "--input", "-", stdin=line("payments"))
        digest, text = result.stdout.splitlines()
        self.assertEqual(result.returncode, 0)
        self.assertEqual(json.loads(text)["teams"][0]["name"], "payments")
        self.assertEqual(len(digest), 64)
        self.assertEqual(run("render-source", "--input", "-", stdin="").returncode, 1)

    def test_plan_against_a_recorded_observation(self):
        teams = [tthelp.CATALOGUE, tthelp.PAYMENTS, tthelp.PLATFORM]
        text, digest = render_snapshot(teams)
        result = run(
            "--config",
            "/nonexistent",
            "plan",
            "--source",
            "-",
            "--observation",
            str(tthelp.FIXTURES / "observation.json"),
            stdin=f"{digest}\n{text}\n",
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertTrue(result.stdout.startswith(f"snapshot {digest}\n"))
        self.assertIn("- team e2e-c", result.stdout)
        self.assertIn("= team e2e-d: deferred (rate-limit)", result.stdout)

    def test_plan_names_the_approve_command_only_for_the_published_snapshot(self):
        """Only the published snapshot can be approved: a blocked plan of another one says to
        publish it first (the recorded observation holds catalogue, e2e-c and e2e-d, so dropping
        catalogue leaves three orphans)."""
        text, digest = render_snapshot([tthelp.PAYMENTS, tthelp.PLATFORM])
        recorded = json.loads((tthelp.FIXTURES / "observation.json").read_text())
        with tempfile.TemporaryDirectory() as tmp:
            outputs = {}
            for published in ("0" * 64, digest):
                observation = os.path.join(tmp, "observation.json")
                with open(observation, "w") as f:
                    json.dump(dict(recorded, published=published), f)
                result = run(
                    "--config", "/nonexistent", "plan", "--source", "-", "--observation", observation, stdin=f"{digest}\n{text}\n"
                )
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertIn("= team catalogue: blocked (mass-delete)", result.stdout)
                outputs[published] = result.stdout
        self.assertIn("publish it with `just apply-teams`, then approve it", outputs["0" * 64])
        self.assertNotIn("approve with", outputs["0" * 64])
        self.assertIn(f"approve with `just approve-team-removal {digest}`", outputs[digest])

    def test_plan_refuses_an_empty_snapshot(self):
        result = run(
            "--config",
            "/nonexistent",
            "plan",
            "--source",
            "-",
            "--observation",
            str(tthelp.FIXTURES / "observation.json"),
            stdin='{"schemaVersion":1,"teams":[]}',
        )
        self.assertEqual(result.returncode, 1)
        self.assertIn("stopped: source-empty", result.stdout)

    def test_status_format(self):
        doc = {
            "pass": {"finishedAt": "2026-12-01T10:00:00Z", "durationMs": 640, "outcome": "converged"},
            "source": {"hash": "abc", "teams": 1},
            "idp": "ok",
            "teams": {"payments": {"state": "ready", "missingMembers": ["x@example.org"], "errors": []}},
            "removals": {"blocked": {"teams": ["a", "b", "c"], "hash": "abc"}},
        }
        text = format_status(doc, now=datetime(2026, 12, 1, 10, 0, 7, tzinfo=UTC))
        self.assertIn("hash       abc", text)
        self.assertIn("last pass  7s ago (converged, 640 ms)", text)
        self.assertIn("idp        ok", text)
        self.assertIn("payments                 ready  (missing members: x@example.org)", text)
        self.assertIn("just approve-team-removal abc", text)

    def test_sigterm_stops_run_within_one_second(self):
        with tempfile.TemporaryDirectory() as tmp:
            cfg = os.path.join(tmp, "controller.json")
            with open(cfg, "w") as f:
                json.dump(
                    {
                        "intervalSeconds": 30,
                        "idp": {"baseUrl": "http://127.0.0.1:9", "clientSecretFile": os.path.join(tmp, "none"), "timeoutSeconds": 0.2},
                    },
                    f,
                )
            env = dict(ENV, KUBERNETES_SERVICE_HOST="127.0.0.1", KUBERNETES_SERVICE_PORT="9")
            proc = subprocess.Popen(
                [sys.executable, "-B", "-m", "teams_controller", "--config", cfg, "run", "--port", "0"],
                stdout=subprocess.PIPE,
                stderr=subprocess.PIPE,
                text=True,
                env=env,
            )
            deadline = time.time() + 10
            out = ""
            while time.time() < deadline and "action=pass" not in out:
                out += proc.stdout.readline()
            self.assertIn("action=pass", out)
            start = time.time()
            proc.send_signal(signal.SIGTERM)
            proc.wait(timeout=5)
            self.assertLess(time.time() - start, 1.0)
            self.assertEqual(proc.returncode, 0)
            proc.stdout.close()
            proc.stderr.close()


if __name__ == "__main__":
    unittest.main()
