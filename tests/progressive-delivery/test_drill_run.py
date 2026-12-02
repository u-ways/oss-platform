"""The canary drill end to end against a fake cluster (spec "Drill fails part-way"): Drill.run()
and Drill.restore() through kube.Kube with a fake runner, an injected clock and no sleeping.

The fake answers the drill's kubectl, plugin and script calls the way the platform does: a
binding change re-renders the parked Deployment at once, a template that matches the stable
ReplicaSet goes straight back to Healthy, any other new template starts a canary, and the
plugin's promote, retry and abort move the Rollout. YAML files are read with the real yq.
"""

import contextlib
import hashlib
import io
import json
import os
import pathlib
import subprocess
import tempfile
import unittest

from pdtest import SCRIPTS  # noqa: F401  (puts scripts/progressive-delivery on sys.path)
import drill
import kube

HOME = "/home/op"
KUBE_ENV = {"HOME": HOME, "XDG_STATE_HOME": f"{HOME}/.local/state", "PATH": os.environ.get("PATH", ""),
            "KUBECONFIG": f"{HOME}/.local/state/oss-platform/kubeconfig"}
PROD_NS = "dp-default-rollout-drill-production-1a2b3c4d"
RELEASE = "rollout-drill-5fc65fb7c9"
RECORD = f"""apiVersion: openchoreo.dev/v1alpha1
kind: ReleaseBinding
metadata:
  name: rollout-drill-production
  namespace: default
spec:
  owner:
    projectName: rollout-drill
    componentName: rollout-drill
  environment: production
  releaseName: {RELEASE}
  componentTypeEnvironmentConfigs:
    replicas: 4
  workloadOverrides:
    container:
      env:
        - key: OLD
          value: "1"
"""
RELEASE_ENV = [{"key": "APP_VERSION", "value": "1.0.0"}, {"key": "FAULT_EVERY", "value": "0"}]


def template_hash(env):
    return hashlib.sha256(json.dumps(sorted(env.items())).encode()).hexdigest()[:10]


class FakeCluster:
    """The runner Kube calls instead of subprocess.run."""

    def __init__(self, record, live_overrides=None, phase="Healthy", canary_overrides=None, pauses=True):
        self.record = record
        self.calls, self.unknown, self.applied = [], [], []
        self.pauses = pauses
        self.binding = json.loads(json.dumps(record))
        if live_overrides is not None:
            self.binding["spec"]["workloadOverrides"] = {"container": {"env": live_overrides}}
        self.generation = 1
        self.env = self.render()
        self.stable = template_hash(self.env)
        self.canary, self.phase, self.step, self.abort = self.stable, "Healthy", None, False
        if phase != "Healthy":
            canary_env = dict(self.env, **(canary_overrides or {}))
            self.canary, self.phase, self.abort = template_hash(canary_env), phase, phase == "Degraded"
            self.step = 1 if phase == "Paused" else None
            self.env = canary_env

    # --- the platform ---------------------------------------------------------------------

    def render(self):
        env = {e["key"]: e["value"] for e in RELEASE_ENV}
        overrides = ((self.binding["spec"].get("workloadOverrides") or {}).get("container") or {}).get("env", [])
        env.update({e["key"]: e["value"] for e in overrides if "value" in e})
        return env

    def bind(self, binding):
        self.binding = binding
        env = self.render()
        if env == self.env:
            return
        self.env, self.generation = env, self.generation + 1
        new = template_hash(env)
        if new == self.stable:
            self.canary, self.phase, self.step, self.abort = self.stable, "Healthy", None, False
        elif new != self.canary:
            self.canary, self.abort = new, False
            self.phase, self.step = ("Paused", 1) if self.pauses else ("Progressing", 0)

    def rollout(self):
        return {"metadata": {"name": "rollout-drill", "namespace": PROD_NS, "generation": 3,
                             "annotations": {"rollout.argoproj.io/workload-generation": str(self.generation)}},
                "spec": {"replicas": 4, "selector": {"matchLabels": {"app": "rollout-drill"}},
                         "workloadRef": {"name": "rollout-drill"}},
                "status": {"phase": self.phase, "currentStepIndex": self.step, "currentPodHash": self.canary,
                           "stableRS": self.stable, "availableReplicas": 4, "abort": self.abort}}

    def pods(self):
        hashes = [self.stable] * 4
        if self.canary != self.stable and self.phase == "Paused":
            hashes = [self.canary] + [self.stable] * 3
        return [{"metadata": {"labels": {"rollouts-pod-template-hash": h}},
                 "status": {"conditions": [{"type": "Ready", "status": "True"}]}} for h in hashes]

    # --- the runner -----------------------------------------------------------------------

    def __call__(self, argv, input=None, **kwargs):
        self.calls.append(argv)
        if argv[0] == "yq":
            return subprocess.run(argv, input=input, capture_output=True, text=True, check=False)
        if argv[0] == "env":
            return self.script(pathlib.Path(argv[3]).name, argv[4:])
        args = argv[3:]
        if argv[0] == kube.PLUGIN:
            return self.plugin(args)
        return self.kubectl(args, input)

    def done(self, out="", code=0, err=""):
        return subprocess.CompletedProcess([], code, out if isinstance(out, str) else json.dumps(out), err)

    def script(self, name, args):
        if name == "apply-release.sh":
            self.bind(json.loads(json.dumps(self.record)))
            return self.done(f"applied default/rollout-drill: release {RELEASE}\n")
        if name in ("verify-progressive-delivery.sh", "verify-policies.sh", "apply-drill.sh"):
            return self.done("13 passed, 0 failed\n")
        self.unknown.append([name, *args])
        return self.done(code=1, err="unknown script")

    def plugin(self, args):
        if args[:2] == ["-n", PROD_NS]:
            args = args[2:]
        if args[:1] == ["retry"]:
            self.abort, self.phase, self.step = False, "Paused", 1
        elif args[:1] == ["promote"] and "--full" in args:
            self.stable, self.phase, self.step, self.abort = self.canary, "Healthy", None, False
        elif args[:1] == ["abort"]:
            self.abort, self.phase = True, "Degraded"
        else:
            self.unknown.append(args)
        return self.done()

    def kubectl(self, args, stdin):
        a = " ".join(args)
        if a.startswith("apply --dry-run=server"):
            return self.done(code=1, err='admission webhook "validation.gatekeeper.sh" denied the request: '
                                         '[production-requires-argo-rollouts] Deployments in production must be Rollouts')
        if a.startswith("apply --server-side"):
            obj = json.loads(stdin)
            self.applied.append(obj)
            if obj["kind"] == "ReleaseBinding":
                self.bind(obj)
            return self.done("applied\n")
        if a.startswith("get rollouts.argoproj.io -A -l "):
            return self.done({"items": [self.rollout()]})
        if a == f"-n {PROD_NS} get rollouts.argoproj.io rollout-drill -o json":
            return self.done(self.rollout())
        if a == f"-n {PROD_NS} get pods -l app=rollout-drill -o json":
            return self.done({"items": self.pods()})
        if a == f"-n {PROD_NS} get deployment rollout-drill -o json":
            return self.done({"metadata": {"generation": self.generation}, "spec": {"template": {"spec": {
                "containers": [{"env": [{"name": k, "value": v} for k, v in self.env.items()]}]}}}})
        if a == f"-n default get componentreleases.openchoreo.dev {RELEASE} -o json":
            return self.done({"spec": {"workload": {"container": {"env": RELEASE_ENV}}}})
        if a == "get constraints -o json":
            return self.done({"items": []})
        if a.startswith("delete namespace pd-failsafe-"):
            return self.done("namespace deleted\n")
        self.unknown.append(args)
        return self.done(code=1, err=f"fake: unknown call {a}")


class Clock:
    def __init__(self):
        self.now = 0.0

    def __call__(self):
        return self.now

    def sleep(self, seconds):
        self.now += seconds


class DrillRunTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        tmp = pathlib.Path(self.tmp.name)
        self.record_dir = tmp / "releases" / "default" / "rollout-drill"
        self.record_dir.mkdir(parents=True)
        (self.record_dir / "production.yaml").write_text(RECORD)
        self.record = json.loads(subprocess.run(["yq", "-o=json", ".", str(self.record_dir / "production.yaml")],
                                                capture_output=True, text=True, check=True).stdout)
        self.evidence = tmp / "evidence"
        self.out = open(os.devnull, "w")
        self.addCleanup(self.out.close)
        self.shielded = 0

    def drill(self, cluster, **env):
        clock = Clock()
        rows = drill.Rows(None, self.out)

        def shield():
            self.shielded += 1

        k = kube.Kube(env=KUBE_ENV, runner=cluster)
        d = drill.Drill(k, "rollout-drill", "default", rows, env=env, clock=clock, sleep=clock.sleep, shield=shield,
                        record_dir=self.record_dir, evidence_dir=self.evidence)
        quiet = contextlib.ExitStack()
        self.addCleanup(quiet.close)
        self.stderr = io.StringIO()
        quiet.enter_context(contextlib.redirect_stdout(io.StringIO()))
        quiet.enter_context(contextlib.redirect_stderr(self.stderr))
        return d

    def rows(self, d):
        return [(r["check"], r["status"]) for r in d.rows.rows]

    def test_fails_part_way_restores_the_record_and_names_the_check(self):
        cluster = FakeCluster(self.record, pauses=False)
        d = self.drill(cluster)
        self.assertEqual(d.run(), 1)
        self.assertEqual(cluster.unknown, [])
        self.assertEqual(self.rows(d)[-2:], [("canary-paused", "fail"), ("restore", "pass")])
        self.assertIn(("baseline-healthy", "pass"), self.rows(d))
        # The restore re-applied the committed record with its own override and no drill key.
        last = cluster.applied[-1]
        self.assertEqual(last["kind"], "ReleaseBinding")
        self.assertEqual(last["spec"], self.record["spec"])
        self.assertEqual(cluster.env, {"APP_VERSION": "1.0.0", "FAULT_EVERY": "0", "OLD": "1"})
        self.assertEqual(cluster.phase, "Healthy")
        self.assertEqual(self.shielded, 1)
        self.assertIn("error: the drill failed at canary-paused: not reached within 180s", self.stderr.getvalue())
        evidence = list(self.evidence.glob("*.md"))
        self.assertEqual(len(evidence), 1)
        self.assertIn("(failed)", evidence[0].read_text())
        self.assertIn("| `canary-paused` | FAIL |", evidence[0].read_text())

    def test_a_canary_override_keeps_the_record_override(self):
        cluster = FakeCluster(self.record, pauses=False)
        self.drill(cluster).run()
        canaries = [o for o in cluster.applied if o["kind"] == "ReleaseBinding"
                    and any(e["key"] == "APP_VERSION" for e in o["spec"].get("workloadOverrides", {}).get("container", {}).get("env", []))]
        self.assertTrue(canaries)
        self.assertEqual(canaries[0]["spec"]["workloadOverrides"]["container"]["env"],
                         [{"key": "OLD", "value": "1"}, {"key": "APP_VERSION", "value": "1.1.0"}])

    def test_preconditions_leave_out_production_rollouts_healthy(self):
        cluster = FakeCluster(self.record, pauses=False)
        self.drill(cluster).run()
        verify = [c for c in cluster.calls if c[0] == "env" and c[3].endswith("verify-progressive-delivery.sh")]
        self.assertEqual([c[4:] for c in verify], [["--skip", "production-rollouts-healthy"]])

    def test_a_rollout_left_mid_canary_by_a_killed_run_is_taken_back_to_healthy(self):
        # A killed run left the record's own release as a canary paused at 25% over an older
        # stable, and the live binding still carries the drill's override.
        cluster = FakeCluster(self.record, live_overrides=[{"key": "OLD", "value": "1"}, {"key": "APP_VERSION", "value": "1.2.0"}],
                              phase="Paused", pauses=False)
        cluster.stable = template_hash({"APP_VERSION": "0.9.0"})
        cluster.canary = template_hash({"APP_VERSION": "1.0.0", "FAULT_EVERY": "0", "OLD": "1"})
        d = self.drill(cluster)
        self.assertEqual(d.run(), 1)
        rows = self.rows(d)
        for check in ("preconditions-verify", "baseline-applied", "baseline-healthy", "policies-clean", "plain-deployment-denied"):
            self.assertIn((check, "pass"), rows)
        promoted = [c for c in cluster.calls if c[0] == kube.PLUGIN and "promote" in c]
        self.assertEqual(promoted[0][3:], ["-n", PROD_NS, "promote", "rollout-drill", "--full"])
        self.assertEqual(cluster.unknown, [])

    def test_an_aborted_rollout_is_retried_and_promoted_by_the_restore(self):
        cluster = FakeCluster(self.record, phase="Degraded")
        cluster.stable = template_hash({"APP_VERSION": "0.9.0"})
        cluster.canary = template_hash(cluster.render())
        cluster.env = cluster.render()
        d = self.drill(cluster)
        d.binding = self.record
        d.rollout_ns, d.rollout_name = PROD_NS, "rollout-drill"
        d.failsafe_ns = "pd-failsafe-0a1b2c"
        self.assertTrue(d.restore())
        plugin = [c[5] for c in cluster.calls if c[0] == kube.PLUGIN]  # after --context and -n
        self.assertEqual(plugin[:2], ["retry", "promote"])
        self.assertIn(["kubectl", "--context", "k3d-oss-platform", "delete", "namespace", "pd-failsafe-0a1b2c", "--wait=false"],
                      cluster.calls)
        self.assertEqual(self.rows(d), [("restore", "pass")])
        self.assertEqual(cluster.phase, "Healthy")

    def test_nothing_changed_when_the_preconditions_fail(self):
        cluster = FakeCluster(self.record)
        original = cluster.script

        def script(name, args):
            if name == "verify-progressive-delivery.sh":
                return cluster.done("FAIL controller-available: 0 available\n12 passed, 1 failed\n", code=1)
            return original(name, args)

        cluster.script = script
        d = self.drill(cluster)
        self.assertEqual(d.run(), 1)
        self.assertEqual(self.rows(d), [("preconditions-verify", "fail"), ("restore", "pass")])
        self.assertEqual(cluster.applied, [])

    def test_a_hang_up_fails_the_current_check_and_still_restores(self):
        cluster = FakeCluster(self.record)
        original = cluster.kubectl

        def kubectl(args, stdin):
            if args[:1] == ["apply"] and stdin and '"1.1.0"' in stdin:
                raise drill.Interrupted("interrupted", "received SIGHUP")
            return original(args, stdin)

        cluster.kubectl = kubectl
        d = self.drill(cluster)
        self.assertEqual(d.run(), 1)
        self.assertEqual(self.rows(d)[-2:], [("interrupted", "fail"), ("restore", "pass")])
        self.assertEqual(cluster.applied[-1]["spec"], self.record["spec"])


class SignalTest(unittest.TestCase):
    def test_interrupts_raise_and_the_restore_ignores_them(self):
        import signal
        saved = {s: signal.getsignal(s) for s in drill.INTERRUPTS}
        self.addCleanup(lambda: [signal.signal(s, h) for s, h in saved.items()])
        drill.raise_on_interrupts()
        with self.assertRaises(drill.Interrupted) as ctx:
            signal.raise_signal(signal.SIGTERM)
        self.assertEqual((ctx.exception.check, ctx.exception.detail), ("interrupted", "received SIGTERM"))
        drill.ignore_interrupts()
        for s in drill.INTERRUPTS:
            self.assertIs(signal.getsignal(s), signal.SIG_IGN)


if __name__ == "__main__":
    unittest.main()
