"""The capstone drill, `just drill-capstone` (add-capstone-demo design D10 and "Capstone drill"):
the canary drill on the template-generated demo app with authenticated traffic.

It composes the progressive-delivery primitives (`apply-release`, `promote-rollout`,
`abort-rollout`, and the Rollouts plugin's `retry` and `promote --full` for the restore) and
mirrors the probe drill's order. A canary starts only by changing the live production
ReleaseBinding, built from the committed record with the drill's entries appended to its own
override list (never a patch that would drop the record's entries, such as D15's OIDC_AUDIENCE).
A `finally` restore, also run on SIGINT and SIGTERM, leaves production Healthy on the release
recorded in releases/ before the drill exits. Server only; rows between the marker lines.
"""

from __future__ import annotations

import collections
import dataclasses
import hashlib
import json
import os
import pathlib
import signal
import sys
import threading
import time
from collections.abc import Callable, Iterator, Mapping, Sequence
from typing import Any

import caplib
import cluster
from caplib import ROOT, CheckFailed, RowWriter, Settings, UsageError, log

STEPS = (
    "pause-at-first-step", "split-measured", "promote-completes", "abort-returns-to-stable",
    "auto-abort-on-errors", "reset-healthy",
)
SHARE_BOUNDS = (0.10, 0.40)
SPLIT_REQUESTS = 200
ABORT_SAMPLES = 40
LOAD_RATE = 10
WAIT_TIMEOUT = 300
FIELD_MANAGER = "oss-platform"
# A canary of the same release, told apart by /health (fault-injection WARN), that faults nothing in practice.
MARKER_ENV = {"FAULT_EVERY": "1000000"}


class Interrupted(Exception):
    """SIGINT or SIGTERM during the drill: the restore runs, then the drill exits 130."""


# --- pure helpers (unit-tested) --------------------------------------------------------------------


def build_binding(record: Mapping[str, Any], release: str | None = None, env: Mapping[str, str] | None = None) -> dict[str, Any]:
    """The committed record with another release and/or env entries merged into its own override
    list: an entry with the same key takes the drill's value in place, others are appended."""
    out: dict[str, Any] = json.loads(json.dumps(record))
    spec = out.setdefault("spec", {})
    if release:
        spec["releaseName"] = release
    if env:
        container = spec.setdefault("workloadOverrides", {}).setdefault("container", {})
        entries: list[dict[str, Any]] = []
        seen = set()
        for entry in container.get("env") or []:
            key = entry.get("key")
            if key in env:
                entries.append({"key": key, "value": str(env[key])})
                seen.add(key)
            else:
                entries.append(dict(entry))
        entries += [{"key": k, "value": str(v)} for k, v in env.items() if k not in seen]
        container["env"] = entries
    return out


def overrides(binding: Mapping[str, Any]) -> list[dict[str, Any]]:
    return list(((binding.get("spec", {}).get("workloadOverrides") or {}).get("container") or {}).get("env") or [])


@dataclasses.dataclass
class State:
    phase: str
    step: int | None
    aborted: bool
    canary: str
    stable: str
    canary_ready: int
    stable_ready: int

    @property
    def healthy(self) -> bool:
        return self.phase == "Healthy" and self.canary == self.stable and self.stable_ready == 4

    @property
    def paused_first(self) -> bool:
        return (self.phase == "Paused" and self.step == 1 and self.canary != self.stable
                and self.canary_ready == 1 and self.stable_ready == 3)

    @property
    def aborted_to_stable(self) -> bool:
        return self.aborted and self.stable_ready == 4 and self.canary_ready == 0


def state(rollout: Mapping[str, Any], pods: Sequence[Mapping[str, Any]]) -> State:
    status = rollout.get("status", {})
    ready: collections.Counter[str] = collections.Counter()
    for pod in pods:
        if pod.get("metadata", {}).get("deletionTimestamp") or not cluster.ready(pod):
            continue
        ready[str((pod.get("metadata", {}).get("labels") or {}).get("rollouts-pod-template-hash", ""))] += 1
    canary, stable = str(status.get("currentPodHash", "")), str(status.get("stableRS", ""))
    return State(
        phase=str(status.get("phase", "")),
        step=status.get("currentStepIndex"),
        aborted=bool(status.get("abort")),
        canary=canary,
        stable=stable,
        canary_ready=ready[canary] if canary != stable else 0,
        stable_ready=ready[stable],
    )


def restore_actions(s: State) -> list[str]:
    """What the restore does once the recorded release is bound again (design D10's table):
    Healthy → nothing; aborted with the canary still differing from stable → retry; paused → promote
    --full (after the record is re-applied, a paused canary is the record's own template)."""
    if s.healthy and not s.aborted:
        return []
    if s.aborted and s.phase != "Paused":
        return ["retry"] if s.canary != s.stable else []
    if s.phase == "Paused":
        return ["promote-full"]
    return []


def share(builds: Mapping[str, int], canary_sha: str) -> float:
    total = sum(builds.values())
    return builds.get(canary_sha, 0) / total if total else 0.0


# --- traffic ---------------------------------------------------------------------------------------


class Traffic:
    """Requests to the production gateway, each on a new connection."""

    def __init__(self, host: str, prefix: str, get: Callable[..., cluster.Response] = cluster.app_get) -> None:
        self.host = host
        self.prefix = prefix
        self.get = get

    def identities(self, requests: int, key: Callable[[Mapping[str, Any]], str] | None = None) -> collections.Counter[str]:
        """/health is anonymous, never counted and never faulted: count its answers by the release
        identity (buildSha by default)."""
        key = key or build_sha
        counts: collections.Counter[str] = collections.Counter()
        for _ in range(requests):
            try:
                resp = self.get(self.host, self.prefix, "/health")
                data = resp.json() if resp.status == 200 else None
                counts[key(data) if isinstance(data, dict) else f"http-{resp.status}"] += 1
            except CheckFailed:
                counts["error"] += 1
        return counts


def build_sha(health: Mapping[str, Any]) -> str:
    return str((health.get("metadata") or {}).get("buildSha", ""))


def health_status(health: Mapping[str, Any]) -> str:
    """UP on the stable pods; WARN on a marked canary, whose FAULT_EVERY turns its fault-injection check to WARN."""
    return str(health.get("status", ""))


class LoadLoop:
    """About `rate` authenticated requests per second to a protected route, from worker threads,
    each on a new connection; the token stays in memory."""

    def __init__(self, traffic: Traffic, path: str, token: str, rate: int = LOAD_RATE) -> None:
        self.traffic = traffic
        self.path = path
        self.token = token
        self.rate = rate
        self.counts: collections.Counter[int] = collections.Counter()
        self.lock = threading.Lock()
        self.stop_event = threading.Event()
        self.threads: list[threading.Thread] = []

    def _worker(self, offset: float) -> None:
        interval = 1.0 / self.rate * len(self.threads or [None])
        time.sleep(offset)
        while not self.stop_event.is_set():
            started = time.monotonic()
            try:
                status = self.traffic.get(self.traffic.host, self.traffic.prefix, self.path, token=self.token).status
            except CheckFailed:
                status = 0
            with self.lock:
                self.counts[status] += 1
            self.stop_event.wait(max(0.0, interval - (time.monotonic() - started)))

    def start(self, workers: int = 4) -> None:
        self.threads = [threading.Thread(target=self._worker, args=(i / self.rate,), daemon=True) for i in range(workers)]
        for thread in self.threads:
            thread.start()

    def stop(self) -> dict[int, int]:
        self.stop_event.set()
        for thread in self.threads:
            thread.join(timeout=20)
        with self.lock:
            return dict(self.counts)


# --- the drill ----------------------------------------------------------------------------------


class Drill:
    def __init__(
        self,
        settings: Settings,
        kube: Any,
        writer: RowWriter,
        runner: Callable[..., caplib.Result] = caplib.run,
        sleep: Callable[[float], None] = time.sleep,
        clock: Callable[[], float] = time.monotonic,
        token: Callable[[], str] | None = None,
        traffic: Traffic | None = None,
        root: pathlib.Path = ROOT,
    ) -> None:
        self.s = settings
        self.kube = kube
        self.writer = writer
        self.runner = runner
        self.sleep = sleep
        self.clock = clock
        self._token = token
        self._traffic = traffic
        self.root = root
        self.record_path = root / "releases" / settings.namespace / settings.app / "production.yaml"
        self.record: dict[str, Any] = {}
        self.recorded = ""
        self.snapshot: dict[str, Any] = {}
        self.record_digest = ""
        self.failed: list[str] = []
        self.auto_abort_seconds: float | None = None
        self._mode: str | None = None
        self.previous = ""

    # --- reads ------------------------------------------------------------------------------

    def load_record(self) -> None:
        if not self.record_path.exists():
            raise UsageError(f"no production record {caplib.rel(self.record_path)}; run just run-golden-path first")
        converted = self.runner(["yq", "-o=json", ".", str(self.record_path)], timeout=30)
        if not converted.ok:
            raise UsageError(f"cannot read {caplib.rel(self.record_path)}: {converted.why()}")
        self.record = json.loads(converted.stdout)
        self.recorded = str(self.record.get("spec", {}).get("releaseName", ""))
        if not self.recorded:
            raise UsageError(f"{caplib.rel(self.record_path)} records no release")
        self.record_digest = self.digest()

    def digest(self) -> str:
        folder = self.record_path.parent
        data = b"".join(p.read_bytes() for p in sorted(folder.glob("*.yaml")))
        return hashlib.sha256(data).hexdigest()

    def binding(self) -> dict[str, Any]:
        found = self.kube.get("releasebindings.openchoreo.dev", "-n", self.s.namespace, f"{self.s.app}-production")
        if found is None:
            raise CheckFailed(f"ReleaseBinding {self.s.namespace}/{self.s.app}-production does not exist")
        return dict(found)

    def rollout(self) -> dict[str, Any]:
        found = cluster.production_rollouts(self.kube, self.s.app)
        if len(found) != 1:
            raise CheckFailed(f"{len(found)} production Rollouts for {self.s.app}, want 1")
        return dict(found[0])

    def current(self) -> State:
        rollout = self.rollout()
        pods = self.kube.items("pods", "-n", rollout["metadata"]["namespace"], "-l", f"openchoreo.dev/component={self.s.app}")
        return state(rollout, pods)

    def releases(self) -> list[dict[str, Any]]:
        items = self.kube.items("componentreleases.openchoreo.dev", "-n", self.s.namespace)
        mine = [r for r in items if (r.get("spec", {}).get("owner") or {}).get("componentName") == self.s.app]
        return sorted(mine, key=lambda r: str(r["metadata"].get("creationTimestamp", "")))

    def image_of(self, release: str) -> str:
        for item in self.releases():
            if item["metadata"]["name"] == release:
                return str(((item.get("spec", {}).get("workload") or {}).get("container") or {}).get("image", ""))
        return ""

    def previous_release(self) -> str:
        """The newest release of the component older than the recorded one with another image."""
        items = self.releases()
        names = [r["metadata"]["name"] for r in items]
        if self.recorded not in names:
            raise CheckFailed(f"the recorded release {self.recorded} does not exist")
        recorded_image = self.image_of(self.recorded)
        older = items[: names.index(self.recorded)]
        for item in reversed(older):
            image = ((item.get("spec", {}).get("workload") or {}).get("container") or {}).get("image", "")
            if image and image != recorded_image:
                return str(item["metadata"]["name"])
        raise CheckFailed(f"{self.s.app} has no release older than {self.recorded} with another image")

    def traffic(self) -> Traffic:
        if self._traffic is None:
            _, host, prefix = cluster.route(self.kube, self.s.app, "production")
            self._traffic = Traffic(host, prefix)
        return self._traffic

    def token(self) -> str:
        if self._token is not None:
            return self._token()
        return cluster.client_token(cluster.automation_secret(self.kube))

    # --- actions ------------------------------------------------------------------------------

    def apply(self, binding: Mapping[str, Any]) -> None:
        clean = json.loads(json.dumps(binding))
        meta = clean.setdefault("metadata", {})
        for field in ("uid", "resourceVersion", "generation", "creationTimestamp", "managedFields"):
            meta.pop(field, None)
        clean.pop("status", None)
        done = self.kube.run("apply", "--server-side", f"--field-manager={FIELD_MANAGER}", "--force-conflicts", "-f", "-",
                             input=json.dumps(clean))
        if not done.ok:
            raise CheckFailed(f"cannot apply the production binding: {done.why()}")

    def recipe(self, *args: str, timeout: float = 600) -> caplib.Result:
        return self.runner(["just", *args], timeout=timeout)

    def apply_record(self) -> None:
        done = self.recipe("apply-release", self.s.app, self.s.namespace)
        if not done.ok:
            raise CheckFailed(f"just apply-release failed: {done.why()}")

    def plugin(self, *args: str) -> caplib.Result:
        rollout = self.rollout()
        state_dir = os.environ.get("XDG_STATE_HOME") or os.path.expanduser("~/.local/state")
        env = dict(os.environ, KUBECONFIG=os.path.join(state_dir, "oss-platform", "kubeconfig"))
        return self.runner(["kubectl-argo-rollouts", "--context", cluster.KUBE_CONTEXT, "-n", rollout["metadata"]["namespace"],
                            *args, rollout["metadata"]["name"]], env=env, timeout=120)

    def until(self, what: str, predicate: Callable[[State], bool], timeout: float = WAIT_TIMEOUT, interval: float = 5) -> State:
        deadline = self.clock() + timeout
        last: State | None = None
        while True:
            try:
                last = self.current()
                if predicate(last):
                    return last
            except CheckFailed:
                pass
            if self.clock() >= deadline:
                raise CheckFailed(f"{what} not reached within {timeout:.0f}s (last: {last})")
            self.sleep(interval)

    def build_of(self, release: str) -> str:
        image = self.image_of(release)
        return image.split("@", 1)[0].rsplit(":", 1)[-1] if ":" in image else ""

    def bind(self, release: str, env: Mapping[str, str] | None = None) -> None:
        self.apply(build_binding(self.record, release=release, env=env))

    # --- steps --------------------------------------------------------------------------------

    # --- canaries: another release when one exists, else a marked canary of the recorded one ------

    def mode(self) -> str:
        if self._mode is None:
            try:
                self.previous = self.previous_release()
                self._mode = "release"
            except CheckFailed as exc:
                log(f"    {exc}: canaries are the recorded release with {MARKER_ENV}, told apart by /health status")
                self._mode = "marker"
        return self._mode

    def start_canary(self) -> str:
        if self.mode() == "release":
            self.bind(self.previous)
            return f"bound {self.previous}"
        self.bind(self.recorded, env=MARKER_ENV)
        return f"set {MARKER_ENV} on {self.recorded}"

    def identity(self) -> Callable[[Mapping[str, Any]], str]:
        return build_sha if self.mode() == "release" else health_status

    def canary_id(self) -> str:
        if self.mode() == "release":
            return self.build_of(str(self.binding().get("spec", {}).get("releaseName", "")))
        return "WARN"

    def stable_id(self) -> str:
        return self.build_of(self.recorded) if self.mode() == "release" else "UP"

    # --- steps --------------------------------------------------------------------------------

    def pause_at_first_step(self) -> str:
        now = self.current()
        self.mode()
        if now.paused_first:
            return f"already paused at step 1 (canary {now.canary}, stable {now.stable})"
        self.restore()
        how = self.start_canary()
        got = self.until("paused at step 1 with 1 canary and 3 stable pods", lambda s: s.paused_first)
        return f"{how}: paused at step 1 (canary {got.canary}, stable {got.stable})"

    def split_measured(self) -> str:
        canary = self.canary_id()
        counts = self.traffic().identities(SPLIT_REQUESTS, self.identity())
        got = share(counts, canary)
        label = canary[:12]
        detail = f"{counts.get(canary, 0)} of {sum(counts.values())} /health answers from the canary {label} ({got:.0%})"
        if not SHARE_BOUNDS[0] <= got <= SHARE_BOUNDS[1]:
            raise CheckFailed(f"{detail}; want 10–40%: {dict(counts)}")
        return detail

    def promote_completes(self) -> str:
        before = self.current()
        done = self.recipe("promote-rollout", self.s.app, self.s.namespace)
        if not done.ok:
            raise CheckFailed(f"just promote-rollout failed: {done.why()}")
        start = self.clock()
        got = self.until("Healthy on the canary's hash", lambda s: s.healthy and s.stable == before.canary)
        return f"Healthy with 4 pods on {got.stable} {self.clock() - start:.0f}s after promote"

    def abort_returns_to_stable(self) -> str:
        self.restore()
        before = self.until("Healthy before the abort drill", lambda s: s.healthy)
        how = self.start_canary()
        self.until("the abort canary paused at step 1", lambda s: s.paused_first)
        done = self.recipe("abort-rollout", self.s.app, self.s.namespace)
        if not done.ok:
            raise CheckFailed(f"just abort-rollout failed: {done.why()}")
        self.until("aborted with every pod on the stable release", lambda s: s.aborted_to_stable)
        stable = self.stable_id()
        counts = self.traffic().identities(ABORT_SAMPLES, self.identity())
        if set(counts) != {stable}:
            raise CheckFailed(f"after the abort, {ABORT_SAMPLES} /health answers came from {dict(counts)}, want only {stable[:12]}")
        self.apply_record()
        got = self.until("Healthy again on the stable release", lambda s: s.healthy and not s.aborted)
        if got.stable != before.stable:
            raise CheckFailed(f"re-binding {self.recorded} started a new canary ({got.stable}, was {before.stable})")
        return (f"{how}, aborted while paused: {ABORT_SAMPLES}/{ABORT_SAMPLES} answers from the stable release; "
                f"re-bound {self.recorded}, Healthy with no new canary")

    def auto_abort_on_errors(self) -> str:
        try:
            token = self.token()
        except CheckFailed as exc:
            raise CheckFailed(f"no token from the identity provider ({exc}); anonymous load would prove nothing, "
                              "so the faulty canary was not started") from exc
        before = self.until("Healthy before the automatic abort drill", lambda s: s.healthy)
        self.bind(self.recorded, env={"FAULT_EVERY": "2"})
        self.until("the faulty canary paused at step 1", lambda s: s.paused_first)
        started = self.clock()
        loop = LoadLoop(self.traffic(), self.s.sample_route, token)
        loop.start()
        try:
            got = self.until("the analysis aborting the canary on its own", lambda s: s.aborted, timeout=WAIT_TIMEOUT, interval=5)
        finally:
            counts = loop.stop()
        self.auto_abort_seconds = self.clock() - started
        runs = self.kube.items("analysisruns.argoproj.io", "-n", self.rollout()["metadata"]["namespace"])
        failed = [r["metadata"]["name"] for r in runs if r.get("status", {}).get("phase") == "Failed"
                  and (r["metadata"].get("labels") or {}).get("rollouts-pod-template-hash") == got.canary]
        if not failed:
            raise CheckFailed("the Rollout aborted, but no AnalysisRun of the canary ended Failed")
        self.apply_record()
        after = self.until("Healthy on the stable hash after removing the fault", lambda s: s.healthy and not s.aborted)
        if after.stable != before.stable:
            raise CheckFailed(f"removing the fault started a new canary ({after.stable}, was {before.stable})")
        return (f"AnalysisRun {failed[-1]} Failed and the Rollout aborted {self.auto_abort_seconds:.0f}s after the canary "
                f"started, with no abort command; load {dict(counts)}; Healthy on {after.stable}")

    def reset_healthy(self) -> str:
        self.restore()
        live = self.binding()
        problems = []
        if live.get("spec", {}).get("releaseName") != self.recorded:
            problems.append(f"production binds {live.get('spec', {}).get('releaseName')}, releases/ records {self.recorded}")
        if overrides(live) != overrides(self.snapshot):
            problems.append(f"overrides {overrides(live)} differ from the start-of-run {overrides(self.snapshot)}")
        if self.digest() != self.record_digest:
            problems.append(f"{caplib.rel(self.record_path.parent)} changed during the drill")
        if problems:
            raise CheckFailed("; ".join(problems))
        return f"Healthy on {self.recorded} (releases/), overrides as at the start, releases/ unchanged"

    def restore(self, timeout: float = 600) -> None:
        """Remove every override the drill added and bind the recorded release (apply-release), then
        act on the Rollout until it is Healthy on that spec (design D10): a paused canary is the
        record's own template, so it is promoted fully; an aborted canary is retried first."""
        self.apply_record()
        deadline = self.clock() + timeout
        acted: set[str] = set()
        while True:
            self.sleep(5)
            try:
                now = self.current()
            except CheckFailed:
                now = None
            if now is not None:
                if now.healthy and not now.aborted:
                    return
                for action in restore_actions(now):
                    if action not in acted or action == "promote-full":
                        self.plugin(*(("retry", "rollout") if action == "retry" else ("promote", "--full")))
                        acted.add(action)
            if self.clock() >= deadline:
                raise CheckFailed(f"production did not return to Healthy on {self.recorded} within {timeout:.0f}s ({now})")

    # --- run ------------------------------------------------------------------------------------

    def run(self) -> int:
        self.load_record()
        self.snapshot = self.binding()
        steps: list[tuple[str, Callable[[], str]]] = [
            ("pause-at-first-step", self.pause_at_first_step),
            ("split-measured", self.split_measured),
            ("promote-completes", self.promote_completes),
            ("abort-returns-to-stable", self.abort_returns_to_stable),
            ("auto-abort-on-errors", self.auto_abort_on_errors),
        ]
        interrupted = False
        try:
            with interrupts_raise():
                for name, fn in steps:
                    if self.failed:
                        self.writer.record(name, "fail", 0, f"not run: {self.failed[0]} failed")
                        continue
                    self.step(name, fn)
        except Interrupted:
            interrupted = True
            log("interrupted: restoring production before exiting")
        finally:
            with interrupts_ignored():
                if interrupted:
                    self.writer.record("reset-healthy", "fail", 0, "interrupted; production restored")
                    try:
                        self.restore()
                    except CheckFailed as exc:
                        log(f"error: the restore failed: {exc}")
                else:
                    self.step("reset-healthy", self.reset_healthy)
        if interrupted:
            return 130
        return 1 if self.failed else 0

    def step(self, name: str, fn: Callable[[], str]) -> None:
        start = self.clock()
        log(f"--> drill {name}")
        try:
            detail = fn()
            status = "pass"
        except CheckFailed as exc:
            status, detail = "fail", str(exc)
            self.failed.append(name)
        self.writer.record(name, status, self.clock() - start, detail)


# --- signals ------------------------------------------------------------------------------------


class interrupts_raise:
    """SIGINT and SIGTERM raise Interrupted inside the block."""

    def __enter__(self) -> None:
        def handler(signum: int, frame: Any) -> None:
            raise Interrupted(signal.Signals(signum).name)

        self.saved = {s: signal.signal(s, handler) for s in (signal.SIGINT, signal.SIGTERM)}

    def __exit__(self, *exc: object) -> None:
        for signum, old in self.saved.items():
            signal.signal(signum, old)


class interrupts_ignored:
    """SIGINT and SIGTERM are ignored while the restore runs, so it always finishes."""

    def __enter__(self) -> None:
        self.saved = {s: signal.signal(s, signal.SIG_IGN) for s in (signal.SIGINT, signal.SIGTERM)}

    def __exit__(self, *exc: object) -> None:
        for signum, old in self.saved.items():
            signal.signal(signum, old)


def rows_document(path: pathlib.Path) -> Iterator[dict[str, Any]]:
    rows, _ = caplib.parse_rows_file(path)
    for row in rows:
        yield {"layer": "drill", "check": f"drill.{row['check']}", "status": row["status"], "seconds": row["seconds"],
               "detail": row["detail"], "declared": True}


def main(args: Sequence[str]) -> int:
    if args:
        raise UsageError("usage: drill-capstone (no arguments)")
    if not caplib.run_here():
        raise UsageError("the drill runs on the server: use just drill-capstone")
    import tempfile

    settings = caplib.load_settings()
    own_rows = not os.environ.get("VERIFY_ROWS")
    path = os.environ.get("VERIFY_ROWS") or tempfile.mkstemp(prefix="capstone-drill-")[1]
    writer = RowWriter(path=path, out=sys.stderr if own_rows else sys.stdout)
    drill = Drill(settings, cluster.Kube(True), writer)
    status = drill.run()
    writer.summary()
    if own_rows:
        caplib.print_marked({"rows": list(rows_document(pathlib.Path(path))),
                             "auto_abort_seconds": drill.auto_abort_seconds})
        os.unlink(path)
    return status
