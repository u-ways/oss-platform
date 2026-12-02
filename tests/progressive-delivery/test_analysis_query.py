"""The success-rate ClusterAnalysisTemplate's queries under promtool (task 6.2, design D4).

The committed template is read, its {{args.*}} are substituted as Argo Rollouts would, and
promtool (add-observability's pin) evaluates both queries over synthetic series: an idle canary,
no series, half errors, only errors, errors on stable pods only and a custom metric name for
success-rate; a scraped, an unscraped and a missing canary for canary-scraped. Two mutations prove
the NaN guards matter: without "> 0" in the denominator an idle canary is NaN, and without
"or vector(0)" an unscraped canary yields no result at all.
"""

import json
import pathlib
import shutil
import subprocess
import tempfile
import unittest

from pdtest import PD_DIR, yaml_doc

TEMPLATE = PD_DIR / "analysis" / "success-rate.yaml"
NS, CANARY, STABLE = "dp-default-app-production-1a2b3c4d", "canary0hash", "stable0hash"


def queries(requests_metric="http_requests_total", error_filter='status=~"5.."'):
    doc = yaml_doc(TEMPLATE)
    args = {"namespace": NS, "canary-hash": CANARY, "requests-metric": requests_metric, "error-filter": error_filter}
    out = {}
    for metric in doc["spec"]["metrics"]:
        q = metric["provider"]["prometheus"]["query"]
        for name, value in args.items():
            q = q.replace("{{args." + name + "}}", value)
        assert "{{" not in q, q
        out[metric["name"]] = " ".join(q.split())
    return out


def series(metric, hash_, status, values):
    return {"series": f'{metric}{{namespace="{NS}",rollouts_pod_template_hash="{hash_}",status="{status}"}}',
            "values": values}


def up(hash_, value):
    return {"series": f'up{{namespace="{NS}",rollouts_pod_template_hash="{hash_}"}}', "values": f"{value}x20"}


RISING = "0+15x20"  # 1 request per second at a 15 s interval
FLAT = "100+0x20"  # counters exist but did not increase


def case(expr, input_series, value):
    return {"interval": "15s", "input_series": input_series, "promql_expr_test": [
        {"expr": expr, "eval_time": "4m", "exp_samples": [{"labels": "{}", "value": value}]}]}


class AnalysisQueryTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.promtool = shutil.which("promtool")
        if cls.promtool is None:
            raise AssertionError("promtool is not on PATH; run `just install-tools`")
        cls.tmp = tempfile.TemporaryDirectory()

    @classmethod
    def tearDownClass(cls):
        cls.tmp.cleanup()

    def run_tests(self, tests):
        path = pathlib.Path(self.tmp.name) / "tests.yaml"
        # JSON is YAML, so no YAML writer is needed.
        path.write_text(json.dumps({"rule_files": [], "evaluation_interval": "15s", "tests": tests}))
        return subprocess.run([self.promtool, "test", "rules", str(path)], capture_output=True, text=True)

    def assert_pass(self, tests):
        result = self.run_tests(tests)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

    def test_success_rate_cases(self):
        q = queries()["success-rate"]
        m = "http_requests_total"
        self.assert_pass([
            case(q, [series(m, CANARY, "200", FLAT)], 1),  # idle canary
            case(q, [series(m, STABLE, "200", RISING)], 1),  # no canary series yet
            case(q, [series(m, CANARY, "200", RISING), series(m, CANARY, "500", RISING)], 0.5),
            case(q, [series(m, CANARY, "500", RISING)], 0),  # only errors, no 200 series at all
            case(q, [series(m, CANARY, "200", RISING), series(m, STABLE, "500", RISING)], 1),  # stable errors ignored
        ])

    def test_custom_metric_name(self):
        q = queries(requests_metric="http_server_requests_total", error_filter='code="500"')["success-rate"]
        m = "http_server_requests_total"
        self.assert_pass([
            case(q, [
                {"series": f'{m}{{namespace="{NS}",rollouts_pod_template_hash="{CANARY}",code="200"}}', "values": RISING},
                {"series": f'{m}{{namespace="{NS}",rollouts_pod_template_hash="{CANARY}",code="500"}}', "values": RISING},
                series("http_requests_total", CANARY, "500", RISING),  # the default metric does not count
            ], 0.5),
        ])

    def test_canary_scraped_cases(self):
        q = queries()["canary-scraped"]
        self.assert_pass([
            case(q, [up(CANARY, 1), up(STABLE, 1)], 1),
            case(q, [up(CANARY, 0), up(STABLE, 1)], 0),  # target down
            case(q, [up(STABLE, 1)], 0),  # no canary target at all
        ])

    def test_without_the_denominator_guard_an_idle_canary_is_not_1(self):
        q = queries()["success-rate"]
        mutated = q.replace("[1m])) > 0)", "[1m])))")
        self.assertNotEqual(mutated, q)
        result = self.run_tests([case(mutated, [series("http_requests_total", CANARY, "200", FLAT)], 1)])
        self.assertNotEqual(result.returncode, 0, "the idle case passed without '> 0'")

    def test_without_the_scrape_fallback_an_unscraped_canary_has_no_result(self):
        q = queries()["canary-scraped"]
        mutated = q.replace(" or vector(0)", "")
        self.assertNotEqual(mutated, q)
        result = self.run_tests([case(mutated, [up(CANARY, 0)], 0)])
        self.assertNotEqual(result.returncode, 0, "the unscraped case passed without 'or vector(0)'")

    def test_thresholds_and_timing(self):
        metrics = {m["name"]: m for m in yaml_doc(TEMPLATE)["spec"]["metrics"]}
        self.assertEqual(list(metrics), ["canary-scraped", "success-rate"])
        self.assertEqual(metrics["success-rate"]["successCondition"], "result[0] >= 0.95")
        self.assertEqual(metrics["canary-scraped"]["successCondition"], "result[0] >= 1")
        for m in metrics.values():
            self.assertEqual((m["initialDelay"], m["interval"], m["failureLimit"]), ("60s", "30s", 1))
            self.assertNotIn("consecutiveErrorLimit", m, "Argo's default of 4 ends a broken run in Error")
            self.assertEqual(m["provider"]["prometheus"]["address"],
                             "http://openchoreo-observability-prometheus.openchoreo-observability-plane.svc.cluster.local:9091")


if __name__ == "__main__":
    unittest.main()
