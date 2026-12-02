"""The step engine: converged, applied, waited, timed-out, blocking and predicted steps (design D8)."""

import logging

import pytest
from fakes import FakeClock

from osp.errors import OspError
from osp.output import RunReport
from osp.steps import BaseStep, Engine, Obs, duration


class Ctx:
    def __init__(self) -> None:
        self.ready_at = 0.0
        self.applied = 0
        self.clock = FakeClock(0.0)


class Act(BaseStep[Ctx]):
    name = kind = "thing"

    def __init__(self, converged: bool = False, blocking: str | None = None) -> None:
        self.converged = converged
        self.blocking = blocking

    def observe(self, ctx: Ctx) -> Obs:
        if self.blocking:
            return Obs(False, "t", blocking=self.blocking, hint="h")
        return Obs(self.converged or ctx.applied > 0, "t", "+", "create", "detail")

    def apply(self, ctx: Ctx, obs: Obs) -> str:
        ctx.applied += 1
        return "created"


class Wait(BaseStep[Ctx]):
    name = kind = "wait"
    mode = "wait"
    wait_label = "the wait"
    timeout = 100.0
    interval = 10.0

    def observe(self, ctx: Ctx) -> Obs:
        return Obs(ctx.clock.now() >= ctx.ready_at, "t", detail="not yet")


class Check(BaseStep[Ctx]):
    name = kind = "check"
    mode = "check"

    def observe(self, ctx: Ctx) -> Obs:
        return Obs(False, "t", "!", "check", "a warning")


def engine(ctx: Ctx, timeout: float | None = None) -> Engine[Ctx]:
    return Engine(ctx.clock, logging.getLogger("t"), "test", timeout)


def report(dry: bool) -> RunReport:
    return RunReport("title", "a", "t", "team-t", "t", dry)


def test_converged_step_is_unchanged() -> None:
    ctx = Ctx()
    out = report(False)
    engine(ctx).run(ctx, [Act(converged=True)], out)
    assert [r.result for r in out.rows] == ["unchanged"] and ctx.applied == 0


def test_applied_step() -> None:
    ctx = Ctx()
    out = report(False)
    engine(ctx).run(ctx, [Act()], out)
    assert [(r.marker, r.result) for r in out.rows] == [("+", "created")] and ctx.applied == 1


def test_wait_step_reports_the_time_waited() -> None:
    ctx = Ctx()
    ctx.ready_at = 125.0
    out = report(False)
    engine(ctx, timeout=600).run(ctx, [Wait()], out)
    assert out.rows[0].result == "waited 2m10s"


def test_timed_out_wait() -> None:
    ctx = Ctx()
    ctx.ready_at = 1e9
    with pytest.raises(OspError, match="not ready after") as info:
        engine(ctx).run(ctx, [Wait()], report(False))
    assert info.value.step == "wait" and info.value.hint and "resumes" in info.value.hint


def test_blocking_step_stops_the_run() -> None:
    ctx = Ctx()
    with pytest.raises(OspError, match="nope") as info:
        engine(ctx).run(ctx, [Act(blocking="nope"), Act()], report(False))
    assert info.value.step == "thing" and ctx.applied == 0


def test_warning_check() -> None:
    ctx = Ctx()
    out = report(False)
    engine(ctx).run(ctx, [Check()], out)
    assert out.rows[0].result == "warned"


def test_plan_predicts_without_acting() -> None:
    ctx = Ctx()
    ctx.ready_at = 1e9
    out = report(True)
    engine(ctx).plan(ctx, [Act(), Wait(), Check(), Act(blocking="stop")], out)
    assert [r.marker for r in out.rows] == ["+", "!"]
    assert out.waits == ["the wait"] and out.blocking == ["stop"] and ctx.applied == 0


def test_errors_get_the_step_name() -> None:
    class Broken(Act):
        def observe(self, ctx: Ctx) -> Obs:
            raise OspError("broken")

    ctx = Ctx()
    with pytest.raises(OspError) as info:
        engine(ctx).run(ctx, [Broken()], report(False))
    assert info.value.step == "thing"
    with pytest.raises(OspError) as again:
        engine(ctx).plan(ctx, [Broken()], report(True))
    assert again.value.step == "thing"


def test_duration() -> None:
    assert (duration(5), duration(60), duration(134.4)) == ("5s", "1m00s", "2m14s")
