"""`osp app owner set`: move an app to another team, records and registration (design D8, transfers as moves)."""

from collections.abc import Callable
from dataclasses import dataclass

from osp import apps, output, teams
from osp.apps import AppCtx
from osp.commands import Invocation
from osp.commands.app_create import emit, portal_url
from osp.errors import OspError
from osp.naming import check_app_name
from osp.settings import DEVELOPMENT_ENVIRONMENT
from osp.steps import Engine, Obs, Step
from osp.teams import Team


@dataclass(frozen=True)
class Options:
    app: str
    team: str
    dry_run: bool
    timeout: float | None


def transfer_scopes(ctx: AppCtx) -> apps.Scopes:
    scopes: list[tuple[str, str, tuple[str, ...]]] = [(ctx.namespace, ctx.project, apps.TRANSFER_NEW_ACTIONS)]
    if ctx.old_team:
        scopes.append((teams.namespace(ctx.old_team), teams.project(ctx.old_team), apps.TRANSFER_OLD_ACTIONS))
    return scopes


def readable_component(ctx: AppCtx, namespace: str) -> dict[str, object] | None:
    try:
        return ctx.oc.get(namespace, "components", ctx.app)
    except OspError:
        return None


def locate(known: list[Team]) -> Callable[[AppCtx], Obs | None]:
    """Find the current registration by observation, so a resumed transfer still knows where it came from."""

    def prepare(ctx: AppCtx) -> Obs | None:
        target = f"{ctx.full_name}"
        repo = ctx.gh.get_repo(ctx.full_name)
        if repo is None:
            return Obs(
                False, target, blocking=f"{ctx.full_name} does not exist", hint="create it with `osp app create`"
            )
        ctx.repo = repo
        ctx.links["repository"] = repo.url
        from_topics = [t for t in (teams.team_from_topic(x) for x in repo.topics) if t and t != ctx.team.name]
        others = [t.name for t in known if t.name != ctx.team.name and t.name not in from_topics]
        for candidate in [*from_topics, *others]:
            component = readable_component(ctx, teams.namespace(candidate))
            if component is not None and apps.is_managed(component):
                ctx.old_team = candidate
                break
        if ctx.old_team is not None:
            old_ns = teams.namespace(ctx.old_team)
            bindings = ctx.oc.list_resources(old_ns, "releasebindings", component=ctx.app)
            promoted = sorted(
                {
                    str((b.get("spec") or {}).get("environment"))
                    for b in bindings
                    if ((b.get("spec") or {}).get("owner") or {}).get("componentName", ctx.app) == ctx.app
                    and (b.get("spec") or {}).get("environment") != DEVELOPMENT_ENVIRONMENT
                }
            )
            if promoted:
                return Obs(
                    False,
                    target,
                    blocking=f"{ctx.app} is deployed beyond development ({', '.join(promoted)}); osp moves only "
                    "apps that run in development alone",
                    hint="a promoted app moves through the documented platform migration (docs/osp-cli.md)",
                )
            ctx.old_workload = ctx.oc.get(old_ns, "workloads", ctx.workload_name)
        if ctx.old_workload is None:
            ctx.old_workload = ctx.oc.get(ctx.namespace, "workloads", ctx.workload_name)
        if ctx.old_workload is None:
            return Obs(
                False,
                target,
                blocking=f"{ctx.app} has no osp-managed registration to move "
                "(no Workload in any readable team namespace)",
                hint=f"register it with `osp app create {ctx.app} --team <team>` first",
            )
        return None

    return prepare


def steps(known: list[Team]) -> list[Step[AppCtx]]:
    return [
        apps.Preflight(transfer_scopes, locate(known)),
        apps.ClaimStep(transfer=True),
        apps.OwnershipStep(),
        apps.TeamProjectCheck(),
        apps.ComponentStep(copy_from_old=True),
        apps.WorkloadStep(),
        apps.DevelopmentWait(),
        apps.OldResourceDelete("workloads"),
        apps.OldResourceDelete("components"),
    ]


def run(inv: Invocation, options: Options) -> int:
    known = inv.teams()
    check_app_name(options.app, [t.name for t in known])
    team = inv.team(options.team, known)
    settings = inv.settings()
    ctx = AppCtx(
        app=options.app,
        team=team,
        settings=settings,
        gh=inv.deps.github(settings, inv.masker),
        oc=inv.deps.openchoreo(settings, inv.masker, inv.log),
        ghcr=inv.deps.ghcr(settings),
        log=inv.log,
        clock=inv.deps.clock,
        dry_run=options.dry_run,
        timeout_override=options.timeout,
    )
    engine: Engine[AppCtx] = Engine(inv.deps.clock, inv.log, "app.owner", options.timeout)
    plan = steps(known)
    report = output.RunReport("", ctx.app, team.name, ctx.namespace, ctx.project, options.dry_run)
    if options.dry_run:
        engine.plan(ctx, plan, report)
    else:
        engine.run(ctx, plan, report)
    source = ctx.old_team or team.name
    report.title = (
        f"Plan for {ctx.app} (team {source} -> {team.name}):"
        if options.dry_run
        else f"{ctx.app} (team {source} -> {team.name}):"
    )
    report.links = {**ctx.links}
    if not options.dry_run:
        report.links["portal"] = portal_url(settings.portal_url, ctx.namespace, ctx.app)
    emit(inv, report)
    if report.blocking:
        raise OspError(
            report.blocking[0], step="plan", hint=(report.hints or ["the plan lists every blocking error"])[0]
        )
    return 0
