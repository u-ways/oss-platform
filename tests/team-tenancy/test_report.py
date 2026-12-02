"""Reporting (task 4.4): the action log format, the status document, every metric name, and the
/healthz threshold of three intervals."""

import io
import json
import time
import unittest
import urllib.error
import urllib.request

import tthelp
from teams_controller.plan import make_plan
from teams_controller.report import ActionLog, Health, Metrics, log_line, parse_log_line, serve, status_document

ACTIONS = ("create", "change", "adopt", "remove", "defer", "hold", "block", "stop", "pass")


class Log(unittest.TestCase):
    def test_each_action_is_one_parseable_line(self):
        out = io.StringIO()
        log = ActionLog(out, now=lambda: "2026-12-01T10:00:00Z")
        for action in ACTIONS:
            log.write(action, kind="Namespace", name="team-payments", team="payments", reason='has spaces and "quotes"')
        lines = out.getvalue().splitlines()
        self.assertEqual(len(lines), len(ACTIONS))
        for action, line in zip(ACTIONS, lines, strict=True):
            fields = parse_log_line(line)
            self.assertEqual(fields["action"], action)
            self.assertEqual(fields["reason"], 'has spaces and "quotes"')

    def test_the_documented_examples(self):
        self.assertEqual(
            log_line({"ts": "2026-12-01T10:00:00Z", "action": "create", "kind": "Namespace", "name": "team-payments", "team": "payments"}),
            "ts=2026-12-01T10:00:00Z action=create kind=Namespace name=team-payments team=payments",
        )
        self.assertEqual(
            log_line({"action": "hold", "team": "catalogue", "reason": "components", "count": 1}),
            "action=hold team=catalogue reason=components count=1",
        )
        self.assertEqual(log_line({"action": "x", "empty": "", "none": None}), "action=x")

    def test_bad_lines_are_rejected(self):
        for line in ("no pairs here", 'a="unterminated', "=x"):
            with self.subTest(line=line), self.assertRaises(ValueError):
                parse_log_line(line)


class Status(unittest.TestCase):
    def test_document_shape(self):
        plan = make_plan(
            [tthelp.PAYMENTS],
            tthelp.REFERENCE,
            tthelp.converged_cluster([tthelp.PAYMENTS]),
            tthelp.converged_idp([tthelp.PAYMENTS]),
            tthelp.CFG,
            "h",
        )
        doc = status_document(plan, "converged", "2026-12-01T10:00:00Z", 640, {})
        self.assertEqual(doc["pass"], {"finishedAt": "2026-12-01T10:00:00Z", "durationMs": 640, "outcome": "converged"})
        self.assertEqual(doc["source"], {"hash": "h", "teams": 1})
        self.assertEqual(doc["idp"], "ok")
        team = doc["teams"]["payments"]
        self.assertEqual(team["state"], "ready")
        self.assertEqual(team["namespace"], "team-payments")
        self.assertEqual(team["projects"], ["payments"])
        self.assertEqual(set(team["cells"]), {"development", "staging", "production"})
        self.assertEqual(doc["removals"], {"removed": [], "deferred": [], "held": [], "blocked": None})
        self.assertNotIn("revision", json.dumps(doc))


class MetricsText(unittest.TestCase):
    def test_every_metric_is_exposed(self):
        m = Metrics()
        m.inc("teams_passes_total", "converged")
        m.inc("teams_actions_total", "Namespace", "create")
        m.inc("teams_errors_total", "idp")
        m.set("teams_idp_up", 1)
        text = m.render()
        for name in (
            "teams_passes_total",
            "teams_actions_total",
            "teams_errors_total",
            "teams_desired",
            "teams_managed",
            "teams_removals_deferred",
            "teams_removals_held",
            "teams_removals_blocked",
            "teams_idp_up",
            "teams_last_pass_finished_timestamp_seconds",
        ):
            self.assertIn(f"# TYPE {name} ", text)
        self.assertIn('teams_passes_total{outcome="converged"} 1', text)
        self.assertIn('teams_actions_total{kind="Namespace",action="create"} 1', text)
        self.assertIn("teams_idp_up 1", text)


class HealthServer(unittest.TestCase):
    def test_threshold_is_three_intervals(self):
        now = [100.0]
        health = Health(10, clock=lambda: now[0])
        self.assertTrue(health.healthy())  # just started
        now[0] = 131
        self.assertFalse(health.healthy())  # no pass in three intervals since start
        health.mark()
        now[0] = 160
        self.assertTrue(health.healthy())
        now[0] = 161.5
        self.assertFalse(health.healthy())

    def test_http_endpoints(self):
        now = [0.0]
        health = Health(10, clock=lambda: now[0])
        metrics = Metrics()
        server = serve(health, metrics, port=0, host="127.0.0.1")
        base = f"http://127.0.0.1:{server.server_address[1]}"
        try:
            with urllib.request.urlopen(base + "/healthz", timeout=2) as r:
                self.assertEqual(r.status, 200)
            with urllib.request.urlopen(base + "/metrics", timeout=2) as r:
                self.assertIn("text/plain; version=0.0.4", r.headers["Content-Type"])
                self.assertIn(b"teams_idp_up", r.read())
            now[0] = 31
            with self.assertRaises(urllib.error.HTTPError) as caught:
                urllib.request.urlopen(base + "/healthz", timeout=2)
            self.assertEqual(caught.exception.code, 503)
            caught.exception.close()
        finally:
            server.shutdown()
            server.server_close()
        time.sleep(0)


if __name__ == "__main__":
    unittest.main()
