"""The table, the RESULT line, the report files and redaction (task 2.7)."""

from __future__ import annotations

import json
import os
import pathlib
import tempfile
import unittest
from unittest import mock

import caphelp
import caplib
import report
from caplib import Row

GOLDEN = caphelp.FIXTURES / "table.golden"
ROWS = [
    Row("platform-foundation", "platform-foundation.tools", "pass", 0.8, ""),
    Row("policy-guardrails", "policy-guardrails.deny-root-pod", "fail", 2.0, "not reported"),
    Row("policy-guardrails", "policy-guardrails.example:x/denied.yaml", "pass", 1.0, "", declared=False),
    Row("team-tenancy", "team-tenancy.portal-groups", "skip", 0.0, "the portal does not sync groups"),
    Row("golden-path", "golden-path.portal-shows-app", "manual", 0.0, "open the portal"),
    Row("runtime-security", "runtime-security.noise-budget", "warn", 75.0, "2 alerts"),
]


class TableTest(unittest.TestCase):
    def test_golden_table_and_last_lines(self) -> None:
        text = report.render(ROWS, [], 4, 662)
        if os.environ.get("UPDATE_GOLDEN"):
            GOLDEN.write_text(text + "\n", encoding="utf-8")
        self.assertEqual(text + "\n", GOLDEN.read_text(encoding="utf-8"))
        self.assertEqual(
            text.splitlines()[-1],
            "RESULT: FAIL  4 layers, 6 checks: 3 pass, 1 fail, 1 skip, 1 manual (11m02s)",
        )

    def test_pass_line(self) -> None:
        line = report.result_line([Row("a", "a.b", "pass", 1.0)], 1, 5)
        self.assertEqual(line, "RESULT: PASS  1 layers, 1 checks: 1 pass, 0 fail, 0 skip, 0 manual (5s)")

    def test_report_files_and_latest_link(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            base = pathlib.Path(tmp)
            directory = report.write("verify", "table text", ROWS, [], {"host": "server"}, base=base)
            data = json.loads((directory / "report.json").read_text(encoding="utf-8"))
            self.assertEqual(data["result"], "FAIL")
            self.assertEqual(len(data["rows"]), 6)
            self.assertEqual(set(data["rows"][0]), {"layer", "check", "status", "seconds", "detail", "declared"})
            self.assertIn("table text", (directory / "report.md").read_text(encoding="utf-8"))
            self.assertEqual(os.readlink(base / "latest"), directory.name)


class RedactTest(unittest.TestCase):
    def setUp(self) -> None:
        caplib.clear_secrets()

    def tearDown(self) -> None:
        caplib.clear_secrets()

    def test_tokens(self) -> None:
        jwt = ".".join(["eyJhbGciOiJSUzI1NiJ9", "eyJpc3MiOiJodHRwIn0", "c2lnbmF0dXJlLXZhbHVl"])  # a JWT shape, built here
        text = caplib.redact(f"Authorization: Bearer abc.def-ghi and {jwt} and ghp_0123456789abcdefghij and github_pat_0123456789ABCDEF_x")
        self.assertNotIn("abc.def", text)
        self.assertNotIn(jwt, text)
        self.assertNotIn("ghp_0123", text)
        self.assertNotIn("github_pat_", text)
        self.assertIn("Bearer [REDACTED]", text)

    def test_secret_values_read_during_the_run(self) -> None:
        caplib.add_secret("hunter2-generated-password")
        self.assertEqual(caplib.redact("password hunter2-generated-password failed"), "password [REDACTED] failed")

    def test_home_user_and_server(self) -> None:
        env = {"HOME": "/home/alice", "USER": "alice", "OSS_PLATFORM_SERVER": "alice@lab-box.example"}
        with mock.patch.dict(os.environ, env):
            text = caplib.redact("/home/alice/x by alice on lab-box")
            self.assertEqual(text, "~/x by <user> on <server>")
            self.assertEqual(caplib.leaks(text), [])
            self.assertIn("a home directory path", caplib.leaks("/home/alice/y"))
            self.assertIn("the server host", caplib.leaks("ssh lab-box"))

    def test_cut_to_400_characters(self) -> None:
        self.assertEqual(len(caplib.redact("x" * 1000)), 400)


if __name__ == "__main__":
    unittest.main()
