"""The layer runner behind `just verify`, `just verify-layers` and `just prove-capstone`
(add-capstone-demo design D1, D2, D3 and D6).

Layers run one at a time, each in its own process group with its own VERIFY_ROWS file and timeout
(SIGTERM to the group, the layer's grace period for its traps and restores, then SIGKILL). Before and after a layer the
runner deletes what the layer's residue selectors match. On the workstation, the server layers run
in one delegated call, `just verify-layers <ids>`, whose rows come back as JSON between marker
lines; on the server, workstation layers are shown as SKIP.
"""

from __future__ import annotations

import dataclasses
import os
import pathlib
import signal
import subprocess
import sys
import tempfile
import time
from collections.abc import Callable, Sequence
from typing import Any

import caplib
from caplib import ROOT, Row, UsageError, log, redact
from cluster import Kube
from registry import DEFAULT_GRACE, LAYER_CHECK, Layer, Registry, Selector

GRACE_SECONDS = DEFAULT_GRACE
HOP_ALLOWANCE = 180


@dataclasses.dataclass
class LayerRun:
    layer: str
    host: str
    returncode: int | None
    seconds: float
    timed_out: bool = False
    log: str = ""

    def to_json(self) -> dict[str, Any]:
        return dataclasses.asdict(self)


class Interrupted(Exception):
    """Ctrl+C or SIGTERM reached the runner; the current layer was stopped and swept."""


# --- rows -------------------------------------------------------------------------------------------


def full_id(layer: Layer, check: str, registry: Registry) -> str:
    """A reported id prefixed with the layer id, unless it already names a registry layer."""
    for other in registry.ids:
        if check.startswith(other + "."):
            return check
    return layer.full(check)


def assemble(
    layer: Layer,
    registry: Registry,
    raw: Sequence[dict[str, Any]],
    problems: Sequence[str],
    returncode: int | None,
    seconds: float,
    timed_out: bool = False,
    timeout: int | None = None,
) -> list[Row]:
    """Turn what a layer reported into table rows (design D2)."""
    rows: list[Row] = []
    if layer.kind == "exit":
        if timed_out:
            status, detail = "fail", f"timeout after {timeout or layer.timeout}s"
        elif returncode == 0:
            status, detail = "pass", ""
        else:
            status, detail = "fail", f"exit status {returncode}"
        rows.append(Row(layer.id, layer.full(LAYER_CHECK), status, seconds, detail))
        for check in layer.checks:
            rows.append(Row(layer.id, layer.full(check), status, 0.0, detail))
        return rows

    declared = {layer.full(c): c for c in layer.checks}
    reported: dict[str, Row] = {}
    for item in raw:
        check = full_id(layer, str(item["check"]), registry)
        status = str(item["status"])
        detail = redact(str(item.get("detail", "")))
        name = declared.get(check)
        if name is not None and status == "skip" and name not in layer.may_skip:
            status, detail = "fail", f"skipped, but this check may not skip: {detail}".rstrip(": ")
        elif name is not None and status == "manual" and name not in layer.manual:
            status, detail = "fail", f"reported as manual, but the registry does not allow it: {detail}".rstrip(": ")
        elif name is None and status == "manual":
            status, detail = "fail", f"undeclared check reported as manual: {detail}".rstrip(": ")
        reported[check] = Row(layer.id, check, status, float(item.get("seconds", 0) or 0), detail, declared=name is not None)
    reported_failure = any(row.status == "fail" for row in reported.values())
    for check in declared:
        if check not in reported:
            reason = f"timeout after {timeout or layer.timeout}s" if timed_out else "not reported"
            reported[check] = Row(layer.id, check, "fail", 0.0, reason)
    ordered = [reported[c] for c in declared] + [r for c, r in reported.items() if c not in declared]
    rows.extend(ordered)
    if problems:
        rows.append(Row(layer.id, layer.full(LAYER_CHECK), "fail", seconds, "bad row: " + "; ".join(problems)))
    elif timed_out:
        rows.append(Row(layer.id, layer.full(LAYER_CHECK), "fail", seconds, f"timeout after {timeout or layer.timeout}s"))
    elif returncode not in (0, None) and not reported_failure:
        rows.append(Row(layer.id, layer.full(LAYER_CHECK), "fail", seconds, f"exited {returncode} without a failing row"))
    return rows


def skipped_rows(layer: Layer, reason: str) -> list[Row]:
    names = layer.declared if layer.declared else (layer.full(LAYER_CHECK),)
    return [Row(layer.id, check, "skip", 0.0, reason) for check in names]


# --- residue ---------------------------------------------------------------------------------------


class Sweeper:
    """Deletes leftovers that match residue selectors (design D6)."""

    def __init__(self, here: bool, kube: Kube | None = None, runner: Callable[..., caplib.Result] = caplib.run) -> None:
        self.here = here
        self.kube = kube or Kube(here, runner)
        self.runner = runner
        self.problems: list[str] = []

    def matches(self, selector: Selector) -> list[str]:
        if selector.kind == "recipe":
            return []
        if selector.kind == "namespace-label":
            result = self.kube.run("get", "namespaces", "-l", selector.value, "-o", "name")
            names = [line.split("/", 1)[-1] for line in result.stdout.split() if line]
        else:
            result = self.kube.run("get", "namespaces", "-o", "name")
            names = [line.split("/", 1)[-1] for line in result.stdout.split() if line]
            if selector.kind == "namespace":
                names = [n for n in names if n == selector.value]
            else:
                names = [n for n in names if n.startswith(selector.value)]
        if not result.ok:
            raise caplib.CheckFailed(result.why())
        return names

    def sweep(self, layer: Layer, when: str) -> list[str]:
        """Delete what the layer's selectors match; return what was swept (for the log)."""
        swept: list[str] = []
        for selector in layer.residue:
            try:
                if selector.kind == "recipe":
                    result = self.runner(["just", selector.value], timeout=600)
                    if not result.ok:
                        self.problems.append(f"{layer.id}: just {selector.value} failed {when}: {result.why()}")
                    continue
                names = self.matches(selector)
                if not names:
                    continue
                result = self.kube.run("delete", "namespace", *names, "--wait=true", "--timeout=180s", timeout=240)
                swept.extend(names)
                log(f"    swept {when} {layer.id}: namespace {' '.join(names)} ({selector})")
                if not result.ok:
                    self.problems.append(f"{layer.id}: deleting {' '.join(names)} failed: {result.why()}")
            except caplib.CheckFailed as exc:
                self.problems.append(f"{layer.id}: cannot list {selector}: {exc}")
        return swept

    def remaining(self, layers: Sequence[Layer]) -> list[str]:
        left: list[str] = []
        for layer in layers:
            for selector in layer.residue:
                if selector.kind == "recipe":
                    continue
                try:
                    left.extend(f"{n} ({layer.id} {selector})" for n in self.matches(selector))
                except caplib.CheckFailed as exc:
                    left.append(f"{selector} unreadable: {exc}")
        return left


def residue_row(sweeper: Sweeper, layers: Sequence[Layer]) -> Row:
    problems = list(sweeper.problems)
    if any(layer.residue for layer in layers):
        problems += [f"left behind: {item}" for item in sweeper.remaining(layers)]
    status = "fail" if problems else "pass"
    return Row("runner", "runner.no-residue", status, 0.0, "; ".join(problems))


# --- running a layer -------------------------------------------------------------------------------


def stop_group(proc: subprocess.Popen[Any], grace: float = GRACE_SECONDS) -> None:
    """SIGTERM to the layer's process group, a grace period for its traps and restores, then SIGKILL."""
    try:
        os.killpg(proc.pid, signal.SIGTERM)
    except ProcessLookupError:
        return
    try:
        proc.wait(timeout=grace)
    except subprocess.TimeoutExpired:
        pass
    try:
        os.killpg(proc.pid, signal.SIGKILL)
    except ProcessLookupError:
        pass
    try:
        proc.wait(timeout=10)
    except subprocess.TimeoutExpired:
        pass


class LayerRunner:
    def __init__(
        self,
        registry: Registry,
        sweeper: Sweeper,
        log_dir: pathlib.Path,
        host: str,
        grace: float | None = None,
        env: dict[str, str] | None = None,
    ) -> None:
        self.registry = registry
        self.sweeper = sweeper
        self.log_dir = log_dir
        self.host = host
        self.grace = grace  # None: each layer's own grace (the registry's `grace`, default 20 s)
        self.env = env if env is not None else dict(os.environ)
        self.runs: list[LayerRun] = []

    def run(self, layer: Layer) -> list[Row]:
        grace = self.grace if self.grace is not None else layer.grace
        self.log_dir.mkdir(parents=True, exist_ok=True)
        self.sweeper.sweep(layer, "before")
        log(f"==> {layer.id} ({layer.host}): {' '.join(layer.command)}")
        log_path = self.log_dir / f"{layer.id}.log"
        with tempfile.TemporaryDirectory(prefix="capstone-rows-") as tmp:
            rows_file = pathlib.Path(tmp) / "rows.jsonl"
            env = dict(self.env, VERIFY_ROWS=str(rows_file) if layer.kind == "rows" else "")
            start = time.monotonic()
            timed_out = False
            with log_path.open("w", encoding="utf-8") as out:
                try:
                    proc = subprocess.Popen(
                        list(layer.command),
                        cwd=str(ROOT),
                        env=env,
                        stdin=subprocess.DEVNULL,
                        stdout=out,
                        stderr=subprocess.STDOUT,
                        start_new_session=True,
                    )
                except FileNotFoundError:
                    seconds = time.monotonic() - start
                    self.runs.append(LayerRun(layer.id, self.host, 127, seconds, log=caplib.rel(log_path)))
                    return assemble(layer, self.registry, [], [f"{layer.command[0]}: command not found"], 127, seconds)
                try:
                    try:
                        returncode: int | None = proc.wait(timeout=layer.timeout)
                    except subprocess.TimeoutExpired:
                        timed_out = True
                        log(f"    {layer.id}: timeout after {layer.timeout}s; SIGTERM, then SIGKILL after {grace:.0f}s")
                        stop_group(proc, grace)
                        returncode = proc.returncode
                except KeyboardInterrupt:
                    stop_group(proc, grace)
                    self.sweeper.sweep(layer, "after an interrupt")
                    raise Interrupted(layer.id) from None
            seconds = time.monotonic() - start
            raw, problems = caplib.parse_rows_file(rows_file)
        self.runs.append(LayerRun(layer.id, self.host, returncode, seconds, timed_out, caplib.rel(log_path)))
        rows = assemble(layer, self.registry, raw, problems, returncode, seconds, timed_out)
        self.sweeper.sweep(layer, "after")
        counts = {s: sum(1 for r in rows if r.status == s) for s in ("pass", "fail", "skip")}
        log(f"    {counts['pass']} pass, {counts['fail']} fail, {counts['skip']} skip ({caplib.duration(seconds)})")
        return rows


# --- the delegation hop -------------------------------------------------------------------------------


def hop_bound(layers: Sequence[Layer]) -> int:
    """The delegated call's bound: every layer's timeout and grace, plus the sync allowance."""
    return sum(layer.timeout + layer.grace for layer in layers) + HOP_ALLOWANCE


def run_hop(
    layers: Sequence[Layer],
    registry: Registry,
    argv_prefix: Sequence[str] = ("just", "verify-layers"),
    bound: int | None = None,
    popen: Callable[..., subprocess.Popen[str]] = subprocess.Popen,
) -> tuple[list[Row], list[LayerRun]]:
    """Run the server layers in one delegated call and merge its rows; a hop that hangs or breaks
    fails every check it did not report."""
    bound = bound or hop_bound(layers)
    argv = [*argv_prefix, *[layer.id for layer in layers]]
    log(f"==> server layers in one call (bound {bound}s): {' '.join(argv)}")
    start = time.monotonic()
    proc = popen(argv, cwd=str(ROOT), stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, text=True, start_new_session=True)
    timed_out = False
    try:
        stdout, _ = proc.communicate(timeout=bound)
    except subprocess.TimeoutExpired:
        timed_out = True
        stop_group(proc, 5)
        stdout = ""
    except KeyboardInterrupt:
        stop_group(proc, 5)
        raise Interrupted("verify-layers") from None
    seconds = time.monotonic() - start
    document = caplib.extract_marked(stdout or "")
    rows: list[Row] = []
    runs: list[LayerRun] = []
    if isinstance(document, dict):
        for item in document.get("rows", []):
            try:
                rows.append(Row.from_json(item))
            except (KeyError, ValueError) as exc:
                rows.append(Row("runner", "runner.(hop)", "fail", 0.0, f"bad row from the server: {exc}"))
        for item in document.get("layers", []):
            runs.append(LayerRun(**{k: item.get(k) for k in ("layer", "host", "returncode", "seconds", "timed_out", "log")}))
    reported = {row.check for row in rows}
    if timed_out:
        reason = f"timeout after {bound}s"
    elif document is None:
        reason = f"no rows from the server (verify-layers exited {proc.returncode})"
    else:
        reason = "not reported"
    for layer in layers:
        missing = [c for c in layer.declared if c not in reported]
        for check in missing:
            rows.append(Row(layer.id, check, "fail", 0.0, reason))
        if not layer.declared and not any(r.layer == layer.id for r in rows):
            rows.append(Row(layer.id, layer.full(LAYER_CHECK), "fail", 0.0, reason))
    log(f"    server layers done ({caplib.duration(seconds)})")
    return rows, runs


def merge_residue(rows: list[Row]) -> list[Row]:
    """One runner.no-residue row from the workstation's and the server's."""
    residue = [r for r in rows if r.check == "runner.no-residue"]
    if len(residue) <= 1:
        return rows
    others = [r for r in rows if r.check != "runner.no-residue"]
    failed = [r.detail for r in residue if r.status == "fail"]
    merged = Row("runner", "runner.no-residue", "fail" if failed else "pass", 0.0, "; ".join(d for d in failed if d))
    return others + [merged]


# --- signal handling ----------------------------------------------------------------------------------


def sigterm_as_interrupt() -> None:
    def handler(signum: int, frame: Any) -> None:
        raise KeyboardInterrupt

    signal.signal(signal.SIGTERM, handler)


def run_layers(
    layers: Sequence[Layer],
    registry: Registry,
    here: bool,
    log_dir: pathlib.Path,
    host: str,
) -> tuple[list[Row], list[LayerRun]]:
    """Run layers here, one at a time, then the no-residue row."""
    sweeper = Sweeper(here)
    runner = LayerRunner(registry, sweeper, log_dir, host)
    rows: list[Row] = []
    for layer in layers:
        rows.extend(runner.run(layer))
    if layers:
        rows.append(residue_row(sweeper, layers))
    return rows, runner.runs


def server_layers(ids: Sequence[str], registry: Registry) -> list[Layer]:
    """The layers `just verify-layers` runs: those named (prove-capstone names its proof phases), or,
    without ids, every verify layer that is not workstation-only. A proof phase changes production
    or creates throwaway teams, so it never runs unless named."""
    if ids:
        return [registry.get(i) for i in ids]
    return [layer for layer in registry.select([], "verify") if layer.host != "workstation"]


def server_side(ids: Sequence[str], registry: Registry, out: Any = None) -> int:
    """`just verify-layers <ids>` on the server: run them and print the rows between the markers."""
    layers = server_layers(ids, registry)
    for layer in layers:
        if layer.host == "workstation":
            raise UsageError(f"layer {layer.id} runs on the workstation only")
    sigterm_as_interrupt()
    log_dir = caplib.EVIDENCE_DIR / f"{caplib.stamp()}-verify-layers" / "logs"
    try:
        rows, runs = run_layers(layers, registry, True, log_dir, "server")
    except Interrupted as exc:
        log(f"interrupted during {exc}; residue swept")
        return 130
    caplib.print_marked({"rows": [r.to_json() for r in rows], "layers": [r.to_json() for r in runs]}, out or sys.stdout)
    return 1 if any(r.status == "fail" for r in rows) else 0
