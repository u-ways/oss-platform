#!/usr/bin/env python3
"""Live runtime-security checks (design D9 of add-runtime-security): test, verify and demo.

Every run draws a 6-hex run ID. The probe pod is ``falco-probe-<run id>`` (``falco-demo-<run id>``
for the demo) in the throwaway namespace ``falco-test``, and every marker is
``oss-platform-selftest-<run id>-<step>``, so each assertion matches this run's pod or marker and
never an alert or counter left by an earlier run.

  test    preflight (falco-ready, rules-loaded, sidekick-ping), then the live detection test:
          detect-shell-and-root, no-shell-alert-without-tty, sidekick-counted, sidekick-isolated
  verify  every check of the layer, in the stable order of VERIFY_IDS
  demo    an interactive root shell in a fresh pod; its alerts are printed when the shell exits

Lines use the format of scripts/lib/report.sh (PASS/FAIL/SKIP and a summary line); with
VERIFY_ROWS set, each check also appends one v1 JSON row to that file. Every line is printed
through falco_alerts.printable, so a control character from an alert field (a command line an
attacker chose) never reaches the terminal. The recipe scripts
(scripts/runtime-security/{test-runtime-detection,verify-runtime-security,start-falco-demo}.sh)
check the cluster and export versions.env before they start this. Standard library only; YAML is
read through the pinned yq.

Exit codes: 0 every check passed or was skipped; 1 a check failed; 2 bad usage, or the demo
without a terminal.
"""

from __future__ import annotations

import argparse
import fnmatch
import json
import os
import pathlib
import re
import secrets
import shlex
import signal
import subprocess
import sys
import time
import urllib.parse
from collections.abc import Callable, Iterable
from datetime import UTC, datetime, timedelta
from typing import Any, TextIO

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))
import falco_alerts  # noqa: E402
from falco_alerts import Alert, printable  # noqa: E402

ROOT = pathlib.Path(__file__).resolve().parents[2]
RULES_FILE = ROOT / "platform" / "runtime-security" / "falco" / "rules" / "oss-platform-rules.yaml"
PROMQL = ROOT / "scripts" / "observability" / "promql.sh"

CONTEXT = "k3d-oss-platform"
FALCO_NS = "falco-system"
TEST_NS = "falco-test"
DAEMONSET = "falco"
SIDEKICK = "falco-falcosidekick"
SIDEKICK_PORT = 2801
FALCO_WEB_PORT = 8765
FALCO_SELECTOR = "app.kubernetes.io/name=falco,app.kubernetes.io/instance=falco"
CONFIG_CONFIGMAP = "falco"
ARTIFACTS_ANNOTATION = "oss-platform.dev/artifacts"
RULES_CONFIGMAP = "falco-rules"
RULES_KEY = "oss-platform-rules.yaml"
RULES_LINE = f"/etc/falco/rules.d/{RULES_KEY} | schema validation: ok"
DRIVER_LINE = "Opening 'syscall' source with modern BPF probe"
PROMETHEUS_NS = "openchoreo-observability-plane"
PROMETHEUS_SERVICE = "openchoreo-observability-prometheus"
PROMETHEUS_PORT = 9091
EVENTS_METRIC = "falcosecurity_falcosidekick_falco_events_total"
SYSTEM_LIST = "oss_platform_system_namespaces"

RULE_SHELL = "Interactive shell in workload container"
RULE_ROOT = "Root process in workload container"
RULE_MARKER = "Platform self-test marker"
PLATFORM_RULES = (RULE_SHELL, RULE_ROOT)
MARKER_PREFIX = "oss-platform-selftest-"

ENV_LABEL = "openchoreo.dev/environment"
VERIFY_LABEL = "oss-platform.dev/verify"
MANAGED_BY = ("app.kubernetes.io/managed-by", "oss-platform")
TEST_LABELS = {"app.kubernetes.io/part-of": "oss-platform", "app.kubernetes.io/component": "runtime-security-test"}

# The stable check IDs (add-capstone-demo's layer registry declares them).
VERIFY_IDS = (
    "falco-ready",
    "falco-driver",
    "rules-loaded",
    "sidekick-ping",
    "no-exposure",
    "system-namespaces-covered",
    "guardrails-admit",
    "guardrails-audit-clean",
    "noise-budget",
    "detect-shell-and-root",
    "no-shell-alert-without-tty",
    "sidekick-counted",
    "sidekick-isolated",
    "exempt-system-namespace",
    "exempt-node-process",
    "forwarding",
)
PREFLIGHT_IDS = ("falco-ready", "rules-loaded", "sidekick-ping")
PROBE_IDS = ("detect-shell-and-root", "no-shell-alert-without-tty", "sidekick-counted", "sidekick-isolated")
TEST_IDS = PREFLIGHT_IDS + PROBE_IDS

RECENT = 3600  # seconds: a restart, or a falco container younger than this, is "recent"
# How a container's last run ended when the end was no crash: the runtime lost it, as after a node
# restart (`k3d cluster stop` and `start`, a `docker restart` of the node, a reboot), which kubelet
# reports as Unknown (exit 255) or ContainerStatusUnknown; or it exited 0.
PLANNED_ENDS = ("Unknown", "ContainerStatusUnknown", "Completed")
NOISE_WINDOW = 600
ALERT_WAIT = 60
COUNT_WAIT = 60
FORWARD_WAIT = 120
DEMO_WAIT = 30
DEMO_POD_SECONDS = 3600  # the demo shell's pod outlives a long walkthrough
POLL = 2

POLICED_MESSAGE = "runtime test needs an unpoliced namespace"
NO_TTY_MESSAGE = "start-falco-demo needs a terminal; use just test-runtime-detection for unattended runs"


# --- results -----------------------------------------------------------------------------------


class Fail(Exception):
    """A check failed. The first non-blank line is the reason; more lines go to stderr."""


class Skip(Exception):
    """A check does not apply here; the message is the reason."""


class CommandError(RuntimeError):
    def __init__(self, argv: list[str], returncode: int, output: str):
        shown = " ".join(argv[:7]) + (" …" if len(argv) > 7 else "")
        super().__init__(f"{shown} exited {returncode}: {output.strip()[:400]}")
        self.returncode = returncode
        self.output = output


class Interrupted(BaseException):
    """A signal ended the run; the clean-up still runs."""


def _json_string(text: str) -> str:
    """The text as a JSON string, as scripts/lib/report.sh writes it."""
    s = text.replace("\\", "\\\\").replace('"', '\\"').replace("\n", "\\n").replace("\r", "\\r").replace("\t", "\\t")
    s = "".join(ch for ch in s if ch >= " " and ch != "\x7f")
    return f'"{s}"'


def first_line(text: str) -> str:
    for line in text.splitlines():
        if line.strip():
            return line.strip()
    return ""


class Reporter:
    """PASS/FAIL/SKIP lines and the summary, byte for byte as scripts/lib/report.sh prints them."""

    def __init__(self, out: TextIO | None = None, err: TextIO | None = None, rows: str | None = None,
                 clock: Callable[[], float] = time.monotonic):
        self.out = out or sys.stdout
        self.err = err or sys.stderr
        self.rows = rows if rows is not None else os.environ.get("VERIFY_ROWS", "")
        self.clock = clock
        self.passed = self.failed = self.skipped = 0

    def _row(self, name: str, status: str, seconds: float, detail: str) -> None:
        if not self.rows:
            return
        with open(self.rows, "a", encoding="utf-8") as fh:
            fh.write(f'{{"v":1,"check":{_json_string(name)},"status":"{status}","seconds":{int(seconds)},'
                     f'"detail":{_json_string(detail)}}}\n')

    def record(self, name: str, status: str, detail: str = "", seconds: float = 0.0) -> None:
        if status == "pass":
            self.out.write(f"PASS {name}\n")
            self.passed += 1
            self._row(name, "pass", seconds, "")
            if detail.strip():
                self.err.write("".join(f"    {printable(line)}\n" for line in detail.splitlines()))
                self.err.flush()
        elif status == "skip":
            reason = detail or "skipped"
            self.out.write(f"SKIP {name}: {printable(reason)}\n")
            self.skipped += 1
            self._row(name, "skip", 0, reason)
        else:
            reason = first_line(detail) or "failed"
            self.out.write(f"FAIL {name}: {printable(reason)}\n")
            if "\n" in detail.strip():
                self.err.write("".join(f"    {printable(line)}\n" for line in detail.strip("\n").splitlines()))
            self.failed += 1
            self._row(name, "fail", seconds, reason)
        self.out.flush()

    def check(self, name: str, fn: Callable[[], str | None]) -> bool:
        start = self.clock()
        try:
            info = fn() or ""
        except Skip as exc:
            self.record(name, "skip", str(exc))
            return True
        except (Fail, CommandError) as exc:
            self.record(name, "fail", str(exc), self.clock() - start)
            return False
        self.record(name, "pass", info, self.clock() - start)
        return True

    def summary(self) -> int:
        text = f"{self.passed} passed, {self.failed} failed"
        if self.skipped:
            text += f", {self.skipped} skipped"
        self.out.write(text + "\n")
        self.out.flush()
        return 0 if self.failed == 0 else 1


# --- processes -----------------------------------------------------------------------------------


def dedicated_kubeconfig(env: dict[str, str]) -> str:
    state = env.get("XDG_STATE_HOME") or str(pathlib.Path(env.get("HOME", "~")).expanduser() / ".local" / "state")
    return str(pathlib.Path(state) / "oss-platform" / "kubeconfig")


def utcnow() -> datetime:
    return datetime.now(UTC)


def rfc3339(moment: datetime) -> str:
    return moment.astimezone(UTC).strftime("%Y-%m-%dT%H:%M:%SZ")


def parse_time(text: str) -> datetime:
    return datetime.fromisoformat(text.replace("Z", "+00:00"))


class Shell:
    """The only process launcher. Every kubectl call names the platform's context, and a foreign
    KUBECONFIG is refused before anything runs, so a check can never act on another cluster."""

    def __init__(self, env: dict[str, str] | None = None, runner: Callable[..., subprocess.CompletedProcess] = subprocess.run,
                 sleep: Callable[[float], None] = time.sleep, clock: Callable[[], float] = time.monotonic,
                 now: Callable[[], datetime] = utcnow):
        self.env = dict(os.environ if env is None else env)
        want = dedicated_kubeconfig(self.env)
        if self.env.get("KUBECONFIG", "") != want:
            raise SystemExit(f"error: KUBECONFIG is '{self.env.get('KUBECONFIG', '')}', not the platform's dedicated {want}; "
                             "run this through its just recipe")
        self.runner, self.sleep, self.clock, self.now = runner, sleep, clock, now

    def run(self, argv: list[str], input: str | None = None, check: bool = True, timeout: float = 120,
            detach: bool = False) -> subprocess.CompletedProcess:
        """Run a command; detach starts it in its own session, so a Ctrl+C at the terminal cannot stop
        it (the clean-up)."""
        kwargs: dict[str, Any] = {"capture_output": True, "text": True, "env": self.env, "timeout": timeout}
        if detach:
            kwargs["start_new_session"] = True
        if input is None:
            kwargs["stdin"] = subprocess.DEVNULL
        else:
            kwargs["input"] = input
        try:
            result = self.runner(argv, **kwargs)
        except subprocess.TimeoutExpired as exc:
            raise CommandError(argv, 124, f"timed out after {timeout}s") from exc
        if check and result.returncode != 0:
            raise CommandError(argv, result.returncode, (result.stderr or "") + (result.stdout or ""))
        return result

    def kubectl_argv(self, *args: str) -> list[str]:
        return ["kubectl", "--context", CONTEXT, *[str(a) for a in args]]

    def kubectl(self, *args: str, input: str | None = None, check: bool = True, timeout: float = 120,
                detach: bool = False) -> subprocess.CompletedProcess:
        return self.run(self.kubectl_argv(*args), input=input, check=check, timeout=timeout, detach=detach)

    def json(self, *args: str) -> Any:
        argv = self.kubectl_argv(*args, "-o", "json")
        out = self.run(argv).stdout
        try:
            return json.loads(out)
        except json.JSONDecodeError as exc:
            raise CommandError(argv, 0, f"not JSON: {out[:200]}") from exc

    def api_get(self, path: str, check: bool = True, timeout: float = 30) -> subprocess.CompletedProcess:
        return self.kubectl("get", "--raw", path, check=check, timeout=timeout)

    def tty(self, *kubectl_args: str, timeout: float = 60) -> subprocess.CompletedProcess:
        """A kubectl call given a pseudo-terminal by util-linux script, so `exec -it` gets a TTY with
        nobody at a terminal."""
        command = shlex.join(self.kubectl_argv(*kubectl_args))
        return self.run(["script", "-qec", command, "/dev/null"], check=False, timeout=timeout)

    def poll(self, probe: Callable[[], Any], timeout: float, interval: float = POLL) -> Any:
        """Call probe until it returns something truthy or the time is up; return the last value."""
        deadline = self.clock() + timeout
        while True:
            value = probe()
            if value or self.clock() >= deadline:
                return value
            self.sleep(interval)


# --- pure logic (unit tested) ------------------------------------------------------------------


def run_id() -> str:
    return secrets.token_hex(3)


def marker(run: str, step: str) -> str:
    return f"{MARKER_PREFIX}{run}-{step}"


def short_id(container_id: str) -> str:
    """The 12-character container ID Falco prints, from containerd://<64 hex> or <64 hex>."""
    return container_id.split("://", 1)[-1][:12]


def read_system_namespaces(shell: Shell, rules_file: pathlib.Path = RULES_FILE) -> list[str]:
    """The Falco system-namespace list, read from the rules file itself (no second copy)."""
    out = shell.run(["yq", "-o=json", "-I=0", f'[.[] | select(.list == "{SYSTEM_LIST}") | .items[]]', str(rules_file)]).stdout
    names = json.loads(out or "[]")
    if not names:
        raise Fail(f"{rules_file}: no list {SYSTEM_LIST}")
    return [str(n) for n in names]


def pod_manifest(name: str, image: str, sleep_seconds: int = 600) -> dict[str, Any]:
    """The root busybox probe pod: no environment label anywhere, so the guardrails never select it."""
    return {
        "apiVersion": "v1",
        "kind": "Pod",
        "metadata": {"name": name, "namespace": TEST_NS, "labels": dict(TEST_LABELS)},
        "spec": {
            "restartPolicy": "Never",
            "terminationGracePeriodSeconds": 1,
            "automountServiceAccountToken": False,
            "securityContext": {"runAsUser": 0},
            "containers": [{"name": "probe", "image": image, "command": ["sleep", str(sleep_seconds)]}],
        },
    }


def namespace_manifest() -> dict[str, Any]:
    """falco-test: labelled as part of the platform, never with the environment label."""
    return {"apiVersion": "v1", "kind": "Namespace", "metadata": {"name": TEST_NS, "labels": dict(TEST_LABELS)}}


def evaluate_probe(alerts: list[Alert], pod: str, run: str, container_id: str | None = None) -> dict[str, tuple[bool, str]]:
    """The verdicts of detect-shell-and-root and no-shell-alert-without-tty for this run's pod (and,
    when given, its container ID, as Falco prints it).

    detect-shell-and-root: a root alert for `id` (step 5); for marker b (a shell with a terminal)
    the self-test alert, a shell alert with the same PID and a root alert with that PID whose
    process is sh. no-shell-alert-without-tty: for marker a (a shell without a terminal) the
    self-test alert and a root alert with the same PID, and no shell alert with that PID.
    """
    mine = [a for a in alerts if a.namespace == TEST_NS and a.pod == pod
            and (container_id is None or a.container_id == container_id)]

    def marked(step: str) -> Alert | None:
        tag = marker(run, step)
        return next((a for a in mine if a.rule == RULE_MARKER and tag in (a.cmdline or "")), None)

    def with_pid(rule: str, pid: int | None) -> list[Alert]:
        return [a for a in mine if a.rule == rule and pid is not None and a.pid == pid]

    verdicts: dict[str, tuple[bool, str]] = {}
    root_id = [a for a in mine if a.rule == RULE_ROOT and a.proc == "id"]
    b = marked("b")
    problems = []
    if not root_id:
        problems.append(f"no '{RULE_ROOT}' alert for id in {TEST_NS}/{pod}")
    if b is None:
        problems.append(f"Falco did not observe marker {marker(run, 'b')} (a shell with a terminal)")
    else:
        if not with_pid(RULE_SHELL, b.pid):
            problems.append(f"no '{RULE_SHELL}' alert with the PID {b.pid} of the terminal shell")
        if not [a for a in with_pid(RULE_ROOT, b.pid) if a.proc == "sh"]:
            problems.append(f"no '{RULE_ROOT}' alert for sh with the PID {b.pid} of the terminal shell")
    verdicts["detect-shell-and-root"] = (not problems, "; ".join(problems) or
                                         f"id, and the terminal shell (PID {b.pid if b else '?'}) raised both rules")

    a = marked("a")
    problems = []
    if a is None:
        problems.append(f"Falco did not observe marker {marker(run, 'a')} (a shell without a terminal)")
    else:
        if not with_pid(RULE_ROOT, a.pid):
            problems.append(f"no '{RULE_ROOT}' alert with the PID {a.pid} of the shell without a terminal")
        shells = with_pid(RULE_SHELL, a.pid)
        if shells:
            problems.append(f"'{RULE_SHELL}' fired for the shell without a terminal (PID {a.pid})")
    verdicts["no-shell-alert-without-tty"] = (not problems, "; ".join(problems) or
                                              f"the shell without a terminal (PID {a.pid if a else '?'}) raised no shell alert")
    return verdicts


def probe_complete(alerts: list[Alert], pod: str, run: str, container_id: str | None = None) -> bool:
    return all(ok for ok, _ in evaluate_probe(alerts, pod, run, container_id).values())


def exempt_verdict(alerts: list[Alert], tag: str, namespace: str | None, container_id: str,
                   extra: Callable[[Alert], bool] = lambda _a: False) -> tuple[bool, str]:
    """A positive control: the self-test alert for the marker arrived with the expected namespace
    (None: no Kubernetes metadata) and container ID, and no platform rule fired for its PID (or
    for any alert `extra` selects)."""
    seen = [a for a in alerts if a.rule == RULE_MARKER and tag in (a.cmdline or "")]
    if not seen:
        return False, f"Falco did not observe the marker {tag}"
    hit = next((a for a in seen if a.namespace == namespace and a.container_id == container_id), None)
    if hit is None:
        got = ", ".join(f"ns={printable(a.namespace or '-')} id={printable(a.container_id or '-')}" for a in seen)
        want = f"ns={namespace or '-'} id={container_id}"
        return False, f"the marker {tag} arrived as {got}, not {want}"
    fired = [a for a in alerts if a.rule in PLATFORM_RULES and (a.pid == hit.pid or extra(a))]
    if fired:
        return False, "a platform rule fired for an exempt process: " + "; ".join(
            f"{a.rule} (pid {a.pid}, {printable(a.proc or '-')}, ns {printable(a.namespace or '-')})" for a in fired)
    return True, f"marker {tag} seen with ns={namespace or '-'} id={container_id} (pid {hit.pid}); no platform alert"


def falco_status(pod: dict[str, Any]) -> dict[str, Any]:
    """The status of the pod's falco container ({} when it has none yet)."""
    return next((cs for cs in (pod.get("status") or {}).get("containerStatuses") or [] if cs.get("name") == "falco"), {})


def falco_started(pod: dict[str, Any]) -> datetime | None:
    """When the pod's running falco container started (its log begins there), else the pod's start."""
    started = ((falco_status(pod).get("state") or {}).get("running") or {}).get("startedAt")
    started = started or (pod.get("status") or {}).get("startTime") or pod["metadata"].get("creationTimestamp")
    return parse_time(started) if started else None


def recent_restart(status: dict[str, Any], now: datetime) -> tuple[str, bool] | None:
    """(description, crashed) when the container's last run ended within RECENT, else None. Only
    an end outside PLANNED_ENDS counts as a crash: a node restart restarts every container without
    anything being wrong with Falco."""
    if not status.get("restartCount"):
        return None
    ended = (status.get("lastState") or {}).get("terminated") or {}
    finished = ended.get("finishedAt")
    if not finished or (now - parse_time(finished)).total_seconds() >= RECENT:
        return None
    reason = ended.get("reason") or "no reason"
    text = (f"restarted at {finished} ({reason}, exit code {ended.get('exitCode', '?')}; "
            f"{status['restartCount']} restarts)")
    return text, reason not in PLANNED_ENDS


def noise_offenders(alerts: Iterable[Alert], system: Iterable[str]) -> list[Alert]:
    names = set(system)
    return [a for a in alerts if a.namespace in names and a.rule != RULE_MARKER]


def gatekeeper_exclusions(config: dict[str, Any]) -> list[str]:
    """The namespaces (and prefix patterns) the Gatekeeper Config excludes from every process."""
    out: list[str] = []
    for entry in (config.get("spec") or {}).get("match") or []:
        if "*" in (entry.get("processes") or []):
            out.extend(str(n) for n in entry.get("excludedNamespaces") or [])
    return out


def uncovered_namespaces(namespaces: list[dict[str, Any]], exclusions: list[str], system: Iterable[str]) -> list[str]:
    """Live namespaces the Config excludes or the foundation marks as platform-owned, but which the
    Falco list misses; falco-test, verification namespaces and environment namespaces are skipped."""
    listed = set(system)
    out = []
    for ns in namespaces:
        meta = ns.get("metadata") or {}
        name = meta.get("name", "")
        labels = meta.get("labels") or {}
        if name == TEST_NS or VERIFY_LABEL in labels or ENV_LABEL in labels or name in listed:
            continue
        reasons = []
        pattern = next((p for p in exclusions if fnmatch.fnmatchcase(name, p)), None)
        if pattern:
            reasons.append(f"the Gatekeeper Config excludes {pattern}")
        if labels.get(MANAGED_BY[0]) == MANAGED_BY[1]:
            reasons.append(f"labelled {MANAGED_BY[0]}={MANAGED_BY[1]}")
        if reasons:
            out.append(f"{name} ({', '.join(reasons)})")
    return out


_SAMPLE = re.compile(r"^(?P<name>[A-Za-z_:][A-Za-z0-9_:]*)(?:\{(?P<labels>.*)\})?\s+(?P<value>\S+)")
_LABEL = re.compile(r'([A-Za-z_][A-Za-z0-9_]*)="((?:[^"\\]|\\.)*)"')


def metric_sum(text: str, metric: str, **match: str) -> float:
    """The sum of every sample of the metric whose labels include the given values (Prometheus text)."""
    total = 0.0
    for line in text.splitlines():
        if not line or line.startswith("#"):
            continue
        m = _SAMPLE.match(line)
        if not m or m.group("name") != metric:
            continue
        labels = {k: v.encode().decode("unicode_escape") for k, v in _LABEL.findall(m.group("labels") or "")}
        if all(labels.get(k) == v for k, v in match.items()):
            try:
                total += float(m.group("value"))
            except ValueError:
                continue
    return total


def promql_value(output: str) -> float | None:
    """The value of promql.sh query's single line "<labels JSON><TAB><value>", or None for no data."""
    values = []
    for line in output.splitlines():
        if "\t" in line:
            try:
                values.append(float(line.rsplit("\t", 1)[1]))
            except ValueError:
                continue
    return sum(values) if values else None


# --- the session -------------------------------------------------------------------------------


class Session:
    """One run: its ID, the versions it was started with, and the probe it creates."""

    def __init__(self, shell: Shell, env: dict[str, str] | None = None, run: str | None = None,
                 rules_file: pathlib.Path = RULES_FILE, promql: pathlib.Path = PROMQL):
        self.shell = shell
        env = dict(os.environ if env is None else env)
        self.falco_version = env.get("FALCO_VERSION", "")
        self.test_image = env.get("FALCO_TEST_IMAGE", "")
        plugin_ref = env.get("FALCO_CONTAINER_PLUGIN_REF", "")
        if not self.falco_version or not self.test_image or not plugin_ref:
            raise SystemExit("error: FALCO_VERSION, FALCO_TEST_IMAGE and FALCO_CONTAINER_PLUGIN_REF are not set; "
                             "run this through its just recipe")
        self.plugin_version = plugin_ref.split("@", 1)[0].rsplit(":", 1)[-1]
        self.run = run or run_id()
        self.rules_file = rules_file
        self.promql = promql
        self.pod = f"falco-probe-{self.run}"
        self.probe_done = False
        self.probe_error: str | None = None
        self.probe_results: dict[str, tuple[bool, str]] = {}
        self.probe_cid: str | None = None
        self.namespace_created = False

    # -- cluster reads --

    def falco_pods(self) -> list[dict[str, Any]]:
        pods = self.shell.json("-n", FALCO_NS, "get", "pods", "-l", FALCO_SELECTOR).get("items", [])
        return [p for p in pods if not p["metadata"].get("deletionTimestamp")]

    def falco_pod(self) -> dict[str, Any]:
        pods = [p for p in self.falco_pods() if (p.get("status") or {}).get("phase") == "Running"]
        if not pods:
            raise Fail(f"no running Falco pod in {FALCO_NS}")
        return sorted(pods, key=lambda p: p["metadata"].get("creationTimestamp", ""))[-1]

    def falco_age(self, pod: dict[str, Any]) -> float:
        """Seconds since the pod's falco container started, which is where its log begins."""
        started = falco_started(pod)
        return (self.shell.now() - started).total_seconds() if started else 0.0

    def falco_log(self, pod: str) -> str:
        return self.shell.kubectl("-n", FALCO_NS, "logs", pod, "-c", "falco", "--tail=-1", timeout=60).stdout

    def alerts_since(self, since: datetime) -> list[Alert]:
        out = self.shell.kubectl("-n", FALCO_NS, "logs", "-l", FALCO_SELECTOR, "-c", "falco",
                                 f"--since-time={rfc3339(since)}", "--tail=-1", "--max-log-requests=10", timeout=60).stdout
        return falco_alerts.parse_alerts(out.splitlines())

    def container_id(self, pod: dict[str, Any], container: str) -> str:
        for status in (pod.get("status") or {}).get("containerStatuses") or []:
            if status.get("name") == container and status.get("containerID"):
                return short_id(status["containerID"])
        raise Fail(f"pod {pod['metadata']['name']} has no running container {container}")

    def system_namespaces(self) -> list[str]:
        return read_system_namespaces(self.shell, self.rules_file)

    # -- checks --

    def falco_ready(self) -> str:
        ds = self.shell.json("-n", FALCO_NS, "get", "daemonset", DAEMONSET)
        st = ds.get("status") or {}
        desired, ready, updated = (st.get(k, 0) for k in ("desiredNumberScheduled", "numberReady", "updatedNumberScheduled"))
        if not desired or ready != desired or updated != desired:
            raise Fail(f"daemonset {FALCO_NS}/{DAEMONSET}: {ready}/{desired} ready, {updated} updated")
        now = self.shell.now()
        notes = []
        for pod in self.falco_pods():
            restart = recent_restart(falco_status(pod), now)
            if restart is None:
                continue
            text, crashed = restart
            if crashed:
                raise Fail(f"container falco of pod {pod['metadata']['name']} {text}")
            notes.append(f"; container falco of pod {pod['metadata']['name']} {text}, a node or runtime restart, not a crash")
        top = self.shell.kubectl("-n", FALCO_NS, "top", "pod", "-l", FALCO_SELECTOR, "--containers", "--no-headers",
                                 check=False, timeout=30)
        usage = " ".join(top.stdout.split()) if top.returncode == 0 else "kubectl top unavailable"
        return f"{ready}/{desired} ready; usage (pod container cpu memory): {usage}" + "".join(notes)

    def falco_driver(self) -> str:
        pod = self.falco_pod()
        name = pod["metadata"]["name"]
        raw = self.shell.api_get(f"/api/v1/namespaces/{FALCO_NS}/pods/{name}:8765/proxy/versions").stdout
        try:
            versions = json.loads(raw)
        except json.JSONDecodeError as exc:
            raise Fail(f"/versions of pod {name} is not JSON: {raw.strip()[:200]}") from exc
        got = versions.get("falco_version", "")
        if got != self.falco_version:
            raise Fail(f"pod {name} runs Falco {got or '?'}, not the pinned {self.falco_version}")
        plugin = (versions.get("plugin_versions") or {}).get("container", "")
        if plugin != self.plugin_version:
            raise Fail(f"pod {name} loaded container plugin {plugin or '?'}, not the pinned {self.plugin_version}")
        config = self.shell.json("-n", FALCO_NS, "get", "configmap", CONFIG_CONFIGMAP).get("data", {}).get("falco.yaml", "")
        kind = self.shell.run(["yq", "-r", ".engine.kind // \"\""], input=config).stdout.strip()
        if kind != "modern_ebpf":
            raise Fail(f"ConfigMap {FALCO_NS}/{CONFIG_CONFIGMAP} sets engine.kind '{kind}', not modern_ebpf")
        note = ""
        if self.falco_age(pod) < RECENT:
            if DRIVER_LINE not in self.falco_log(name):
                raise Fail(f"the falco container of pod {name} started less than an hour ago, but its log lacks \"{DRIVER_LINE}\"")
            note = "; its log shows the modern BPF probe opened"
        return (f"Falco {got} (engine {versions.get('engine_version_semver', '?')}, container plugin {plugin}) "
                f"with engine.kind modern_ebpf{note}")

    def rules_loaded(self) -> str:
        ds = self.shell.json("-n", FALCO_NS, "get", "daemonset", DAEMONSET)
        template = (((ds.get("spec") or {}).get("template") or {}).get("metadata") or {}).get("annotations") or {}
        want = template.get("checksum/rules", "")
        pods = self.falco_pods()
        if not pods:
            raise Fail(f"no Falco pod in {FALCO_NS}")
        for pod in pods:
            annotations = pod["metadata"].get("annotations") or {}
            got = annotations.get("checksum/rules", "")
            if got != want:
                raise Fail(f"pod {pod['metadata']['name']} runs rules checksum {got[:12] or '?'}, "
                           f"the DaemonSet template {want[:12] or '?'}: the roll-out is not finished")
            art, want_art = annotations.get(ARTIFACTS_ANNOTATION, ""), template.get(ARTIFACTS_ANNOTATION, "")
            if not want_art or art != want_art:
                raise Fail(f"pod {pod['metadata']['name']} runs artefacts {art[:12] or '?'} ({ARTIFACTS_ANNOTATION}), "
                           f"the DaemonSet template {want_art[:12] or '?'}: the ruleset or container plugin reference "
                           "changed and the roll-out is not finished; run just install-falco")
            ready = [c for c in (pod.get("status") or {}).get("conditions") or [] if c.get("type") == "Ready"]
            if not ready or ready[0].get("status") != "True":
                raise Fail(f"pod {pod['metadata']['name']} is not Ready, so Falco has not loaded every rules file")
        held = self.shell.json("-n", FALCO_NS, "get", "configmap", RULES_CONFIGMAP).get("data", {}).get(RULES_KEY)
        if held is None:
            raise Fail(f"ConfigMap {FALCO_NS}/{RULES_CONFIGMAP} has no key {RULES_KEY}")
        if held.rstrip("\n") != self.rules_file.read_text(encoding="utf-8").rstrip("\n"):
            raise Fail(f"{RULES_KEY} in ConfigMap {FALCO_NS}/{RULES_CONFIGMAP} differs from the repository file; "
                       "run just install-falco")
        note = ""
        newest = self.falco_pod()
        if self.falco_age(newest) < RECENT:
            if RULES_LINE not in self.falco_log(newest["metadata"]["name"]):
                raise Fail(f"the falco container of pod {newest['metadata']['name']} started less than an hour ago, "
                           f"but its log lacks \"{RULES_LINE}\"")
            note = "; its log shows the schema validation"
        return (f"checksum/rules {want[:12]} and artefacts {template.get(ARTIFACTS_ANNOTATION, '')[:12]} on every pod, "
                f"and the cluster holds the repository's rules{note}")

    def sidekick_ping(self) -> str:
        out = self.shell.api_get(f"/api/v1/namespaces/{FALCO_NS}/services/{SIDEKICK}:http/proxy/ping").stdout.strip()
        if out != "pong":
            raise Fail(f"Falcosidekick /ping answered '{out[:80]}', not pong")
        return "pong through the API server service proxy"

    def no_exposure(self) -> str:
        services = self.shell.json("-n", FALCO_NS, "get", "services").get("items", [])
        exposed = [f"{s['metadata']['name']} ({s['spec'].get('type')})" for s in services
                   if (s.get("spec") or {}).get("type") != "ClusterIP"]
        workloads = self.shell.json("-n", FALCO_NS, "get", "deployments,statefulsets").get("items", [])
        extra = [f"{w['kind']} {w['metadata']['name']}" for w in workloads
                 if re.search(r"(^|-)(ui|redis)(-|$)", w["metadata"]["name"])]
        problems = []
        if exposed:
            problems.append("Services that are not ClusterIP: " + ", ".join(exposed))
        if extra:
            problems.append("a UI or Redis workload: " + ", ".join(extra))
        if problems:
            raise Fail("; ".join(problems))
        return f"{len(services)} Services, all ClusterIP; no UI, no Redis"

    def system_namespaces_covered(self) -> str:
        system = self.system_namespaces()
        config = self.shell.kubectl("-n", "gatekeeper-system", "get", "configs.config.gatekeeper.sh", "config", "-o", "json",
                                    check=False)
        exclusions = gatekeeper_exclusions(json.loads(config.stdout)) if config.returncode == 0 else []
        namespaces = self.shell.json("get", "namespaces").get("items", [])
        missing = uncovered_namespaces(namespaces, exclusions, system)
        if missing:
            raise Fail(f"not in the Falco list {SYSTEM_LIST}: " + "; ".join(missing))
        source = "the Gatekeeper Config and" if config.returncode == 0 else "(no Gatekeeper Config) only"
        return f"every namespace from {source} the managed-by mark is in the list of {len(system)}"

    def guardrails_admit(self) -> str:
        ds = self.shell.json("-n", FALCO_NS, "get", "daemonset", DAEMONSET)
        template = ds["spec"]["template"]
        meta = template.get("metadata") or {}
        pod = {"apiVersion": "v1", "kind": "Pod",
               "metadata": {"name": f"falco-admission-{self.run}", "namespace": FALCO_NS,
                            "labels": meta.get("labels") or {}, "annotations": meta.get("annotations") or {}},
               "spec": template["spec"]}
        result = self.shell.kubectl("create", "--dry-run=server", "-f", "-", input=json.dumps(pod), check=False)
        if result.returncode != 0:
            raise Fail(f"a Pod from the Falco DaemonSet template was refused in {FALCO_NS}: "
                       f"{first_line(result.stderr or result.stdout)}")
        events = self.shell.json("-n", FALCO_NS, "get", "events", "--field-selector", "reason=FailedCreate").get("items", [])
        if events:
            raise Fail(f"{len(events)} FailedCreate events in {FALCO_NS}\n" + "\n".join(
                f"{(e.get('involvedObject') or {}).get('kind', '?')} {(e.get('involvedObject') or {}).get('name', '?')}: "
                f"{' '.join(str(e.get('message', '')).split())}" for e in events))
        return f"a Pod from the DaemonSet template is admitted in {FALCO_NS} (server-side dry run); no FailedCreate event"

    def guardrails_audit_clean(self) -> str:
        result = self.shell.kubectl("get", "constraints", "-o", "json", check=False)
        if result.returncode != 0:
            raise Skip("the Gatekeeper constraints API is missing")
        items = json.loads(result.stdout).get("items", [])
        bad = [f"{c['metadata']['name']}: {v.get('kind')} {v.get('name')}: {v.get('message', '')}"
               for c in items for v in (c.get("status") or {}).get("violations") or [] if v.get("namespace") == FALCO_NS]
        if bad:
            raise Fail(f"{len(bad)} audit violations in {FALCO_NS}\n" + "\n".join(bad))
        audits = sorted((c.get("status") or {}).get("auditTimestamp", "") for c in items)
        last = audits[0] if audits and audits[0] else "not yet"
        return f"{len(items)} constraints, no violation in {FALCO_NS}; oldest last audit {last}"

    def noise_budget(self) -> str:
        now = self.shell.now()
        start = now - timedelta(seconds=NOISE_WINDOW)
        # The log of a falco container begins when it started: a younger container narrows the window.
        started = [t for t in (falco_started(p) for p in self.falco_pods()) if t is not None]
        if started and max(started) > start:
            start = max(started)
        alerts = self.alerts_since(start)
        offenders = noise_offenders(alerts, self.system_namespaces())
        window = f"window {rfc3339(start)} to {rfc3339(now)} ({int((now - start).total_seconds())} s)"
        if offenders:
            raise Fail(f"{len(offenders)} alerts from platform namespaces in the {window}\n"
                       + "\n".join(falco_alerts.format_tsv(a) for a in offenders))
        return f"no alert from a platform namespace in the {window} ({len(alerts)} alerts in all)"

    # -- the live probe --

    def create_test_namespace(self) -> None:
        self.shell.kubectl("delete", "namespace", TEST_NS, "--ignore-not-found", "--wait", "--timeout=120s", timeout=150)
        self.shell.kubectl("create", "-f", "-", input=json.dumps(namespace_manifest()))
        self.namespace_created = True

    def delete_test_namespace(self) -> None:
        if self.namespace_created:
            self.shell.kubectl("delete", "namespace", TEST_NS, "--ignore-not-found", "--wait", "--timeout=120s",
                               check=False, timeout=150, detach=True)
            self.namespace_created = False

    def admission_preflight(self, manifest: dict[str, Any]) -> None:
        result = self.shell.kubectl("create", "--dry-run=server", "-f", "-", input=json.dumps(manifest), check=False)
        if result.returncode != 0:
            raise Fail(f"{POLICED_MESSAGE}: {first_line(result.stderr or result.stdout)}")

    def start_pod(self, name: str, sleep_seconds: int = 600) -> dict[str, Any]:
        manifest = pod_manifest(name, self.test_image, sleep_seconds)
        self.admission_preflight(manifest)
        self.shell.kubectl("create", "-f", "-", input=json.dumps(manifest))
        self.shell.kubectl("-n", TEST_NS, "wait", "--for=condition=Ready", f"pod/{name}", "--timeout=120s", timeout=150)
        return self.shell.json("-n", TEST_NS, "get", "pod", name)

    def run_probe(self) -> None:
        """Steps 2 to 10 of design D9, once; every probe check reads the results."""
        if self.probe_done:
            return
        self.probe_done = True
        try:
            self.create_test_namespace()
            self.probe_cid = self.container_id(self.start_pod(self.pod), "probe")
            t0 = self.shell.now() - timedelta(seconds=1)
            self.shell.kubectl("-n", TEST_NS, "exec", self.pod, "--", "id", timeout=60)
            self.shell.kubectl("-n", TEST_NS, "exec", self.pod, "--", "sh", "-c", f"true {marker(self.run, 'a')}", timeout=60)
            self.shell.tty("-n", TEST_NS, "exec", "-it", self.pod, "--", "sh", "-c", f"true {marker(self.run, 'b')}")
            alerts = self.shell.poll(lambda: self._probe_alerts(t0), ALERT_WAIT)
            if alerts is None:
                alerts = self.alerts_since(t0)
            self.probe_results.update(evaluate_probe(alerts, self.pod, self.run, self.probe_cid))
        except (Fail, CommandError) as exc:
            self.probe_error = str(exc)
            return
        # Each Falcosidekick step stands alone: a Falcosidekick that is down fails these two, not the
        # detection verdicts above.
        for check, step in (("sidekick-counted", self._sidekick_counted), ("sidekick-isolated", self._sidekick_isolated)):
            try:
                self.probe_results[check] = step()
            except (Fail, CommandError) as exc:
                self.probe_results[check] = (False, str(exc))

    def _probe_alerts(self, t0: datetime) -> list[Alert] | None:
        alerts = self.alerts_since(t0)
        return alerts if probe_complete(alerts, self.pod, self.run, self.probe_cid) else None

    def _sidekick_counted(self) -> tuple[bool, str]:
        path = f"/api/v1/namespaces/{FALCO_NS}/services/{SIDEKICK}:http/proxy/metrics"

        last = {"value": 0.0, "error": ""}

        def count() -> float | None:
            result = self.shell.api_get(path, check=False)
            if result.returncode != 0:
                last["error"] = first_line(result.stderr or result.stdout) or f"exit status {result.returncode}"
                return None
            last["value"] = metric_sum(result.stdout, EVENTS_METRIC, k8s_pod_name=self.pod)
            return last["value"] if last["value"] >= 2 else None

        value = self.shell.poll(count, COUNT_WAIT)
        if value:
            return True, f"{EVENTS_METRIC}{{k8s_pod_name=\"{self.pod}\"}} sums to {value:g}"
        if last["error"]:
            return False, f"cannot read Falcosidekick /metrics: {last['error']}"
        return False, f"{EVENTS_METRIC} for pod {self.pod} sums to {last['value']:g}, not at least 2, after {COUNT_WAIT}s"

    def _sidekick_isolated(self) -> tuple[bool, str]:
        """From the probe pod, neither Falcosidekick (port 2801) nor Falco's embedded webserver (port 8765,
        whose /versions names every version) answers."""
        ip = self.shell.kubectl("-n", FALCO_NS, "get", "service", SIDEKICK, "-o", "jsonpath={.spec.clusterIP}").stdout.strip()
        falco_ip = (self.falco_pod().get("status") or {}).get("podIP", "")
        if not falco_ip:
            return False, f"the Falco pod in {FALCO_NS} has no pod IP"
        passed = []
        for what, url in (("Falcosidekick", f"http://{ip}:{SIDEKICK_PORT}/ping"),
                          ("Falco's webserver", f"http://{falco_ip}:{FALCO_WEB_PORT}/versions")):
            start = self.shell.clock()
            result = self.shell.kubectl("-n", TEST_NS, "exec", self.pod, "--", "wget", "-T", "3", "-qO-", url,
                                        check=False, timeout=30)
            took = self.shell.clock() - start
            if result.returncode == 0:
                return False, f"a pod in {TEST_NS} reached {what} at {url}: {result.stdout.strip()[:40]}"
            passed.append(f"{url} failed after {took:.1f}s: {first_line(result.stderr) or 'no answer'}")
        return True, f"from {TEST_NS}: " + "; ".join(passed)

    def probe_check(self, check: str) -> Callable[[], str]:
        def run() -> str:
            self.run_probe()
            if self.probe_error is not None:
                raise Fail(self.probe_error)
            ok, detail = self.probe_results.get(check, (False, "the live test did not reach this step"))
            if not ok:
                raise Fail(detail)
            return detail
        return run

    # -- exemptions --

    def exempt_system_namespace(self) -> str:
        pod = self.falco_pod()
        name = pod["metadata"]["name"]
        cid = self.container_id(pod, "falco")
        t0 = self.shell.now() - timedelta(seconds=1)
        tag = marker(self.run, "c")
        self.shell.kubectl("-n", FALCO_NS, "exec", name, "-c", "falco", "--", "id", timeout=60)
        self.shell.tty("-n", FALCO_NS, "exec", "-it", name, "-c", "falco", "--", "sh", "-c", f"true {tag}")

        def in_falco_system(a: Alert) -> bool:
            return a.namespace == FALCO_NS

        return self._exempt(t0, tag, FALCO_NS, cid, in_falco_system)

    def exempt_node_process(self) -> str:
        nodes = self.shell.run(["docker", "ps", "--filter", "label=k3d.cluster=oss-platform", "--filter", "label=k3d.role=server",
                                "--format", "{{.Names}}"]).stdout.split()
        if len(nodes) != 1:
            raise Fail(f"expected one k3d server node container, found {len(nodes)}: {' '.join(nodes)}")
        node_id = self.shell.run(["docker", "inspect", "-f", "{{.Id}}", nodes[0]]).stdout.strip()[:12]
        t0 = self.shell.now() - timedelta(seconds=1)
        tag = marker(self.run, "d")
        self.shell.run(["docker", "exec", nodes[0], "sh", "-c", f"true {tag}"], timeout=60)
        return self._exempt(t0, tag, None, node_id)

    def _exempt(self, t0: datetime, tag: str, namespace: str | None, cid: str,
                extra: Callable[[Alert], bool] = lambda _a: False) -> str:
        def arrived() -> list[Alert] | None:
            alerts = self.alerts_since(t0)
            return alerts if any(a.rule == RULE_MARKER and tag in (a.cmdline or "") for a in alerts) else None

        if self.shell.poll(arrived, ALERT_WAIT) is None:
            raise Fail(f"Falco did not observe the marker {tag} within {ALERT_WAIT}s")
        self.shell.sleep(POLL)  # alerts of the same exec leave Falco together; one more read settles it
        ok, detail = exempt_verdict(self.alerts_since(t0), tag, namespace, cid, extra)
        if not ok:
            raise Fail(detail)
        return detail

    # -- forwarding --

    def forwarding(self) -> str:
        monitor = self.shell.kubectl("-n", FALCO_NS, "get", "servicemonitors.monitoring.coreos.com", SIDEKICK, check=False)
        if monitor.returncode != 0:
            raise Skip(f"forwarding is off (no ServiceMonitor {FALCO_NS}/{SIDEKICK}); "
                       "run just install-falco once the observability stack is installed")
        service = self.shell.kubectl("-n", PROMETHEUS_NS, "get", "service", PROMETHEUS_SERVICE, check=False)
        if service.returncode != 0:
            raise Skip(f"no platform Prometheus (Service {PROMETHEUS_NS}/{PROMETHEUS_SERVICE})")
        if not self.probe_done or self.probe_error is not None:
            raise Fail("the live test did not run, so there is no probe pod to query for")
        expr = f'sum({EVENTS_METRIC}{{k8s_pod_name="{self.pod}"}})'

        def query() -> float | None:
            value = self.query_prometheus(expr)
            return value if value and value > 0 else None

        value = self.shell.poll(query, FORWARD_WAIT, interval=5)
        if not value:
            raise Fail(f"the platform Prometheus returned no value above zero for {expr} within {FORWARD_WAIT}s")
        return f"{expr} = {value:g} in the platform Prometheus"

    def query_prometheus(self, expr: str) -> float | None:
        if self.promql.exists():
            env_cmd = ["env", "VERIFY_ROWS=", str(self.promql), "query", "--via", "apiserver", expr]
            result = self.shell.run(env_cmd, check=False, timeout=60)
            return promql_value(result.stdout) if result.returncode == 0 else None
        path = (f"/api/v1/namespaces/{PROMETHEUS_NS}/services/http:{PROMETHEUS_SERVICE}:{PROMETHEUS_PORT}/proxy/api/v1/query?"
                + urllib.parse.urlencode({"query": expr}))
        result = self.shell.api_get(path, check=False)
        if result.returncode != 0:
            return None
        data = json.loads(result.stdout).get("data", {}).get("result", [])
        return sum(float(r["value"][1]) for r in data) if data else None


# --- subcommands -------------------------------------------------------------------------------


def _install_signal_handlers() -> None:
    def handler(signum: int, _frame: Any) -> None:
        raise Interrupted(f"received {signal.Signals(signum).name}")

    for signum in (signal.SIGTERM, signal.SIGHUP):
        signal.signal(signum, handler)


def _ignore_signals() -> None:
    for signum in (signal.SIGINT, signal.SIGTERM, signal.SIGHUP):
        signal.signal(signum, signal.SIG_IGN)


def run_checks(session: Session, ids: Iterable[str], reporter: Reporter, stop_after_preflight: bool = False) -> int:
    checks: dict[str, Callable[[], str | None]] = {
        "falco-ready": session.falco_ready,
        "falco-driver": session.falco_driver,
        "rules-loaded": session.rules_loaded,
        "sidekick-ping": session.sidekick_ping,
        "no-exposure": session.no_exposure,
        "system-namespaces-covered": session.system_namespaces_covered,
        "guardrails-admit": session.guardrails_admit,
        "guardrails-audit-clean": session.guardrails_audit_clean,
        "noise-budget": session.noise_budget,
        "exempt-system-namespace": session.exempt_system_namespace,
        "exempt-node-process": session.exempt_node_process,
        "forwarding": session.forwarding,
    }
    for check in PROBE_IDS:
        checks[check] = session.probe_check(check)
    try:
        for check in ids:
            ok = reporter.check(check, checks[check])
            if stop_after_preflight and check in PREFLIGHT_IDS and not ok:
                reporter.err.write(f"    {check} failed: the live test needs a healthy Falco; nothing was created\n")
                return reporter.summary()
    except (KeyboardInterrupt, Interrupted) as exc:
        reporter.err.write(f"interrupted ({str(exc) or 'SIGINT'}); cleaning up\n")
        _ignore_signals()
        session.delete_test_namespace()
        reporter.summary()
        return 130
    finally:
        _ignore_signals()
        session.delete_test_namespace()
    return reporter.summary()


def run_demo(session: Session, stdin: TextIO, out: TextIO, err: TextIO,
             interactive: Callable[[list[str]], int] | None = None) -> int:
    if not stdin.isatty():
        err.write(f"error: {NO_TTY_MESSAGE}\n")
        return 2
    session.pod = f"falco-demo-{session.run}"
    attach = interactive or (lambda argv: subprocess.call(argv, env=session.shell.env))
    seen: list[Alert] = []
    try:
        session.falco_ready()
        session.create_test_namespace()
        session.start_pod(session.pod, DEMO_POD_SECONDS)
        t0 = session.shell.now() - timedelta(seconds=1)
        out.write(f"A root shell in {TEST_NS}/{session.pod} (Falco is watching). Try whoami, then exit.\n")
        out.flush()
        attach(session.shell.kubectl_argv("-n", TEST_NS, "exec", "-it", session.pod, "--", "sh"))

        def both() -> list[Alert] | None:
            alerts = falco_alerts.filter_alerts(session.alerts_since(t0), namespace=TEST_NS)
            mine = [a for a in alerts if a.pod == session.pod]
            rules = {a.rule for a in mine}
            return mine if all(r in rules for r in PLATFORM_RULES) else None

        seen = session.shell.poll(both, DEMO_WAIT) or [
            a for a in falco_alerts.filter_alerts(session.alerts_since(t0), namespace=TEST_NS) if a.pod == session.pod]
        out.write(f"\nFalco alerts for {TEST_NS}/{session.pod} (the format of just show-alerts):\n")
        for alert in seen:
            out.write(falco_alerts.format_tsv(alert) + "\n")
    except (Fail, CommandError) as exc:
        err.write(f"error: {exc}\n")
        return 1
    except (KeyboardInterrupt, Interrupted):
        err.write("interrupted; cleaning up\n")
        return 130
    finally:
        _ignore_signals()
        session.delete_test_namespace()
    missing = [r for r in PLATFORM_RULES if r not in {a.rule for a in seen}]
    if missing:
        err.write(f"no '{missing[0]}' alert arrived for {session.pod} within {DEMO_WAIT}s\n")
        return 1
    return 0


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(prog="runtime_check.py", description=__doc__.split("\n\n")[0])
    parser.add_argument("command", choices=("test", "verify", "demo"))
    args = parser.parse_args(argv)
    if args.command == "demo" and not sys.stdin.isatty():
        sys.stderr.write(f"error: {NO_TTY_MESSAGE}\n")
        return 2
    _install_signal_handlers()
    session = Session(Shell())
    if args.command == "demo":
        return run_demo(session, sys.stdin, sys.stdout, sys.stderr)
    reporter = Reporter()
    if args.command == "test":
        return run_checks(session, TEST_IDS, reporter, stop_after_preflight=True)
    return run_checks(session, VERIFY_IDS, reporter)


if __name__ == "__main__":
    sys.exit(main())
