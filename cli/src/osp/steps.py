"""Check-then-act steps without a state machine (design D8).

Each step observes the real state, says whether it is converged and, if not, what it would do. A dry run
only observes. A real run observes, then acts or waits; re-running observes again, which is what resumes.
"""

import logging
from collections.abc import Sequence
from dataclasses import dataclass
from typing import Protocol

from osp.errors import OspError
from osp.logs import event
from osp.output import Row, RunReport


class Clock(Protocol):
    def now(self) -> float: ...
    def sleep(self, seconds: float) -> None: ...


@dataclass
class Obs:
    """What a step found: converged, or the plan row of what it would do (and why it cannot, when blocking)."""

    converged: bool
    target: str
    marker: str = ""
    action: str = ""
    detail: str = ""
    blocking: str | None = None
    hint: str | None = None


class Step[C](Protocol):
    name: str  # the step named by a failure record, e.g. "repository"
    kind: str  # the plan's kind column
    mode: str  # "act", "wait" or "check"
    wait_label: str  # how a dry run lists the wait ("" for none)
    stops_plan: bool  # a blocking error here makes later observations meaningless (the preflight)
    timeout: float
    interval: float

    def observe(self, ctx: C) -> Obs: ...
    def apply(self, ctx: C, obs: Obs) -> str: ...
    def tick(self, ctx: C, obs: Obs, elapsed: float) -> None: ...
    def timed_out(self, ctx: C, obs: Obs, waited: float) -> OspError: ...


class BaseStep[C]:
    """Defaults for the optional parts of a step."""

    name = ""
    kind = ""
    mode = "act"
    wait_label = ""
    stops_plan = False
    timeout = 0.0
    interval = 5.0

    def apply(self, ctx: C, obs: Obs) -> str:  # pragma: no cover - only act steps apply
        raise NotImplementedError

    def tick(self, ctx: C, obs: Obs, elapsed: float) -> None:
        return None

    def timed_out(self, ctx: C, obs: Obs, waited: float) -> OspError:
        return OspError(
            f"{self.kind} not ready after {duration(waited)}: {obs.detail}",
            hint="re-running the same command resumes from here",
        )


def duration(seconds: float) -> str:
    total = round(seconds)
    return f"{total // 60}m{total % 60:02d}s" if total >= 60 else f"{total}s"


class Engine[C]:
    def __init__(self, clock: Clock, log: logging.Logger, prefix: str, timeout_override: float | None) -> None:
        self.clock = clock
        self.log = log
        self.prefix = prefix
        self.timeout_override = timeout_override

    def plan(self, ctx: C, steps: Sequence[Step[C]], report: RunReport) -> None:
        """A dry run: observe only, collect plan rows, waits and blocking errors."""
        for step in steps:
            obs = self._observe(step, ctx)
            if obs.blocking:
                report.blocking.append(obs.blocking)
                if obs.hint:
                    report.hints.append(obs.hint)
                if step.stops_plan:
                    return
            if step.mode == "wait":
                if not obs.converged and not obs.blocking and step.wait_label:
                    report.waits.append(step.wait_label)
                continue
            if not obs.converged and obs.marker:
                report.rows.append(Row(step.name, obs.marker, obs.action, step.kind, obs.target, obs.detail))

    def run(self, ctx: C, steps: Sequence[Step[C]], report: RunReport) -> None:
        for step in steps:
            try:
                row = self._run_step(step, ctx)
            except OspError as exc:
                if exc.step is None:
                    exc.step = step.name
                raise
            report.rows.append(row)
            outcome = row.result.split(" ", 1)[0] if row.result else "done"
            event(
                self.log,
                logging.INFO,
                f"{self.prefix}.{step.name}.{outcome}",
                f"{step.kind} {row.target}: {row.result}",
            )

    def _observe(self, step: Step[C], ctx: C) -> Obs:
        try:
            return step.observe(ctx)
        except OspError as exc:
            if exc.step is None:
                exc.step = step.name
            raise

    def _run_step(self, step: Step[C], ctx: C) -> Row:
        obs = step.observe(ctx)
        if obs.blocking:
            raise OspError(obs.blocking, step=step.name, hint=obs.hint)
        if obs.converged:
            return Row(step.name, "", obs.action or "check", step.kind, obs.target, obs.detail, "unchanged")
        if step.mode == "wait":
            waited, obs = self._wait(step, ctx, obs)
            return Row(step.name, "", "wait", step.kind, obs.target, obs.detail, f"waited {duration(waited)}")
        if step.mode == "check":
            event(
                self.log,
                logging.WARNING,
                f"{self.prefix}.{step.name}.warned",
                f"{step.kind} {obs.target}: {obs.detail}",
            )
            return Row(step.name, obs.marker, obs.action, step.kind, obs.target, obs.detail, "warned")
        result = step.apply(ctx, obs)
        return Row(step.name, obs.marker, obs.action, step.kind, obs.target, obs.detail, result)

    def _wait(self, step: Step[C], ctx: C, obs: Obs) -> tuple[float, Obs]:
        limit = self.timeout_override if self.timeout_override is not None else step.timeout
        started = self.clock.now()
        event(self.log, logging.INFO, f"{self.prefix}.{step.name}.waiting", f"waiting for {step.kind}: {obs.detail}")
        while True:
            elapsed = self.clock.now() - started
            if elapsed >= limit:
                raise step.timed_out(ctx, obs, elapsed)
            step.tick(ctx, obs, elapsed)
            self.clock.sleep(min(step.interval, max(limit - elapsed, 0.0)))
            obs = step.observe(ctx)
            if obs.blocking:
                raise OspError(obs.blocking, step=step.name, hint=obs.hint)
            if obs.converged:
                return self.clock.now() - started, obs
