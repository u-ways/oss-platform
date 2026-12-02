"""The canary drill (design D12 of add-progressive-delivery), run by `just drill-canary`.

It proves the whole capability on a live component: a policy-compliant Healthy baseline, a canary
that pauses at 25% with about one request in four on the new version and a healthy analysis,
promotion, a manual abort and its recovery, an automatic abort through the analysis, both
fail-safe aborts, the read-only dashboard and the Rollouts metrics. Every canary is a
workloadOverrides env change on the live production ReleaseBinding, built in memory from the
committed releases/<ns>/<component>/production.yaml; the drill never edits a file. Whatever
happens, it re-applies the committed record (which removes the overrides) and waits for Healthy:
a SIGHUP or SIGTERM sent to the drill is turned into a failed check, so the restore still runs,
and the next run takes a Rollout left mid-canary by a killed run back to Healthy.

Each check prints a PASS or FAIL line in report.sh's format and, with VERIFY_ROWS set, appends a
JSON row. The evidence summary goes to .evidence/progressive-delivery/<UTC timestamp>.md.

Usage: drill.py [component] [namespace]   (defaults: rollout-drill, default)
Environment: DRILL_PATH (request path, default /), DRILL_VERSION_KEY (the env var that carries the
  version, default APP_VERSION), VERIFY_ROWS, OSS_PD_ROOT (the repository), DRILL_SKIP_PRECHECKS=1
  (skip the policy and verify runs of step 0, for quick local iterations only)
Exit codes: 0 every check passed; 1 a check failed or the run was interrupted (named on stderr);
  2 usage.
"""

import datetime
import json
import os
import pathlib
import secrets
import signal
import sys
import time
import urllib.error
import urllib.request

import kube as kubemod

ROOT = pathlib.Path(os.environ.get("OSS_PD_ROOT") or pathlib.Path(__file__).resolve().parents[2])
PD_DIR = ROOT / "platform" / "progressive-delivery"
PRODUCTION = "production"
VERIFY_LABEL = {"oss-platform.dev/verify": "progressive-delivery"}
DASHBOARD = "http://127.0.0.1:3100/rollouts/api/v1/rollouts"
SHARE_BOUNDS = (0.10, 0.40)
POLL = float(os.environ.get("DRILL_POLL_SECONDS", "3"))


# The signals that end a run early: a terminal that goes away hangs up its foreground processes
# (SIGHUP), and `kill` or a supervisor sends SIGTERM. Python's default for both ends the process
# without running `finally`, so the drill raises Interrupted instead and the restore still runs.
# (Through `just drill-canary` a dropped ssh session does not reach the drill: just, the session's
# leader, takes the hang-up, and the drill runs on and restores at its end.)
INTERRUPTS = (signal.SIGHUP, signal.SIGTERM)


class CheckFailed(Exception):
    def __init__(self, check, detail):
        super().__init__(f"{check}: {detail}")
        self.check, self.detail = check, detail


class Interrupted(CheckFailed):
    """A signal asked the drill to stop: the current check fails and the restore runs."""


def raise_on_interrupts(signums=INTERRUPTS):
    def handler(signum, _frame):
        raise Interrupted("interrupted", f"received {signal.Signals(signum).name}")
    for signum in signums:
        signal.signal(signum, handler)


def ignore_interrupts(signums=INTERRUPTS):
    """While the restore runs, a second hang-up or SIGTERM must not cut it short."""
    for signum in signums:
        signal.signal(signum, signal.SIG_IGN)


def say(*args, **kwargs):
    """print(), except that a terminal gone with a dropped ssh session does not stop the run."""
    try:
        print(*args, **kwargs, flush=True)
    except OSError:
        pass


# ---------------------------------------------------------------------------------------------
# Pure helpers (tests/progressive-delivery/test_drill_logic.py)
# ---------------------------------------------------------------------------------------------

def build_override(binding, env):
    """The committed production binding with env merged into its own workload overrides.

    The record's spec.workloadOverrides stay as committed (its other fields too): an entry whose
    key is in env takes the drill's value in place, and the other keys of env are appended. With
    no env the record comes back unchanged apart from the server-set fields.
    """
    out = json.loads(json.dumps(binding))
    spec = out.setdefault("spec", {})
    if env:
        container = spec.setdefault("workloadOverrides", {}).setdefault("container", {})
        entries, seen = [], set()
        for entry in container.get("env") or []:
            key = entry.get("key")
            if key in env:
                entries.append({"key": key, "value": str(env[key])})
                seen.add(key)
            else:
                entries.append(entry)
        entries += [{"key": k, "value": str(v)} for k, v in env.items() if k not in seen]
        container["env"] = entries
    meta = out.setdefault("metadata", {})
    for field in ("uid", "resourceVersion", "generation", "creationTimestamp", "managedFields"):
        meta.pop(field, None)
    out.pop("status", None)
    return out


def parse_load_summary(text):
    """The last JSON object a load Job printed."""
    for line in reversed(text.strip().splitlines()):
        line = line.strip()
        if line.startswith("{"):
            summary = json.loads(line)
            for key in ("requests", "errors", "status", "version"):
                if key not in summary:
                    raise ValueError(f"load summary without {key}: {line}")
            return summary
    raise ValueError(f"no load summary in: {text.strip()[:200]!r}")


def canary_share(summary, version):
    answered = sum(summary["version"].values())
    return summary["version"].get(version, 0) / answered if answered else 0.0


def share_ok(share, bounds=SHARE_BOUNDS):
    return bounds[0] <= share <= bounds[1]


def only(summary, version=None, status=None):
    """True when every answer carried the version and status asked for, with no transport error."""
    if summary["errors"] or not summary["requests"]:
        return False
    if version is not None and set(summary["version"]) != {version}:
        return False
    if status is not None and set(summary["status"]) != {str(status)}:
        return False
    return True


def pod_ready(pod):
    if pod.get("metadata", {}).get("deletionTimestamp"):
        return False
    return any(c.get("type") == "Ready" and c.get("status") == "True" for c in pod.get("status", {}).get("conditions", []))


def rollout_state(rollout, pods):
    """The parts of a Rollout and its pods that the drill judges."""
    status = rollout.get("status", {})
    ready = {}
    for pod in pods:
        h = pod.get("metadata", {}).get("labels", {}).get("rollouts-pod-template-hash")
        if h and pod_ready(pod):
            ready[h] = ready.get(h, 0) + 1
    canary, stable = status.get("currentPodHash"), status.get("stableRS")
    return {
        "phase": status.get("phase"),
        "step": status.get("currentStepIndex"),
        "aborted": bool(status.get("abort")),
        "canary": canary,
        "stable": stable,
        "canary_ready": ready.get(canary, 0) if canary != stable else 0,
        "stable_ready": ready.get(stable, 0),
        "replicas": rollout.get("spec", {}).get("replicas"),
        "available": status.get("availableReplicas", 0),
        "generation": rollout.get("metadata", {}).get("generation"),
    }


def paused_at_25(s):
    return (s["phase"] == "Paused" and s["step"] == 1 and s["canary"] != s["stable"]
            and s["canary_ready"] == 1 and s["stable_ready"] == 3)


def healthy(s, replicas=4):
    return (s["phase"] == "Healthy" and s["canary"] == s["stable"] and s["stable_ready"] == replicas
            and s["available"] == replicas)


def aborted_to_stable(s, replicas=4):
    return s["aborted"] and s["phase"] == "Degraded" and s["stable_ready"] == replicas and s["canary_ready"] == 0


def analysis_counts(run):
    """{metric: {phase, successful, failed, error}} from an AnalysisRun."""
    return {m["name"]: {"phase": m.get("phase"), "successful": m.get("successful", 0),
                        "failed": m.get("failed", 0), "error": m.get("error", 0)}
            for m in run.get("status", {}).get("metricResults", [])}


def analysis_healthy(run, metrics=("canary-scraped", "success-rate"), minimum=3):
    counts = analysis_counts(run)
    return (run.get("status", {}).get("phase") == "Running"
            and all(counts.get(m, {}).get("successful", 0) >= minimum and counts.get(m, {}).get("failed", 0) == 0
                    for m in metrics))


def analysis_ended(run, phase, metric=None):
    """True when the run ended in phase (Failed, Error), on the named metric when given."""
    status = run.get("status", {})
    if status.get("phase") != phase:
        return False
    return metric is None or analysis_counts(run).get(metric, {}).get("phase") == phase


def rendered(deployment, rollout, want):
    """True when the Deployment's container env holds want and the Rollout has seen its generation."""
    env = {e["name"]: e.get("value") for e in deployment["spec"]["template"]["spec"]["containers"][0].get("env", [])}
    seen = rollout.get("metadata", {}).get("annotations", {}).get("rollout.argoproj.io/workload-generation")
    return all(env.get(k) == v for k, v in want.items()) and seen == str(deployment["metadata"]["generation"])


def restore_actions(s):
    """What the restore must do after re-applying the record, from the Rollout's state."""
    if s["phase"] == "Healthy" and s["canary"] == s["stable"]:
        return []
    actions = []
    if s["aborted"]:
        actions.append("retry")
    actions.append("promote-full")
    return actions


def plain_env(entries):
    """{key: value} of the entries that carry a plain value; a secret reference maps to None."""
    return {e["key"]: (str(e["value"]) if "value" in e else None) for e in entries or [] if "key" in e}


def expected_env(release_env, record_overrides, overrides):
    """The plain env the parked Deployment renders: the release's, then the record's own
    workload overrides (merged by key, as OpenChoreo does), then the drill's. A key whose final
    entry is a secret reference has no inline value to wait for, so it is left out."""
    env = dict(plain_env(release_env))
    env.update(plain_env(record_overrides))
    env.update({k: str(v) for k, v in overrides.items()})
    return {k: v for k, v in env.items() if v is not None}


def selector(labels):
    return ",".join(f"{k}={v}" for k, v in sorted(labels.items()))


class Rows:
    """PASS and FAIL lines in report.sh's format, and VERIFY_ROWS JSON rows."""

    def __init__(self, path=None, out=sys.stdout):
        self.path, self.out, self.rows = path, out, []

    def record(self, check, ok, seconds, detail=""):
        status = "pass" if ok else "fail"
        self.rows.append({"check": check, "status": status, "seconds": int(seconds), "detail": "" if ok else detail,
                          "note": detail if ok else ""})
        line = f"PASS {check}" if ok else f"FAIL {check}: {detail}"
        if ok and detail:
            line += f" ({detail})"
        say(line, file=self.out)
        if self.path:
            with open(self.path, "a", encoding="utf-8") as f:
                f.write(json.dumps({"v": 1, "check": check, "status": status, "seconds": int(seconds),
                                    "detail": "" if ok else detail}) + "\n")

    @property
    def failed(self):
        return [r for r in self.rows if r["status"] == "fail"]


def render_evidence(meta, rows):
    """The Markdown evidence summary of one drill run."""
    result = "passed" if rows and not any(r["status"] == "fail" for r in rows) else "failed"
    lines = [
        f"# Canary drill: {meta['component']} ({result})", "",
        "| Field | Value |", "| --- | --- |",
    ]
    for key in ("component", "namespace", "rollout", "production_namespace", "baseline_release", "image", "started", "finished"):
        if meta.get(key):
            lines.append(f"| {key.replace('_', ' ')} | `{meta[key]}` |")
    lines += ["", "| # | Check | Result | Seconds | Detail |", "| --- | --- | --- | --- | --- |"]
    for i, r in enumerate(rows, 1):
        detail = (r["detail"] or r.get("note", "")).replace("|", "\\|").replace("\n", " ")
        lines.append(f"| {i} | `{r['check']}` | {r['status'].upper()} | {r['seconds']} | {detail} |")
    return "\n".join(lines) + "\n"


# ---------------------------------------------------------------------------------------------
# The live drill
# ---------------------------------------------------------------------------------------------

class Drill:
    def __init__(self, k, component, namespace, rows, env=None, clock=time.monotonic, sleep=time.sleep,
                 shield=lambda: None, record_dir=None, evidence_dir=None):
        self.k, self.component, self.ns, self.rows = k, component, namespace, rows
        self.env = dict(os.environ if env is None else env)
        self.clock, self.sleep, self.shield = clock, sleep, shield
        self.path = self.env.get("DRILL_PATH", "/")
        self.key = self.env.get("DRILL_VERSION_KEY", "APP_VERSION")
        self.record_dir = record_dir or ROOT / "releases" / namespace / component
        self.evidence_dir = evidence_dir or ROOT / ".evidence" / "progressive-delivery"
        self.binding = None
        self.first_run = False
        self.rollout_ns = self.rollout_name = None
        self.failsafe_ns = None
        self._release_env = None
        self.hashes_seen = set()
        self.meta = {"component": component, "namespace": namespace}
        versions = self._versions()
        self.image = versions["ROLLOUT_PROBE_IMAGE"]

    # --- plumbing ---------------------------------------------------------------------------

    def _versions(self):
        out = {}
        for line in (ROOT / "versions.env").read_text().splitlines():
            if "=" in line and not line.lstrip().startswith("#"):
                key, value = line.split("=", 1)
                out[key.strip()] = value.strip().strip('"')
        return out

    def script(self, path, *args, check=True, timeout=900):
        env_args = ["env", "VERIFY_ROWS=", "PROMQL_VIA=apiserver", str(ROOT / path), *args]
        return self.k.tool(*env_args, check=check, timeout=timeout)

    def wait(self, check, what, timeout, interval=None):
        """Poll what() until it returns a truthy value or timeout seconds pass; fail check then."""
        deadline = self.clock() + timeout
        last = None
        while True:
            try:
                last = what()
            except kubemod.KubeError as e:
                last = None
                err = str(e)
            else:
                err = ""
                if last and last[0]:
                    return last[1]
            if self.clock() >= deadline:
                detail = last[1] if last else err
                raise CheckFailed(check, f"not reached within {timeout}s (last seen: {detail})")
            self.sleep(interval or POLL)

    def timed(self, check, fn):
        """Run fn(); record PASS with its note, or FAIL with the reason, and re-raise on failure."""
        start = self.clock()
        try:
            note = fn() or ""
        except CheckFailed as e:
            self.rows.record(check, False, self.clock() - start, e.detail)
            raise CheckFailed(check, e.detail) from None
        except (kubemod.KubeError, ValueError, KeyError, urllib.error.URLError) as e:
            self.rows.record(check, False, self.clock() - start, str(e))
            raise CheckFailed(check, str(e)) from None
        self.rows.record(check, True, self.clock() - start, note)

    def find_rollout(self, timeout=120):
        """Wait for exactly one production Rollout with the component's OpenChoreo labels."""
        sel = f"openchoreo.dev/component={self.component},openchoreo.dev/namespace={self.ns},openchoreo.dev/environment={PRODUCTION}"

        def probe():
            items = self.k.json("get", "rollouts.argoproj.io", "-A", "-l", sel)["items"]
            if len(items) == 1:
                return True, items
            found = [i["metadata"]["namespace"] + "/" + i["metadata"]["name"] for i in items]
            return False, f"production Rollouts found: {found or 'none'}"

        items = self.wait("baseline-healthy", probe, timeout)
        self.rollout_ns, self.rollout_name = items[0]["metadata"]["namespace"], items[0]["metadata"]["name"]
        self.meta.update(rollout=self.rollout_name, production_namespace=self.rollout_ns)

    def state(self, ns=None, name=None):
        ns, name = ns or self.rollout_ns, name or self.rollout_name
        ro = self.k.json("-n", ns, "get", "rollouts.argoproj.io", name)
        pods = self.k.json("-n", ns, "get", "pods", "-l", selector(ro["spec"]["selector"]["matchLabels"]))["items"]
        return rollout_state(ro, pods)

    def until_state(self, check, predicate, timeout, describe=None):
        def probe():
            s = self.state()
            return predicate(s), describe(s) if describe else s
        return self.wait(check, probe, timeout)

    def apply_binding(self, env, check="binding-rendered"):
        """Apply the record with these overrides, then wait until they reached the Rollout."""
        self.k.apply(build_override(self.binding, env))
        if self.rollout_name:
            self.wait_rendered(check, env)

    def expected_env(self, overrides):
        """The plain env the Deployment renders for the bound release, the record's own
        overrides and these overrides."""
        if self._release_env is None:
            rel = self.k.json("-n", self.ns, "get", "componentreleases.openchoreo.dev", self.binding["spec"]["releaseName"])
            self._release_env = rel["spec"]["workload"]["container"].get("env", [])
        record = ((self.binding.get("spec", {}).get("workloadOverrides") or {}).get("container") or {}).get("env", [])
        return expected_env(self._release_env, record, overrides)

    def wait_rendered(self, check, overrides, timeout=120):
        """OpenChoreo re-renders asynchronously: wait until the parked Deployment carries the
        expected env and the Rollout has seen that Deployment generation, so a state read
        afterwards is about this change and not the one before."""
        want = self.expected_env(overrides)

        def probe():
            ro = self.k.json("-n", self.rollout_ns, "get", "rollouts.argoproj.io", self.rollout_name)
            dep = self.k.json("-n", self.rollout_ns, "get", "deployment", ro["spec"]["workloadRef"]["name"])
            return rendered(dep, ro, want), "the Deployment or the Rollout does not show the change yet"

        self.wait(check, probe, timeout)

    def service_url(self):
        svc = self.k.json("-n", self.rollout_ns, "get", "service", self.component)
        return f"http://{self.component}.{self.rollout_ns}.svc.cluster.local:{svc['spec']['ports'][0]['port']}{self.path}"

    def start_load(self, ns, url, requests=None, duration=None, rate=10, tag="load", warmup=10):
        """Start a load Job; its warm-up waits out the network policy catching up with the new pod."""
        job = self.k.yaml(PD_DIR / "drill" / "load-job.yaml")[0]
        name = f"pd-{tag}-{secrets.token_hex(3)}"
        job["metadata"].update(name=name, namespace=ns)
        args = ["load", "-url", url, "-rate", str(rate), "-timeout", "2s", "-warmup", f"{warmup}s"]
        args += ["-requests", str(requests)] if requests else ["-duration", f"{duration}s"]
        seconds = (duration if duration else int(requests / rate) + 5) + warmup
        job["spec"]["activeDeadlineSeconds"] = seconds + 90
        container = job["spec"]["template"]["spec"]["containers"][0]
        container.update(image=self.image, args=args)
        self.k.kubectl("create", "-f", "-", stdin=json.dumps(job))
        return ns, name, seconds

    def finish_load(self, check, handle):
        ns, name, seconds = handle

        def done():
            job = self.k.json("-n", ns, "get", "job", name)
            st = job.get("status", {})
            if st.get("failed"):
                raise CheckFailed(check, f"load Job {ns}/{name} failed")
            return bool(st.get("succeeded")), st

        self.wait(check, done, seconds + 120)
        return parse_load_summary(self.k.kubectl("-n", ns, "logs", f"job/{name}").stdout)

    def load(self, check, requests=None, duration=None, rate=10, url=None, ns=None):
        return self.finish_load(check, self.start_load(ns or self.rollout_ns, url or self.service_url(),
                                                       requests=requests, duration=duration, rate=rate))

    def analysis_run(self, ns, rollout_name, canary_hash):
        runs = self.k.json("-n", ns, "get", "analysisruns.argoproj.io")["items"]
        mine = [r for r in runs
                if r["metadata"].get("labels", {}).get("rollouts-pod-template-hash") == canary_hash
                and any(o.get("name") == rollout_name for o in r["metadata"].get("ownerReferences", []))]
        mine.sort(key=lambda r: r["metadata"].get("creationTimestamp", ""))
        return mine[-1] if mine else None

    def promql(self, expr):
        out = self.script("scripts/observability/promql.sh", "query", "--via", "apiserver", expr).stdout
        series = []
        for line in out.splitlines():
            if "\t" in line:
                labels, value = line.rsplit("\t", 1)
                series.append((json.loads(labels), float(value)))
        return series

    # --- steps --------------------------------------------------------------------------------

    def step0(self):
        if self.env.get("DRILL_SKIP_PRECHECKS") != "1":
            # The layer must work before the drill changes anything. production-rollouts-healthy
            # is left out: baseline-healthy judges the drill's own Rollout (and takes one that a
            # killed run left mid-canary back to Healthy), and another component's canary paused
            # for its team is no reason to refuse the drill.
            self.timed("preconditions-verify", lambda: self._script_ok(
                "scripts/progressive-delivery/verify-progressive-delivery.sh", "--skip", "production-rollouts-healthy"))
            self.timed("preconditions-policies", lambda: self._script_ok("scripts/policies/verify-policies.sh", "--require-rollouts"))
        if self.component == "rollout-drill" and self.ns == "default":
            self.timed("apply-drill", lambda: self._script_ok("scripts/progressive-delivery/apply-drill.sh"))
        self.timed("baseline-applied", self._apply_baseline)
        self.timed("baseline-healthy", self._baseline_healthy)
        self.timed("policies-clean", self._no_violations)
        self.timed("plain-deployment-denied", self._plain_deployment_denied)

    def _script_ok(self, path, *args):
        result = self.script(path, *args, check=False)
        if result.returncode != 0:
            fails = [ln for ln in result.stdout.splitlines() if ln.startswith("FAIL")] or [result.stderr.strip()[-300:]]
            raise CheckFailed(path, f"{path} exited {result.returncode}: {'; '.join(fails)[:400]}")
        return result.stdout.strip().splitlines()[-1] if result.stdout.strip() else ""

    def _apply_baseline(self):
        record = self.record_dir / "production.yaml"
        if record.exists():
            self.binding = self.k.yaml(record)[0]
            self._script_ok("scripts/progressive-delivery/apply-release.sh", self.component, self.ns)
            self.meta["baseline_release"] = self.binding["spec"]["releaseName"]
            return f"committed record {self.binding['spec']['releaseName']}"
        dev = self.k.json("-n", self.ns, "get", "releasebinding", f"{self.component}-development")
        comp = self.k.json("-n", self.ns, "get", "components.openchoreo.dev", self.component)
        release = dev["spec"]["releaseName"]
        self.binding = {
            "apiVersion": "openchoreo.dev/v1alpha1", "kind": "ReleaseBinding",
            "metadata": {"name": f"{self.component}-production", "namespace": self.ns},
            "spec": {"owner": {"projectName": comp["spec"]["owner"]["projectName"], "componentName": self.component},
                     "environment": PRODUCTION, "releaseName": release,
                     "componentTypeEnvironmentConfigs": {"replicas": 4}}}
        self.first_run = True
        self.apply_binding({})
        self.meta["baseline_release"] = release
        say(f"first run: no record at releases/{self.ns}/{self.component}/production.yaml; bound {release} in memory. "
            f"Record it from the workstation with: just release-canary {self.component} {release} {self.ns}")
        return f"first run, in-memory baseline {release}"

    def _baseline_healthy(self):
        self.find_rollout()
        self.wait_rendered("baseline-healthy", {})
        # A record that differs from what runs (a drill killed part-way) starts a canary: take it
        # through, as the restore would.
        actions = restore_actions(self.state())
        if "retry" in actions:
            self.k.plugin("-n", self.rollout_ns, "retry", "rollout", self.rollout_name, check=False)
        if "promote-full" in actions:
            self.k.plugin("-n", self.rollout_ns, "promote", self.rollout_name, "--full", check=False)
        return self._healthy_note(240)

    def _healthy_note(self, timeout):
        s = self.until_state("baseline-healthy", healthy, timeout)
        return f"{s['stable_ready']}/{s['replicas']} on {s['stable']}"

    def _no_violations(self):
        constraints = self.k.json("get", "constraints")["items"]
        found = [f"{c['metadata']['name']}: {v.get('kind')}/{v.get('name')}"
                 for c in constraints for v in c.get("status", {}).get("violations", []) or []
                 if v.get("namespace") == self.rollout_ns]
        if found:
            raise CheckFailed("policies-clean", "; ".join(found))
        return f"no audit violation in {self.rollout_ns}"

    def _plain_deployment_denied(self):
        name = f"pd-plain-{secrets.token_hex(3)}"
        deployment = {
            "apiVersion": "apps/v1", "kind": "Deployment",
            "metadata": {"name": name, "namespace": self.rollout_ns, "labels": dict(VERIFY_LABEL)},
            "spec": {"replicas": 1, "selector": {"matchLabels": {"app": name}},
                     "template": {"metadata": {"labels": {"app": name}},
                                  "spec": {"containers": [{"name": "main", "image": self.image}]}}}}
        result = self.k.apply(deployment, dry_run=True)
        text = (result.stdout or "") + (result.stderr or "")
        if result.returncode == 0 or "production-requires-argo-rollouts" not in text:
            raise CheckFailed("plain-deployment-denied", f"not denied by production-requires-argo-rollouts: {text.strip()[:300]}")
        return "denied by production-requires-argo-rollouts"

    def step1(self):
        self.apply_binding({self.key: "1.1.0"})
        self.timed("canary-paused", lambda: self._paused_note("canary-paused"))
        s = self.state()
        self.canary1 = s["canary"]
        self.timed("canary-share", self._share)
        self.timed("canary-scraped", self._scraped_hashes)
        self.timed("analysis-healthy", self._analysis_healthy)

    def _paused_note(self, check):
        s = self.until_state(check, paused_at_25, 180)
        return f"step {s['step']}, canary {s['canary']} 1 ready, stable {s['stable']} 3 ready"

    def _share(self):
        summary = self.load("canary-share", requests=200, rate=20)
        share = canary_share(summary, "1.1.0")
        note = f"{summary['version'].get('1.1.0', 0)}/{summary['requests']} on 1.1.0 ({share:.0%})"
        if summary["errors"] or not share_ok(share):
            raise CheckFailed("canary-share", f"{note}, errors {summary['errors']}; want {SHARE_BOUNDS[0]:.0%}-{SHARE_BOUNDS[1]:.0%}")
        return note

    def _scraped_hashes(self):
        def probe():
            series = self.promql(f'up{{namespace="{self.rollout_ns}"}} == 1')
            hashes = {labels.get("rollouts_pod_template_hash") for labels, _ in series} - {None}
            return self.canary1 in hashes and len(hashes) >= 2, sorted(hashes)
        hashes = self.wait("canary-scraped", probe, 120, interval=10)
        self.hashes_seen |= set(hashes)
        return f"up == 1 for hashes {', '.join(hashes)}"

    def _analysis_healthy(self):
        summary = self.load("analysis-healthy", duration=180, rate=5)
        run = self.analysis_run(self.rollout_ns, self.rollout_name, self.canary1)
        if run is None:
            raise CheckFailed("analysis-healthy", f"no AnalysisRun for canary {self.canary1}")
        counts = analysis_counts(run)
        note = ", ".join(f"{m} {c['successful']} ok / {c['failed']} failed" for m, c in counts.items())
        if not analysis_healthy(run) or summary["errors"]:
            raise CheckFailed("analysis-healthy", f"{run['metadata']['name']} {run.get('status', {}).get('phase')}: {note}")
        return f"{run['metadata']['name']} Running: {note}"

    def step2(self):
        self.k.plugin("-n", self.rollout_ns, "promote", self.rollout_name)
        self.timed("promote-healthy", lambda: self._promoted())

    def _promoted(self):
        s = self.until_state("promote-healthy", healthy, 180)
        summary = self.load("promote-healthy", requests=40, rate=20)
        if not only(summary, version="1.1.0", status=200):
            raise CheckFailed("promote-healthy", f"after promote the answers were {summary}")
        self.stable_110 = s["stable"]
        return f"4/4 on {s['stable']}, 40/40 answers on 1.1.0"

    def step3(self):
        self.apply_binding({self.key: "1.2.0"})
        self.timed("manual-abort-paused", lambda: self._paused_note("manual-abort-paused"))
        self.k.plugin("-n", self.rollout_ns, "abort", self.rollout_name)
        self.timed("manual-abort", self._manual_abort)

    def _manual_abort(self):
        s = self.until_state("manual-abort", aborted_to_stable, 60)
        pods = self.k.json("-n", self.rollout_ns, "get", "pods", "-l", f"rollouts-pod-template-hash={s['stable']}")["items"]
        values = sorted({e.get("value") for p in pods if pod_ready(p)
                         for e in p["spec"]["containers"][0].get("env", []) if e.get("name") == self.key})
        if values != ["1.1.0"]:
            raise CheckFailed("manual-abort", f"stable pods report {self.key}={values}, want 1.1.0")
        return f"Degraded, abort=true, 4 stable pods on {self.key}=1.1.0"

    def step4(self):
        self.apply_binding({self.key: "1.1.0"})
        self.timed("abort-recovery", lambda: self._back_to(self.stable_110, "abort-recovery"))

    def _back_to(self, stable, check):
        s = self.until_state(check, healthy, 60)
        if s["stable"] != stable:
            raise CheckFailed(check, f"Healthy on {s['stable']}, a new revision instead of {stable}")
        return f"Healthy on {stable} without a new canary"

    def step5(self):
        handle = self.start_load(self.rollout_ns, self.service_url(), duration=240, rate=10, tag="fault")
        self.apply_binding({self.key: "1.2.0", "FAULT_EVERY": "2"})
        self.timed("auto-abort", lambda: self._auto_abort(handle))
        self.timed("auto-abort-stable", self._stable_serves)

    def _auto_abort(self, handle):
        start = self.clock()
        s = self.until_state("auto-abort", lambda st: st["canary"] != self.stable_110, 120)
        faulty = s["canary"]

        def probe():
            run = self.analysis_run(self.rollout_ns, self.rollout_name, faulty)
            st = self.state()
            ok = run is not None and analysis_ended(run, "Failed", "success-rate") and st["aborted"]
            return ok, (run.get("status", {}).get("phase") if run else "no run", st["phase"], st["aborted"])

        self.wait("auto-abort", probe, 300)
        took = self.clock() - start
        run = self.analysis_run(self.rollout_ns, self.rollout_name, faulty)
        self.k.kubectl("-n", handle[0], "delete", "job", handle[1], "--ignore-not-found", "--wait=false", check=False)
        return f"{run['metadata']['name']} Failed on success-rate, Rollout aborted after {took:.0f}s"

    def _stable_serves(self):
        self.until_state("auto-abort-stable", aborted_to_stable, 120)
        summary = self.load("auto-abort-stable", requests=40, rate=20)
        if not only(summary, version="1.1.0", status=200):
            raise CheckFailed("auto-abort-stable", f"after the abort the answers were {summary}")
        return "40/40 answers 200 on 1.1.0"

    def step6(self):
        self.apply_binding({self.key: "1.1.0"})
        self.timed("auto-abort-recovery", lambda: self._back_to(self.stable_110, "auto-abort-recovery"))

    def step7(self):
        self.failsafe_ns = f"pd-failsafe-{secrets.token_hex(3)}"
        ns = {"apiVersion": "v1", "kind": "Namespace", "metadata": {"name": self.failsafe_ns, "labels": dict(VERIFY_LABEL)}}
        self.k.apply(ns)
        base = self.k.yaml(PD_DIR / "drill" / "failsafe" / "rollouts.yaml")[0]
        template = self.k.yaml(PD_DIR / "analysis" / "success-rate.yaml")[0]
        unreachable = {
            "apiVersion": "argoproj.io/v1alpha1", "kind": "AnalysisTemplate",
            "metadata": {"name": "pd-unreachable", "namespace": self.failsafe_ns, "labels": dict(VERIFY_LABEL)},
            "spec": json.loads(json.dumps(template["spec"]))}
        for m in unreachable["spec"]["metrics"]:
            m["provider"]["prometheus"]["address"] = "http://127.0.0.1:9"
            m["interval"] = "5s"
            m.pop("initialDelay", None)
        self.k.apply(unreachable)
        rollouts = {}
        for name, tmpl, scope in (("pd-unscraped", "success-rate", True), ("pd-unreachable", "pd-unreachable", False)):
            ro = json.loads(json.dumps(base))
            ro["metadata"].update(name=name, namespace=self.failsafe_ns)
            ro["spec"]["selector"]["matchLabels"] = {"app.kubernetes.io/name": name}
            ro["spec"]["template"]["metadata"]["labels"]["app.kubernetes.io/name"] = name
            ro["spec"]["template"]["spec"]["containers"][0]["image"] = self.image
            analysis = ro["spec"]["strategy"]["canary"]["analysis"]
            analysis["templates"] = [{"templateName": tmpl, "clusterScope": True} if scope else {"templateName": tmpl}]
            analysis["args"][0]["value"] = self.failsafe_ns
            self.k.apply(ro)
            rollouts[name] = ro
        self.timed("dashboard-pods-refused", self._dashboard_refuses_pods)
        self.timed("failsafe-updated", lambda: self._update_failsafe(rollouts))
        self.timed("failsafe-unscraped", lambda: self._failsafe("pd-unscraped", "Failed", "canary-scraped", 180))
        self.timed("failsafe-unreachable", lambda: self._failsafe("pd-unreachable", "Error", None, 120))
        self.timed("failsafe-cleanup", self._delete_failsafe)

    def _update_failsafe(self, rollouts):
        """Wait until each fail-safe Rollout is Healthy, then change its template once."""
        for name in rollouts:
            def probe(n=name):
                st = self.state(self.failsafe_ns, n)
                return healthy(st, 1), st
            self.wait("failsafe-updated", probe, 120)
            self.k.kubectl("-n", self.failsafe_ns, "patch", "rollouts.argoproj.io", name, "--type=json", "-p",
                           json.dumps([{"op": "replace", "path": "/spec/template/spec/containers/0/env/0/value", "value": "2.0.0"}]))
        return f"{', '.join(rollouts)} Healthy, then updated to 2.0.0"

    def _failsafe(self, name, phase, metric, timeout):
        start = self.clock()

        def probe():
            ro = self.k.json("-n", self.failsafe_ns, "get", "rollouts.argoproj.io", name)
            canary = ro.get("status", {}).get("currentPodHash")
            run = self.analysis_run(self.failsafe_ns, name, canary)
            ok = run is not None and analysis_ended(run, phase, metric) and bool(ro.get("status", {}).get("abort"))
            return ok, ((run or {}).get("status", {}).get("phase"), ro.get("status", {}).get("phase"))

        self.wait(f"failsafe-{name}", probe, timeout)
        return f"AnalysisRun {phase}{' on ' + metric if metric else ''}, Rollout aborted after {self.clock() - start:.0f}s"

    def _dashboard_refuses_pods(self):
        node = self.k.json("get", "nodes")["items"][0]
        node_ip = next(a["address"] for a in node["status"]["addresses"] if a["type"] == "InternalIP")
        targets = {
            "cluster-ip": "http://argo-rollouts-dashboard.argo-rollouts.svc.cluster.local:3100/rollouts/",
            "node-port": f"http://{node_ip}:30031/rollouts/",
        }
        # The warm-up retries for 5 s, so a refused path is still refused afterwards, and an open one
        # is not mistaken for a refused one while the new pod's address propagates.
        handles = {k: self.start_load(self.failsafe_ns, url, requests=2, rate=2, tag="dash", warmup=5) for k, url in targets.items()}
        control = self.start_load(self.failsafe_ns, "http://argo-rollouts-metrics.argo-rollouts.svc.cluster.local:8090/metrics",
                                  requests=1, rate=1, tag="ctl", warmup=5)
        reached = {k: self.finish_load("dashboard-pods-refused", h) for k, h in handles.items()}
        ctl = self.finish_load("dashboard-pods-refused", control)
        if ctl["status"].get("200") != 1:
            raise CheckFailed("dashboard-pods-refused", f"the control request to the controller's metrics failed: {ctl}")
        leaked = [k for k, s in reached.items() if s["errors"] != s["requests"]]
        if leaked:
            raise CheckFailed("dashboard-pods-refused", f"a pod reached the dashboard through {', '.join(leaked)}: {reached}")
        return "a pod reaches the controller's metrics but neither the dashboard's ClusterIP nor NodePort 30031"

    def _delete_failsafe(self):
        if self.failsafe_ns:
            self.k.kubectl("delete", "namespace", self.failsafe_ns, "--wait=true", "--timeout=120s")
            gone = self.failsafe_ns
            self.failsafe_ns = None
            return f"deleted {gone}"
        return "nothing to delete"

    def step8(self):
        self.timed("dashboard-api", self._dashboard_api)
        self.timed("dashboard-promote-refused", self._dashboard_promote)
        self.timed("rollout-info", self._rollout_info)
        self.timed("verify-promql-rollouts", lambda: self._script_ok("scripts/observability/verify-promql.sh", "rollouts"))
        self.timed("verify-promql-production", lambda: self._script_ok("scripts/observability/verify-promql.sh", "production"))

    def _dashboard_api(self):
        with urllib.request.urlopen(f"{DASHBOARD}/{self.rollout_ns}/info", timeout=10) as resp:
            info = json.load(resp)
        mine = [r for r in info.get("rollouts", []) if r.get("objectMeta", {}).get("name") == self.rollout_name]
        if not mine or mine[0].get("status") != "Healthy" or mine[0].get("strategy") != "Canary":
            listed = [(r.get("objectMeta", {}).get("name"), r.get("status"), r.get("strategy")) for r in info.get("rollouts", [])]
            raise CheckFailed("dashboard-api", f"the dashboard lists {listed}")
        return f"{self.rollout_name} Healthy, strategy Canary"

    def _dashboard_promote(self):
        before = self.k.json("-n", self.rollout_ns, "get", "rollouts.argoproj.io", self.rollout_name)
        req = urllib.request.Request(f"{DASHBOARD}/{self.rollout_ns}/{self.rollout_name}/promote", data=b"{}", method="PUT",
                                     headers={"Content-Type": "application/json"})
        try:
            with urllib.request.urlopen(req, timeout=10) as resp:
                code, body = resp.status, resp.read().decode()
        except urllib.error.HTTPError as e:
            code, body = e.code, e.read().decode()
        after = self.k.json("-n", self.rollout_ns, "get", "rollouts.argoproj.io", self.rollout_name)
        same = (before["metadata"]["generation"] == after["metadata"]["generation"]
                and before["status"].get("phase") == after["status"].get("phase")
                and before["status"].get("currentPodHash") == after["status"].get("currentPodHash"))
        if code < 400 or "forbidden" not in body or not same:
            raise CheckFailed("dashboard-promote-refused", f"HTTP {code}, unchanged={same}: {body[:200]}")
        return f"HTTP {code}, RBAC forbidden, Rollout unchanged"

    def _rollout_info(self):
        def probe():
            info = self.promql(f'rollout_info{{namespace="{self.rollout_ns}",name="{self.rollout_name}",strategy="canary"}}')
            avail = self.promql(f'rollout_info_replicas_available{{namespace="{self.rollout_ns}",name="{self.rollout_name}"}}')
            ok = len(info) == 1 and len(avail) == 1 and avail[0][1] == 4
            return ok, (len(info), [v for _, v in avail])
        self.wait("rollout-info", probe, 120, interval=10)
        if len(self.hashes_seen) < 2:
            raise CheckFailed("rollout-info", f"canary and stable up series were not both seen: {sorted(self.hashes_seen)}")
        return f"one rollout_info series, 4 available, up seen for {len(self.hashes_seen)} hashes"

    def restore(self):
        """Re-apply the committed record (or the in-memory baseline): no drill overrides left."""
        self.shield()
        start = self.clock()
        try:
            if self.failsafe_ns:
                self.k.kubectl("delete", "namespace", self.failsafe_ns, "--wait=false", check=False)
            if self.binding is None:
                self.rows.record("restore", True, 0, "nothing was changed")
                return True
            self.k.apply(build_override(self.binding, {}))
            if self.rollout_name:
                self.wait_rendered("restore", {})
                deadline = self.clock() + 240
                while True:
                    s = self.state()
                    actions = restore_actions(s)
                    if not actions:
                        break
                    if "retry" in actions:
                        self.k.plugin("-n", self.rollout_ns, "retry", "rollout", self.rollout_name, check=False)
                    self.k.plugin("-n", self.rollout_ns, "promote", self.rollout_name, "--full", check=False)
                    if self.clock() >= deadline:
                        raise CheckFailed("restore", f"the Rollout did not return to Healthy: {s}")
                    self.sleep(5)
            self.rows.record("restore", True, self.clock() - start, "record re-applied, no drill overrides, Rollout Healthy")
            return True
        except (CheckFailed, kubemod.KubeError) as e:
            self.rows.record("restore", False, self.clock() - start, str(e))
            return False

    def run(self):
        started = datetime.datetime.now(datetime.UTC)
        self.meta["started"] = started.strftime("%Y-%m-%dT%H:%M:%SZ")
        self.meta["image"] = self.image
        failed = None
        try:
            for step in (self.step0, self.step1, self.step2, self.step3, self.step4, self.step5, self.step6, self.step7, self.step8):
                step()
        except CheckFailed as e:
            failed = e
            if not any(r["check"] == e.check for r in self.rows.rows):
                self.rows.record(e.check, False, 0, e.detail)
        except KeyboardInterrupt:
            failed = CheckFailed("interrupted", "received SIGINT")
            self.rows.record("interrupted", False, 0, failed.detail)
        except Exception as e:  # noqa: BLE001 - any surprise still restores, records and fails the run
            failed = CheckFailed("unexpected-error", f"{type(e).__name__}: {e}")
            self.rows.record("unexpected-error", False, 0, failed.detail)
        finally:
            restored = self.restore()
        self.meta["finished"] = datetime.datetime.now(datetime.UTC).strftime("%Y-%m-%dT%H:%M:%SZ")
        evidence = self.evidence_dir / f"{started.strftime('%Y%m%dT%H%M%SZ')}.md"
        evidence.parent.mkdir(parents=True, exist_ok=True)
        evidence.write_text(render_evidence(self.meta, self.rows.rows))
        say(f"evidence: {evidence.relative_to(ROOT) if evidence.is_relative_to(ROOT) else evidence}")
        if failed:
            say(f"error: the drill failed at {failed.check}: {failed.detail}", file=sys.stderr)
            if not restored:
                say(f"error: restoring the committed record failed too; run: just apply-release {self.component} {self.ns}, "
                    f"then just promote-rollout {self.component} {self.ns} --full", file=sys.stderr)
            return 1
        if not restored:
            say("error: the drill passed, but restoring the committed record failed", file=sys.stderr)
            return 1
        if self.first_run:
            say(f"record the baseline: just release-canary {self.component} {self.meta['baseline_release']} {self.ns}")
        return 0


def main(argv):
    if len(argv) > 2 or any(a.startswith("-") for a in argv):
        print("usage: drill.py [component] [namespace]", file=sys.stderr)
        return 2
    component = argv[0] if argv else "rollout-drill"
    namespace = argv[1] if len(argv) > 1 else "default"
    k = kubemod.Kube()
    rows = Rows(os.environ.get("VERIFY_ROWS") or None)
    raise_on_interrupts()
    return Drill(k, component, namespace, rows, shield=ignore_interrupts).run()


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
