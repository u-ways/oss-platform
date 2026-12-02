"""The canary drill's logic without a cluster (tasks 9.3-9.6): overrides, load summaries, the split
bounds, Rollout and AnalysisRun status parsing, the restore decision table, rows and evidence."""

import io
import json
import os
import tempfile
import unittest

from pdtest import FIXTURES, SCRIPTS  # noqa: F401  (puts scripts/progressive-delivery on sys.path)
import drill

BINDING = {
    "apiVersion": "openchoreo.dev/v1alpha1", "kind": "ReleaseBinding",
    "metadata": {"name": "rollout-drill-production", "namespace": "default", "uid": "x", "resourceVersion": "9"},
    "spec": {"owner": {"projectName": "rollout-drill", "componentName": "rollout-drill"}, "environment": "production",
             "releaseName": "rollout-drill-5fc65fb7c9", "componentTypeEnvironmentConfigs": {"replicas": 4},
             "workloadOverrides": {"container": {"env": [{"key": "OLD", "value": "1"}]}}},
    "status": {"conditions": []},
}


def pod(hash_, ready=True, deleting=False, env=None):
    p = {"metadata": {"labels": {"rollouts-pod-template-hash": hash_}},
         "spec": {"containers": [{"env": [{"name": k, "value": v} for k, v in (env or {}).items()]}]},
         "status": {"conditions": [{"type": "Ready", "status": "True" if ready else "False"}]}}
    if deleting:
        p["metadata"]["deletionTimestamp"] = "2026-12-01T00:00:00Z"
    return p


def rollout(phase, step=None, current="c", stable="s", abort=False, available=4):
    st = {"phase": phase, "currentPodHash": current, "stableRS": stable, "availableReplicas": available}
    if step is not None:
        st["currentStepIndex"] = step
    if abort:
        st["abort"] = True
    return {"metadata": {"generation": 1}, "spec": {"replicas": 4}, "status": st}


class OverrideTest(unittest.TestCase):
    def test_drill_env_is_merged_into_the_record_overrides(self):
        out = drill.build_override(BINDING, {"APP_VERSION": "1.1.0", "FAULT_EVERY": 2})
        self.assertEqual(out["spec"]["workloadOverrides"], {"container": {"env": [
            {"key": "OLD", "value": "1"}, {"key": "APP_VERSION", "value": "1.1.0"}, {"key": "FAULT_EVERY", "value": "2"}]}})
        self.assertEqual(out["spec"]["releaseName"], "rollout-drill-5fc65fb7c9")
        self.assertNotIn("status", out)
        self.assertNotIn("uid", out["metadata"])
        self.assertEqual(BINDING["spec"]["workloadOverrides"]["container"]["env"], [{"key": "OLD", "value": "1"}],
                         "input untouched")

    def test_a_drill_key_replaces_the_record_value_in_place(self):
        binding = json.loads(json.dumps(BINDING))
        binding["spec"]["workloadOverrides"] = {
            "container": {"env": [{"key": "APP_VERSION", "value": "9"}, {"key": "TOKEN", "valueFrom": {"secretKeyRef": {"name": "s"}}}],
                          "files": [{"key": "f", "mountPath": "/etc/f", "value": "x"}]}}
        out = drill.build_override(binding, {"APP_VERSION": "1.2.0"})
        self.assertEqual(out["spec"]["workloadOverrides"]["container"], {
            "env": [{"key": "APP_VERSION", "value": "1.2.0"}, {"key": "TOKEN", "valueFrom": {"secretKeyRef": {"name": "s"}}}],
            "files": [{"key": "f", "mountPath": "/etc/f", "value": "x"}]})

    def test_no_env_returns_the_record_with_its_own_overrides(self):
        out = drill.build_override(BINDING, {})
        self.assertEqual(out["spec"], BINDING["spec"])
        self.assertEqual(set(out["metadata"]), {"name", "namespace"})

    def test_a_record_without_overrides_gets_only_the_drill_env(self):
        binding = json.loads(json.dumps(BINDING))
        del binding["spec"]["workloadOverrides"]
        self.assertNotIn("workloadOverrides", drill.build_override(binding, {})["spec"])
        self.assertEqual(drill.build_override(binding, {"A": "1"})["spec"]["workloadOverrides"],
                         {"container": {"env": [{"key": "A", "value": "1"}]}})

    def test_expected_env_layers_release_record_and_drill(self):
        release = [{"key": "APP_VERSION", "value": "1.0.0"}, {"key": "FAULT_EVERY", "value": "0"},
                   {"key": "DB_PASSWORD", "valueFrom": {"secretKeyRef": {"name": "db"}}}]
        record = [{"key": "FAULT_EVERY", "value": "5"}, {"key": "LOG", "value": "debug"},
                  {"key": "APP_VERSION", "valueFrom": {"secretKeyRef": {"name": "v"}}}]
        self.assertEqual(drill.expected_env(release, record, {}), {"FAULT_EVERY": "5", "LOG": "debug"})
        self.assertEqual(drill.expected_env(release, record, {"APP_VERSION": "1.1.0"}),
                         {"APP_VERSION": "1.1.0", "FAULT_EVERY": "5", "LOG": "debug"})
        self.assertEqual(drill.expected_env(release, [], {}), {"APP_VERSION": "1.0.0", "FAULT_EVERY": "0"})


class LoadTest(unittest.TestCase):
    def test_summary_parsing(self):
        text = 'starting\n{"requests":200,"errors":0,"status":{"200":200},"version":{"1.0.0":151,"1.1.0":49}}\n'
        s = drill.parse_load_summary(text)
        self.assertEqual(s["requests"], 200)
        self.assertAlmostEqual(drill.canary_share(s, "1.1.0"), 0.245)
        self.assertEqual(drill.canary_share(s, "9.9.9"), 0.0)
        with self.assertRaises(ValueError):
            drill.parse_load_summary("no json here")
        with self.assertRaises(ValueError):
            drill.parse_load_summary('{"requests": 1}')

    def test_share_bounds(self):
        for share, ok in ((0.10, True), (0.25, True), (0.40, True), (0.099, False), (0.41, False), (0.0, False)):
            self.assertIs(drill.share_ok(share), ok, share)

    def test_empty_summary_has_no_share(self):
        self.assertEqual(drill.canary_share({"version": {}}, "1.1.0"), 0.0)

    def test_only(self):
        good = {"requests": 40, "errors": 0, "status": {"200": 40}, "version": {"1.1.0": 40}}
        self.assertTrue(drill.only(good, version="1.1.0", status=200))
        self.assertFalse(drill.only(dict(good, errors=1), version="1.1.0"))
        self.assertFalse(drill.only(dict(good, version={"1.1.0": 39, "1.2.0": 1}), version="1.1.0"))
        self.assertFalse(drill.only(dict(good, status={"200": 39, "500": 1}), status=200))
        self.assertFalse(drill.only(dict(good, requests=0)))


class StatusTest(unittest.TestCase):
    def test_paused_at_25(self):
        pods = [pod("c"), pod("s"), pod("s"), pod("s"), pod("s", deleting=True)]
        s = drill.rollout_state(rollout("Paused", step=1), pods)
        self.assertEqual((s["canary_ready"], s["stable_ready"]), (1, 3))
        self.assertTrue(drill.paused_at_25(s))
        self.assertFalse(drill.paused_at_25(drill.rollout_state(rollout("Paused", step=3), pods)))
        self.assertFalse(drill.paused_at_25(drill.rollout_state(rollout("Paused", step=1), [pod("c", ready=False)] + pods[1:4])))

    def test_healthy(self):
        pods = [pod("s") for _ in range(4)]
        self.assertTrue(drill.healthy(drill.rollout_state(rollout("Healthy", current="s"), pods)))
        self.assertFalse(drill.healthy(drill.rollout_state(rollout("Healthy", current="s", available=3), pods)))
        self.assertFalse(drill.healthy(drill.rollout_state(rollout("Progressing", current="s"), pods)))
        self.assertFalse(drill.healthy(drill.rollout_state(rollout("Healthy"), pods)), "a canary hash in flight")

    def test_aborted_to_stable(self):
        pods = [pod("s") for _ in range(4)]
        self.assertTrue(drill.aborted_to_stable(drill.rollout_state(rollout("Degraded", abort=True), pods)))
        self.assertFalse(drill.aborted_to_stable(drill.rollout_state(rollout("Degraded", abort=True), pods + [pod("c")])))
        self.assertFalse(drill.aborted_to_stable(drill.rollout_state(rollout("Degraded"), pods)))

    def test_pod_ready(self):
        self.assertTrue(drill.pod_ready(pod("s")))
        self.assertFalse(drill.pod_ready(pod("s", ready=False)))
        self.assertFalse(drill.pod_ready(pod("s", deleting=True)))
        self.assertFalse(drill.pod_ready({}))

    def test_selector(self):
        self.assertEqual(drill.selector({"b": "2", "a": "1"}), "a=1,b=2")


def run(phase, **metrics):
    return {"status": {"phase": phase, "metricResults": [
        dict({"name": name}, **values) for name, values in metrics.items()]}}


class AnalysisTest(unittest.TestCase):
    def test_counting(self):
        r = run("Running", **{"canary-scraped": {"phase": "Running", "successful": 4},
                              "success-rate": {"phase": "Running", "successful": 3, "failed": 0}})
        self.assertEqual(drill.analysis_counts(r)["canary-scraped"], {"phase": "Running", "successful": 4, "failed": 0, "error": 0})
        self.assertTrue(drill.analysis_healthy(r))

    def test_unhealthy_runs(self):
        few = run("Running", **{"canary-scraped": {"successful": 2}, "success-rate": {"successful": 5}})
        failed_once = run("Running", **{"canary-scraped": {"successful": 5}, "success-rate": {"successful": 5, "failed": 1}})
        ended = run("Successful", **{"canary-scraped": {"successful": 5}, "success-rate": {"successful": 5}})
        missing = run("Running", **{"success-rate": {"successful": 5}})
        for r in (few, failed_once, ended, missing):
            self.assertFalse(drill.analysis_healthy(r))

    def test_phases(self):
        failed = run("Failed", **{"canary-scraped": {"phase": "Successful"}, "success-rate": {"phase": "Failed", "failed": 2}})
        self.assertTrue(drill.analysis_ended(failed, "Failed", "success-rate"))
        self.assertFalse(drill.analysis_ended(failed, "Failed", "canary-scraped"))
        self.assertTrue(drill.analysis_ended(failed, "Failed"))
        error = run("Error", **{"success-rate": {"phase": "Error", "error": 5}})
        self.assertTrue(drill.analysis_ended(error, "Error"))
        self.assertFalse(drill.analysis_ended(run("Running"), "Failed"))
        self.assertEqual(drill.analysis_counts({}), {})


class RestoreTest(unittest.TestCase):
    def state(self, **kw):
        base = {"phase": "Healthy", "canary": "s", "stable": "s", "aborted": False}
        base.update(kw)
        return base

    def test_decision_table(self):
        self.assertEqual(drill.restore_actions(self.state()), [])
        self.assertEqual(drill.restore_actions(self.state(phase="Paused", canary="c")), ["promote-full"])
        self.assertEqual(drill.restore_actions(self.state(phase="Progressing", canary="c")), ["promote-full"])
        self.assertEqual(drill.restore_actions(self.state(phase="Degraded", canary="c", aborted=True)), ["retry", "promote-full"])
        self.assertEqual(drill.restore_actions(self.state(phase="Healthy", canary="c")), ["promote-full"])


class RenderedTest(unittest.TestCase):
    """The drill waits until a binding change reached the parked Deployment and the Rollout."""

    def objects(self, env, dep_gen=7, seen="7"):
        dep = {"metadata": {"generation": dep_gen},
               "spec": {"template": {"spec": {"containers": [{"env": [{"name": k, "value": v} for k, v in env.items()]}]}}}}
        ro = {"metadata": {"annotations": {"rollout.argoproj.io/workload-generation": seen}}}
        return dep, ro

    def test_rendered_and_seen(self):
        dep, ro = self.objects({"APP_VERSION": "1.1.0", "FAULT_EVERY": "0", "OTHER": "x"})
        self.assertTrue(drill.rendered(dep, ro, {"APP_VERSION": "1.1.0", "FAULT_EVERY": "0"}))

    def test_not_yet_rendered(self):
        dep, ro = self.objects({"APP_VERSION": "1.0.0", "FAULT_EVERY": "0"})
        self.assertFalse(drill.rendered(dep, ro, {"APP_VERSION": "1.1.0"}))
        dep, ro = self.objects({"APP_VERSION": "1.0.0"})
        self.assertFalse(drill.rendered(dep, ro, {"APP_VERSION": "1.0.0", "FAULT_EVERY": "2"}))

    def test_not_yet_seen_by_the_rollout(self):
        dep, ro = self.objects({"APP_VERSION": "1.1.0"}, dep_gen=8, seen="7")
        self.assertFalse(drill.rendered(dep, ro, {"APP_VERSION": "1.1.0"}))
        dep, ro = self.objects({"APP_VERSION": "1.1.0"}, dep_gen=8, seen=None)
        self.assertFalse(drill.rendered(dep, ro, {"APP_VERSION": "1.1.0"}))


class RowsTest(unittest.TestCase):
    def test_lines_and_json_rows(self):
        with tempfile.TemporaryDirectory() as tmp:
            path = os.path.join(tmp, "rows.jsonl")
            out = io.StringIO()
            rows = drill.Rows(path, out)
            rows.record("canary-paused", True, 12.7, "step 1")
            rows.record("canary-share", False, 3, "9/200 on 1.1.0")
            self.assertEqual(out.getvalue(), "PASS canary-paused (step 1)\nFAIL canary-share: 9/200 on 1.1.0\n")
            lines = [json.loads(line) for line in open(path)]
            self.assertEqual(lines, [
                {"v": 1, "check": "canary-paused", "status": "pass", "seconds": 12, "detail": ""},
                {"v": 1, "check": "canary-share", "status": "fail", "seconds": 3, "detail": "9/200 on 1.1.0"}])
            self.assertEqual([r["check"] for r in rows.failed], ["canary-share"])

    def test_no_file_without_verify_rows(self):
        out = io.StringIO()
        drill.Rows(None, out).record("x", True, 0)
        self.assertEqual(out.getvalue(), "PASS x\n")


class EvidenceTest(unittest.TestCase):
    def test_render(self):
        rows = [{"check": "baseline-healthy", "status": "pass", "seconds": 5, "detail": "", "note": "4/4 on s"},
                {"check": "canary-share", "status": "fail", "seconds": 9, "detail": "a | b", "note": ""}]
        text = drill.render_evidence({"component": "rollout-drill", "namespace": "default", "rollout": "r"}, rows)
        self.assertIn("# Canary drill: rollout-drill (failed)", text)
        self.assertIn("| 1 | `baseline-healthy` | PASS | 5 | 4/4 on s |", text)
        self.assertIn("| 2 | `canary-share` | FAIL | 9 | a \\| b |", text)
        self.assertIn("| rollout | `r` |", text)
        self.assertIn("(passed)", drill.render_evidence({"component": "c"}, rows[:1]))


if __name__ == "__main__":
    unittest.main()
