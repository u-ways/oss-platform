"""falco_alerts.py, the alert reader of `just show-alerts` and the live checks (task 5.1): parsing,
filtering, ordering and formatting against committed fixtures."""

import io
import json
import pathlib
import sys
import unittest

HERE = pathlib.Path(__file__).resolve().parent
sys.path.insert(0, str(HERE.parents[1] / "scripts" / "runtime-security"))
import falco_alerts  # noqa: E402

FIXTURES = HERE / "fixtures"
LOG = (FIXTURES / "falco-log.txt").read_text(encoding="utf-8").splitlines()


def run_cli(*args, lines=LOG):
    out = io.StringIO()
    status = falco_alerts.main(list(args), stdin=lines, stdout=out)
    return status, out.getvalue()


class ParseTest(unittest.TestCase):
    def test_only_alert_objects_are_kept(self):
        alerts = falco_alerts.parse_alerts(LOG)
        self.assertEqual(len(alerts), 5)
        self.assertNotIn("a JSON rules-loading message", " ".join(a.output for a in alerts))

    def test_plain_text_rules_loading_and_junk_lines_are_ignored(self):
        for line in ("Wed Dec 02 01:52:25 2099: Falco version: 9.9.9", '{"msg": "loading"}', "not json {", "[1, 2]", ""):
            self.assertIsNone(falco_alerts.parse_line(line), line)

    def test_oldest_first(self):
        times = [a.time for a in falco_alerts.parse_alerts(LOG)]
        self.assertEqual(times, sorted(times))
        self.assertEqual(times[0], "2099-12-02T02:00:01.000000000Z")

    def test_fields(self):
        shell = next(a for a in falco_alerts.parse_alerts(LOG) if a.rule.startswith("Interactive"))
        self.assertEqual((shell.namespace, shell.pod, shell.pid, shell.proc, shell.uid, shell.container_id),
                         ("falco-test", "falco-probe-abc123", 4242, "sh", 0, "0123456789ab"))
        self.assertIn("oss_platform", shell.tags)

    def test_unresolved_values_count_as_missing(self):
        node = next(a for a in falco_alerts.parse_alerts(LOG) if a.rule == "Fixture node rule")
        self.assertIsNone(node.namespace)
        self.assertFalse(node.has_k8s)
        na = falco_alerts.parse_line(json.dumps({"rule": "r", "priority": "Warning", "time": "t",
                                                 "output_fields": {"k8s.ns.name": "<NA>"}}))
        self.assertFalse(na.has_k8s)


class FilterTest(unittest.TestCase):
    def setUp(self):
        self.alerts = falco_alerts.parse_alerts(LOG)

    def test_alerts_without_kubernetes_metadata_are_hidden_by_default(self):
        rules = {a.rule for a in falco_alerts.filter_alerts(self.alerts)}
        self.assertNotIn("Fixture node rule", rules)
        self.assertIn("Fixture node rule", {a.rule for a in falco_alerts.filter_alerts(self.alerts, scope="all")})

    def test_namespace_filter(self):
        got = falco_alerts.filter_alerts(self.alerts, namespace="team-a")
        self.assertEqual([a.rule for a in got], ["Fixture rule without cmdline"])
        self.assertEqual(falco_alerts.filter_alerts(self.alerts, namespace="other"), [])

    def test_pid_filter(self):
        got = falco_alerts.filter_alerts(self.alerts, pid=4242)
        self.assertEqual(sorted(a.rule for a in got), ["Interactive shell in workload container", "Root process in workload container"])

    def test_rule_filter(self):
        got = falco_alerts.filter_alerts(self.alerts, rule="Root process in workload container")
        self.assertEqual([a.proc for a in got], ["id", "sh"])

    def test_unknown_scope_is_refused(self):
        with self.assertRaises(ValueError):
            falco_alerts.filter_alerts(self.alerts, scope="host")


class FormatTest(unittest.TestCase):
    def test_default_output_matches_the_committed_expected_output_exactly(self):
        status, out = run_cli()
        self.assertEqual(status, 0)
        self.assertEqual(out, (FIXTURES / "expected-pods.tsv").read_text(encoding="utf-8"))

    def test_missing_command_line_is_a_dash(self):
        _, out = run_cli("--namespace", "team-a")
        self.assertEqual(out.rstrip("\n").split("\t")[-1], "-")

    def test_scope_all_shows_node_alerts_with_dashes(self):
        _, out = run_cli("--scope", "all")
        node = next(line for line in out.splitlines() if "Fixture node rule" in line)
        self.assertEqual(node.split("\t")[3:], ["-/-", "runc init"])

    def test_tabs_in_values_are_folded(self):
        _, out = run_cli("--pid", "4242", "--rule", "Root process in workload container")
        self.assertEqual(len(out.rstrip("\n").split("\t")), 5)

    def test_control_characters_are_escaped(self):
        """A command line is chosen by whoever runs the process: an escape sequence in it must not
        erase or rewrite the operator's terminal lines, nor set its title."""
        line = json.dumps({"time": "2099-12-02T02:00:09Z", "priority": "Warning", "rule": "Root process in workload container",
                           "output_fields": {"k8s.ns.name": "team-a", "k8s.pod.name": "p\u202e",
                                             "proc.cmdline": "miner \x1b[1A\x1b[2K\x1b]0;pwned\x07"}})
        _, out = run_cli(lines=[line])
        self.assertEqual(out, "2099-12-02T02:00:09Z\tWarning\tRoot process in workload container\t"
                              "team-a/p\\u202e\tminer \\x1b[1A\\x1b[2K\\x1b]0;pwned\\x07\n")
        self.assertTrue(all(ch.isprintable() or ch in "\t\n" for ch in out))

    def test_printable_keeps_text_and_tabs(self):
        self.assertEqual(falco_alerts.printable("a\tb é ✓"), "a\tb é ✓")
        self.assertEqual(falco_alerts.printable("\x00\x7f\u2028\U000e0001"), "\\x00\\x7f\\u2028\\U000e0001")

    def test_json_format(self):
        _, out = run_cli("--format", "json", "--namespace", "falco-test")
        rows = [json.loads(line) for line in out.splitlines()]
        self.assertEqual([r["pid"] for r in rows], [4200, 4242, 4242])
        self.assertEqual(rows[0]["ns"], "falco-test")

    def test_no_match_prints_nothing_and_exits_zero(self):
        self.assertEqual(run_cli("--namespace", "nowhere"), (0, ""))

    def test_empty_input_prints_nothing_and_exits_zero(self):
        self.assertEqual(run_cli(lines=[]), (0, ""))


if __name__ == "__main__":
    unittest.main()
