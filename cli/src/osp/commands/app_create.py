"""`osp app create`: repository from the template, team ownership, registration and the first deployment."""

from dataclasses import dataclass

from osp import apps, output
from osp.apps import AppCtx
from osp.commands import Invocation
from osp.errors import OspError
from osp.naming import check_app_name, fold_description
from osp.steps import Engine, Step


@dataclass(frozen=True)
class Options:
    name: str
    team: str
    description: str | None
    visibility: str
    dry_run: bool
    timeout: float | None


def create_scopes(ctx: AppCtx) -> apps.Scopes:
    return [(ctx.namespace, ctx.project, apps.CREATE_ACTIONS)]


def steps() -> list[Step[AppCtx]]:
    return [
        apps.Preflight(create_scopes),
        apps.RepositoryStep(),
        apps.BootstrapWait(),
        apps.ClaimStep(transfer=False),
        apps.OwnershipStep(),
        apps.TeamProjectCheck(),
        apps.ComponentStep(),
        apps.ImageWait(),
        apps.PackageCheck(),
        apps.WorkloadStep(),
        apps.DevelopmentWait(),
    ]


def run(inv: Invocation, options: Options) -> int:
    known = inv.teams()
    check_app_name(options.name, [t.name for t in known])
    description = fold_description(options.description)
    team = inv.team(options.team, known)
    settings = inv.settings()
    ctx = AppCtx(
        app=options.name,
        team=team,
        settings=settings,
        gh=inv.deps.github(settings, inv.masker),
        oc=inv.deps.openchoreo(settings, inv.masker, inv.log),
        ghcr=inv.deps.ghcr(settings),
        log=inv.log,
        clock=inv.deps.clock,
        dry_run=options.dry_run,
        description=description,
        visibility=options.visibility,
        timeout_override=options.timeout,
    )
    title = (
        f"Plan for {ctx.app} (team {team.name}, namespace {ctx.namespace}, project {ctx.project}):"
        if options.dry_run
        else f"{ctx.app} (team {team.name}, namespace {ctx.namespace}, project {ctx.project}):"
    )
    report = output.RunReport(title, ctx.app, team.name, ctx.namespace, ctx.project, options.dry_run)
    engine: Engine[AppCtx] = Engine(inv.deps.clock, inv.log, "app.create", options.timeout)
    if options.dry_run:
        engine.plan(ctx, steps(), report)
        report.links = dict(ctx.links)
        emit(inv, report)
        if report.blocking:
            raise OspError(
                report.blocking[0], step="plan", hint=(report.hints or ["the plan lists every blocking error"])[0]
            )
        return 0
    engine.run(ctx, steps(), report)
    report.links = {**ctx.links, "portal": portal_url(settings.portal_url, ctx.namespace, ctx.app)}
    if ctx.created_repo:
        report.next_steps.append(
            f"clone {ctx.full_name} and run its configure-repository recipe to apply the template's rulesets"
        )
    emit(inv, report)
    return 0


def portal_url(base: str, namespace: str, app: str) -> str:
    return f"{base}/catalog/{namespace}/component/{app}"


def emit(inv: Invocation, report: output.RunReport) -> None:
    if inv.fmt == "json":
        inv.write(output.to_json(report.document()))
    else:
        inv.write(output.report_text(report, inv.colour))
