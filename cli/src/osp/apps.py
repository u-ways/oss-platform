"""The steps of `osp app create` and `osp app owner set` (design D8), shared by both commands."""

import copy
import logging
from collections.abc import Callable, Mapping, Sequence
from dataclasses import dataclass, field
from typing import Any

from osp import descriptors, teams
from osp.descriptors import DescriptorError, WorkloadParts
from osp.errors import Conflict, OspError
from osp.ghcr import Ghcr, settings_url
from osp.github import Commit, GitHub, PullRequest, Repo, RepoExists
from osp.logs import event
from osp.openchoreo import Authz, OpenChoreo, denied_hint
from osp.settings import (
    APP_TOPIC,
    BINDING_FALLBACK_AFTER,
    BOOTSTRAP_INTERVAL,
    BOOTSTRAP_TIMEOUT,
    BOOTSTRAP_WORKFLOW,
    CATALOG_FILE,
    CI_DISPATCH_AFTER,
    CODEOWNERS_FILE,
    DEVELOPMENT_ENVIRONMENT,
    DEVELOPMENT_INTERVAL,
    DEVELOPMENT_TIMEOUT,
    IMAGE_INTERVAL,
    IMAGE_REF,
    IMAGE_TIMEOUT,
    IMAGE_WORKFLOW,
    LOGIN_RECIPE,
    MANAGED_BY_LABEL,
    MANAGED_BY_VALUE,
    OWNER_ANNOTATION,
    PROJECT_BINDING_TIMEOUT,
    PUBLISH_JOB,
    SLUG_ANNOTATION,
    TEAMS_APPLY_RECIPE,
    TEAMS_STATUS_RECIPE,
    WORKLOAD_FILE,
    Settings,
)
from osp.steps import BaseStep, Clock, Obs, duration
from osp.teams import Team

DISPLAY_ANNOTATION = "openchoreo.dev/display-name"
DESCRIPTION_ANNOTATION = "openchoreo.dev/description"
PULL_REQUEST_RULE = "pull_request"
REQUIRED_CHECKS_RULE = "required_status_checks"
FAILED_CONCLUSIONS = ("failure", "cancelled", "timed_out", "startup_failure")

CREATE_ACTIONS = (
    "project:view",
    "projectreleasebinding:view",
    "component:view",
    "component:create",
    "component:update",
    "workload:view",
    "workload:create",
    "workload:update",
    "releasebinding:view",
    "componentrelease:view",
)
TRANSFER_NEW_ACTIONS = (
    "project:view",
    "projectreleasebinding:view",
    "component:create",
    "workload:create",
    "releasebinding:view",
    "componentrelease:view",
)
TRANSFER_OLD_ACTIONS = ("component:view", "component:delete", "workload:view", "workload:delete", "releasebinding:view")


@dataclass
class AppCtx:
    """What one run knows: inputs, ports and the facts earlier steps observed."""

    app: str
    team: Team
    settings: Settings
    gh: GitHub
    oc: OpenChoreo
    ghcr: Ghcr
    log: logging.Logger
    clock: Clock
    dry_run: bool
    description: str = ""
    visibility: str = "public"
    timeout_override: float | None = None  # --timeout: the limit of every wait in the run, also inside steps
    repo: Repo | None = None
    repo_planned: bool = False
    created_repo: bool = False
    head: Commit | None = None
    image: str | None = None
    ci_url: str | None = None
    dispatched: bool = False
    has_port: bool | None = None
    parts: WorkloadParts | None = None
    parts_ref: str = ""
    pending_files: dict[str, str] = field(default_factory=dict)
    pending_base: str = ""
    old_team: str | None = None
    old_workload: dict[str, Any] | None = None
    binding_moved: bool = False
    binding_generation: int | None = None  # the development binding's generation before this run changed it
    links: dict[str, str] = field(default_factory=dict)

    @property
    def owner(self) -> str:
        return self.settings.github_owner

    def limit(self, default: float) -> float:
        return self.timeout_override if self.timeout_override is not None else default

    @property
    def full_name(self) -> str:
        return f"{self.owner}/{self.app}"

    @property
    def namespace(self) -> str:
        return teams.namespace(self.team.name)

    @property
    def project(self) -> str:
        return teams.project(self.team.name)

    @property
    def workload_name(self) -> str:
        return f"{self.app}-workload"

    @property
    def binding_name(self) -> str:
        return f"{self.app}-{DEVELOPMENT_ENVIRONMENT}"

    @property
    def branch(self) -> str:
        return self.repo.default_branch if self.repo else "main"

    @property
    def new_repo(self) -> bool:
        return self.repo_planned or self.created_repo

    @property
    def old_namespace(self) -> str | None:
        return teams.namespace(self.old_team) if self.old_team else None


def is_managed(resource: Mapping[str, Any]) -> bool:
    labels = (resource.get("metadata") or {}).get("labels") or {}
    return labels.get(MANAGED_BY_LABEL) == MANAGED_BY_VALUE


def condition(resource: Mapping[str, Any] | None, kind: str) -> Mapping[str, Any] | None:
    for item in ((resource or {}).get("status") or {}).get("conditions") or []:
        if item.get("type") == kind:
            return dict(item)
    return None


def observed_generation(resource: Mapping[str, Any] | None) -> int | None:
    """The generation the controller last reconciled: the Ready condition's, else the status's."""
    ready = condition(resource, "Ready") or {}
    for value in (ready.get("observedGeneration"), ((resource or {}).get("status") or {}).get("observedGeneration")):
        if isinstance(value, int) and not isinstance(value, bool):
            return value
    return None


def is_ready(resource: Mapping[str, Any] | None, after_generation: int | None = None) -> bool:
    """Ready, and not a condition left over from an earlier spec: it must have observed the current generation
    (when the API shows it) and, when the run changed the spec, a generation newer than `after_generation`."""
    ready = condition(resource, "Ready")
    if not ready or ready.get("status") != "True":
        return False
    observed = observed_generation(resource)
    generation = ((resource or {}).get("metadata") or {}).get("generation")
    if isinstance(generation, int) and observed is not None and observed < generation:
        return False
    return not (after_generation is not None and observed is not None and observed <= after_generation)


def release_image(release: Mapping[str, Any] | None) -> str | None:
    workload = ((release or {}).get("spec") or {}).get("workload") or {}
    image = (workload.get("container") or {}).get("image")
    return str(image) if image else None


def strip_status(resource: Mapping[str, Any]) -> dict[str, Any]:
    body = copy.deepcopy(dict(resource))
    body.pop("status", None)
    return body


Scopes = Sequence[tuple[str, str, Sequence[str]]]


def permission_check(oc: OpenChoreo, scopes: Scopes) -> Obs | None:
    """One evaluate call for every (namespace, project, actions); the denials of the first scope, else None."""
    requests = [Authz(action, ns, project) for ns, project, actions in scopes for action in actions]
    decisions = oc.evaluate(requests)
    denied: dict[tuple[str, str], list[str]] = {}
    for request, allowed in zip(requests, decisions, strict=True):
        if not allowed:
            denied.setdefault((request.namespace, request.project), []).append(request.action)
    if not denied:
        return None
    (namespace, project), actions = next(iter(denied.items()))
    hint = denied_hint(actions, namespace)
    wanted = next(list(a) for ns, p, a in scopes if (ns, p) == (namespace, project))
    if len(actions) == len(wanted):
        # Nothing at all is allowed there: the usual cause is a team that is not published yet, because its
        # access binding and group exist only once `just apply-teams` has run.
        team = teams.team_from_namespace(namespace) or namespace
        hint += (
            f"; if team {team} was added recently, publish it with `{TEAMS_APPLY_RECIPE}`, check "
            f"`{TEAMS_STATUS_RECIPE}`, then run `{LOGIN_RECIPE}` again so the token carries the new group"
        )
    if len(scopes) > 1:
        hint += "; a transfer between teams needs both teams, or a platform-engineer login"
    return Obs(
        False,
        f"{namespace}/{project}",
        blocking=f"permission denied in {namespace} (project {project}): {', '.join(actions)}",
        hint=hint,
    )


# --- preflight ---------------------------------------------------------------------------------------------------


class Preflight(BaseStep[AppCtx]):
    """GitHub identity, API identity and token, and every permission of the run, before any change."""

    name = "preflight"
    kind = "preflight"
    mode = "check"
    stops_plan = True

    def __init__(
        self, scopes: Callable[[AppCtx], Scopes], prepare: Callable[[AppCtx], Obs | None] | None = None
    ) -> None:
        self.scopes = scopes
        self.prepare = prepare

    def observe(self, ctx: AppCtx) -> Obs:
        target = f"{ctx.namespace}/{ctx.project}"
        login = ctx.gh.login()
        if login.lower() != ctx.owner.lower():
            return Obs(
                False,
                target,
                blocking=f"the GitHub token belongs to {login}, not the owner account {ctx.owner}",
                hint=f"unset GH_TOKEN, or use the owner's login: GH_TOKEN=$(gh auth token --user {ctx.owner})",
            )
        ctx.oc.verify()
        ctx.oc.namespaces(1)
        if self.prepare is not None:
            stop = self.prepare(ctx)
            if stop is not None:
                return stop
        denied = permission_check(ctx.oc, self.scopes(ctx))
        if denied:
            return denied
        return Obs(True, target, action="check", detail=f"GitHub {login}, OpenChoreo {ctx.oc.url}")


# --- repository --------------------------------------------------------------------------------------------------


class RepositoryStep(BaseStep[AppCtx]):
    name = "repository"
    kind = "repository"

    def observe(self, ctx: AppCtx) -> Obs:
        repo = ctx.gh.get_repo(ctx.full_name)
        template = ctx.settings.template_repo
        if repo is None:
            if ctx.dry_run:
                ctx.repo_planned = True
            return Obs(False, ctx.full_name, "+", "create", f"from {template}, {ctx.visibility}")
        if (repo.template or "").lower() != template.lower():
            return Obs(
                False,
                ctx.full_name,
                blocking=f"{ctx.full_name} exists but was not generated from {template}; osp will not adopt it",
                hint="choose another app name, or rename the existing repository",
            )
        ctx.repo = repo
        ctx.links["repository"] = repo.url
        return Obs(True, ctx.full_name, action="create", detail=f"from {template}")

    def apply(self, ctx: AppCtx, obs: Obs) -> str:
        try:
            ctx.gh.create_repo(ctx.app, visibility=ctx.visibility, description=ctx.description)
        except RepoExists:
            repo = ctx.gh.get_repo(ctx.full_name)
            if repo is None:
                raise OspError(
                    f"GitHub says {ctx.full_name} exists, but this token cannot read it",
                    hint=f"give the token access to {ctx.full_name} (or check its scopes) and re-run",
                ) from None
            again = self.observe(ctx)
            if again.blocking:
                raise OspError(again.blocking, hint=again.hint) from None
            return "unchanged"
        for _ in range(5):
            repo = ctx.gh.get_repo(ctx.full_name)
            if repo is not None:
                ctx.repo = repo
                ctx.created_repo = True
                ctx.links["repository"] = repo.url
                return "created"
            ctx.clock.sleep(2.0)
        raise OspError(
            f"{ctx.full_name} was created but this token cannot read it",
            hint=f"give the token access to {ctx.full_name} and re-run",
        )


# --- bootstrap ---------------------------------------------------------------------------------------------------


class BootstrapWait(BaseStep[AppCtx]):
    name = "bootstrap"
    kind = "bootstrap"
    mode = "wait"
    wait_label = "bootstrap"
    timeout = BOOTSTRAP_TIMEOUT
    interval = BOOTSTRAP_INTERVAL

    def observe(self, ctx: AppCtx) -> Obs:
        if ctx.repo_planned or ctx.repo is None:
            return Obs(False, ctx.full_name, detail="the template bootstrap has not run yet")
        workflow = ctx.gh.read_file(ctx.app, BOOTSTRAP_WORKFLOW, ctx.branch)
        catalog = ctx.gh.read_file(ctx.app, CATALOG_FILE, ctx.branch)
        name = descriptors.catalog_facts(catalog)[0] if catalog else None
        if workflow is None and name == ctx.app:
            return Obs(True, ctx.full_name, action="wait", detail="bootstrapped")
        runs = ctx.gh.workflow_runs(ctx.app, BOOTSTRAP_WORKFLOW)
        latest = max(runs, key=lambda r: r.id) if runs else None
        if latest and latest.status == "completed" and latest.conclusion in FAILED_CONCLUSIONS:
            return Obs(
                False,
                ctx.full_name,
                blocking=f"the template bootstrap run concluded {latest.conclusion}: {latest.url}",
                hint="read that run's log; fix the repository by hand, then re-run",
            )
        if workflow is not None:
            return Obs(False, ctx.full_name, detail=f"{BOOTSTRAP_WORKFLOW} still exists on {ctx.branch}")
        return Obs(False, ctx.full_name, detail=f"{CATALOG_FILE} names {name!r}, not {ctx.app!r}")

    def timed_out(self, ctx: AppCtx, obs: Obs, waited: float) -> OspError:
        return OspError(
            f"the template bootstrap of {ctx.full_name} has not finished: {obs.detail}",
            hint="re-running the same command resumes from here",
        )


# --- claim -------------------------------------------------------------------------------------------------------


def other_team_topics(topics: Sequence[str], team: str) -> list[str]:
    return [t for t in topics if teams.team_from_topic(t) and t != teams.topic(team)]


class ClaimStep(BaseStep[AppCtx]):
    """Topics before ownership files: a repository belongs to a team only through its team-<team> topic."""

    name = "claim"
    kind = "topics"

    def __init__(self, transfer: bool) -> None:
        self.transfer = transfer

    def observe(self, ctx: AppCtx) -> Obs:
        wanted = [APP_TOPIC, teams.topic(ctx.team.name)]
        if ctx.repo_planned or ctx.repo is None:
            return Obs(False, ctx.full_name, "+", "set", ", ".join(wanted))
        ctx.repo = ctx.gh.get_repo(ctx.full_name) or ctx.repo
        topics = list(ctx.repo.topics)
        others = other_team_topics(topics, ctx.team.name)
        if others and not self.transfer:
            other = teams.team_from_topic(others[0])
            return Obs(
                False,
                ctx.full_name,
                blocking=f"{ctx.full_name} is claimed by team {other} (topic {others[0]})",
                hint=f"to move it, run `osp app owner set {ctx.app} --team {ctx.team.name}`",
            )
        if not others and all(t in topics for t in wanted):
            return Obs(True, ctx.full_name, action="set", detail=", ".join(wanted))
        marker = "+" if ctx.new_repo else "!"
        detail = f"{', '.join(others)} -> {teams.topic(ctx.team.name)}" if others else ", ".join(wanted)
        return Obs(False, ctx.full_name, marker, "set", detail)

    def apply(self, ctx: AppCtx, obs: Obs) -> str:
        repo = ctx.repo or ctx.gh.get_repo(ctx.full_name)
        if repo is None:
            raise OspError(f"{ctx.full_name} disappeared during the run", hint="re-run the same command")
        kept = [t for t in repo.topics if not teams.team_from_topic(t)]
        topics = [*kept, *[t for t in (APP_TOPIC, teams.topic(ctx.team.name)) if t not in kept]]
        ctx.gh.set_topics(ctx.app, topics)
        return "updated"


# --- ownership ---------------------------------------------------------------------------------------------------


def ownership_message(ctx: AppCtx) -> str:
    return f"chore(ownership): assign {ctx.app} to team {ctx.team.name}"


class OwnershipStep(BaseStep[AppCtx]):
    name = "ownership"
    kind = "ownership"

    def _desired(self, ctx: AppCtx, ref: str) -> tuple[dict[str, str], list[str]]:
        catalog = ctx.gh.read_file(ctx.app, CATALOG_FILE, ref)
        codeowners = ctx.gh.read_file(ctx.app, CODEOWNERS_FILE, ref)
        if catalog is None:
            raise DescriptorError(f"{ctx.full_name} has no {CATALOG_FILE}", hint="restore it from the template")
        owner = teams.catalog_owner(ctx.team.name)
        new_catalog = descriptors.edit_catalog(catalog, ctx.app, owner, ctx.full_name)
        new_codeowners = descriptors.rebuild_codeowners(codeowners or "", teams.codeowner_handles(ctx.team))
        files: dict[str, str] = {}
        details = []
        if new_catalog != catalog:
            files[CATALOG_FILE] = new_catalog
            details.append(f"owner {owner}")
        if new_codeowners != (codeowners or ""):
            files[CODEOWNERS_FILE] = new_codeowners
            details.append("CODEOWNERS * " + " ".join(teams.codeowner_handles(ctx.team)))
        return files, details

    def observe(self, ctx: AppCtx) -> Obs:
        owner = teams.catalog_owner(ctx.team.name)
        handles = " ".join(teams.codeowner_handles(ctx.team))
        if ctx.repo_planned or ctx.repo is None:
            return Obs(False, ctx.full_name, "+", "commit", f"owner {owner}; CODEOWNERS * {handles}")
        head = ctx.gh.head(ctx.app, ctx.branch)
        try:
            files, details = self._desired(ctx, head.sha)
        except DescriptorError as exc:
            return Obs(False, ctx.full_name, blocking=exc.message, hint=exc.hint)
        ctx.pending_files = files
        ctx.pending_base = head.sha
        if not files:
            return Obs(True, ctx.full_name, action="commit", detail=f"owner {owner}")
        return Obs(False, ctx.full_name, "+" if ctx.new_repo else "!", "commit", "; ".join(details))

    def apply(self, ctx: AppCtx, obs: Obs) -> str:
        rules = ctx.gh.branch_rules(ctx.app, ctx.branch)
        if PULL_REQUEST_RULE in rules:
            self._through_pull_request(ctx, requires_checks=REQUIRED_CHECKS_RULE in rules)
            return "updated"
        try:
            ctx.gh.commit_files(ctx.app, ctx.branch, ctx.pending_base, ownership_message(ctx), ctx.pending_files)
        except Conflict:
            again = self.observe(ctx)
            if again.blocking:
                raise OspError(again.blocking, hint=again.hint) from None
            if again.converged:
                return "unchanged"
            ctx.gh.commit_files(ctx.app, ctx.branch, ctx.pending_base, ownership_message(ctx), ctx.pending_files)
        return "updated"

    def _through_pull_request(self, ctx: AppCtx, *, requires_checks: bool) -> None:
        """Commit to osp's own branch, open (or reuse) its pull request, wait for the required checks, merge.

        Only a pull request from this repository's own branch is used, and it is merged only while its head is
        the commit osp checked and it changes nothing but the ownership records (a fork can open a pull request
        from a branch of the same name, and anyone with write access can push to the branch)."""
        branch = f"osp/ownership-{ctx.team.name}"
        message = ownership_message(ctx)
        prs = ctx.gh.open_prs(ctx.app, branch)
        foreign = [p for p in prs if p.cross_repository or p.head_owner.lower() != ctx.owner.lower()]
        if foreign:
            raise OspError(
                f"an open pull request from another repository uses osp's branch name {branch}: "
                f"{', '.join(p.url for p in foreign)}; osp merges only its own branch",
                hint="close that pull request (osp did not open it), then re-run the same command",
            )
        sha = ctx.gh.branch_sha(ctx.app, branch)
        if sha is None:
            ctx.gh.create_branch(ctx.app, branch, ctx.pending_base)
            sha = ctx.pending_base
        # The records wanted are the ones computed from the default branch's head, whatever the branch holds.
        stale = {path: text for path, text in ctx.pending_files.items() if ctx.gh.read_file(ctx.app, path, sha) != text}
        if stale:
            sha = ctx.gh.commit_files(ctx.app, branch, sha, message, stale)
        pr = prs[0] if prs else None
        if pr is None:
            body = (
                f"Assigns {ctx.app} to the team {ctx.team.name}: `spec.owner` in {CATALOG_FILE} and the default "
                f"rule of {CODEOWNERS_FILE}. Opened by osp because the default branch requires pull requests."
            )
            pr = ctx.gh.create_pr(ctx.app, head=branch, base=ctx.branch, title=message, body=body)
        ctx.links["ownership pull request"] = pr.url
        self._wait_for_checks(ctx, pr, requires_checks)
        extra = sorted(set(ctx.gh.pr_files(ctx.app, pr.number)) - set(ctx.pending_files))
        if extra:
            raise OspError(
                f"{pr.url} changes more than the ownership records ({', '.join(extra)}); osp will not merge it",
                hint=f"remove those changes from {branch} or close the pull request, then re-run the same command",
            )
        # --match-head-commit: GitHub refuses the merge if anything was pushed after the commit osp checked.
        ctx.gh.merge_pr(ctx.app, pr.number, sha)

    def _wait_for_checks(self, ctx: AppCtx, pr: PullRequest, requires_checks: bool) -> None:
        """Wait until every required check passed. With a required-checks rule, no reported check is not a pass:
        osp's admin merge must skip only the review rule, never CI."""
        limit = ctx.limit(IMAGE_TIMEOUT)
        started = ctx.clock.now()
        while True:
            checks = ctx.gh.pr_checks(ctx.app, pr.number)
            failed = [c for c in checks if c.bucket in ("fail", "cancel")]
            if failed:
                raise OspError(
                    f"required check {failed[0].name} failed on {pr.url}; the pull request stays open",
                    hint="fix the check, then re-run the same command",
                )
            pending = [c.name for c in checks if c.bucket == "pending"]
            if checks and not pending:
                return
            if not checks and not requires_checks:
                return
            elapsed = ctx.clock.now() - started
            if elapsed >= limit:
                waiting = ", ".join(pending) if pending else "no required check has reported yet"
                raise OspError(
                    f"the required checks of {pr.url} have not passed after {duration(elapsed)} ({waiting}); "
                    "the pull request stays open and unmerged",
                    hint="re-running the same command resumes (it reuses the branch and the pull request)",
                )
            ctx.clock.sleep(min(IMAGE_INTERVAL, max(limit - elapsed, 0.0)))


# --- team project ------------------------------------------------------------------------------------------------


class TeamProjectCheck(BaseStep[AppCtx]):
    name = "team-project"
    kind = "team project"
    mode = "wait"
    timeout = PROJECT_BINDING_TIMEOUT
    interval = BOOTSTRAP_INTERVAL

    def observe(self, ctx: AppCtx) -> Obs:
        target = f"{ctx.namespace}/{ctx.project}"
        hint = f"publish the teams with `{TEAMS_APPLY_RECIPE}`, then check `{TEAMS_STATUS_RECIPE}`"
        project = ctx.oc.get(ctx.namespace, "projects", ctx.project)
        if project is None:
            return Obs(
                False,
                target,
                blocking=f"namespace {ctx.namespace} or its project {ctx.project} does not exist",
                hint=hint,
            )
        kind = ((project.get("spec") or {}).get("type") or {}).get("name")
        if kind != teams.PROJECT_TYPE:
            return Obs(
                False, target, blocking=f"project {target} is of type {kind}, not {teams.PROJECT_TYPE}", hint=hint
            )
        bindings = ctx.oc.list_resources(ctx.namespace, "projectreleasebindings")
        for binding in bindings:
            spec = binding.get("spec") or {}
            owner = (spec.get("owner") or {}).get("projectName")
            if owner == ctx.project and spec.get("environment") == DEVELOPMENT_ENVIRONMENT:
                return Obs(True, target, action="check", detail=f"type {teams.PROJECT_TYPE}, development bound")
        detail = f"project {target} has no {DEVELOPMENT_ENVIRONMENT} binding yet"
        if ctx.dry_run:
            return Obs(False, target, blocking=detail, hint=hint)
        return Obs(False, target, detail=detail)

    def timed_out(self, ctx: AppCtx, obs: Obs, waited: float) -> OspError:
        return OspError(
            obs.detail,
            hint=f"publish the teams with `{TEAMS_APPLY_RECIPE}`, then check `{TEAMS_STATUS_RECIPE}`",
        )


# --- component ---------------------------------------------------------------------------------------------------


def load_parts(ctx: AppCtx) -> WorkloadParts:
    """The converted workload.yaml of the default branch's head (the D7 defaults without one)."""
    # Component port discovery precedes CI. Refresh the descriptor if the image commit differs.
    ref = ctx.head.sha if ctx.head else ctx.pending_base
    if ctx.parts is None or ctx.parts_ref != ref:
        text = None
        if ctx.repo is not None and not ctx.repo_planned:
            text = ctx.gh.read_file(ctx.app, WORKLOAD_FILE, ref)
        settings = ctx.settings
        ctx.parts = descriptors.convert_workload(
            text,
            ctx.app,
            settings.app_oidc_issuer,
            settings.app_oidc_jwks_url,
            read_file=lambda path: ctx.gh.read_file(ctx.app, path, ref),
        )
        ctx.parts_ref = ref
        for warning in ctx.parts.warnings:
            event(ctx.log, logging.WARNING, "app.workload.unsupported", warning)
    return ctx.parts


def type_has_port(ctx: AppCtx) -> bool:
    if ctx.has_port is None:
        schema = ctx.oc.component_type_schema(ctx.settings.component_type)
        ctx.has_port = "port" in (schema.get("properties") or {})
    return ctx.has_port


def component_body(ctx: AppCtx, existing: Mapping[str, Any] | None, port: int | None) -> dict[str, Any]:
    body: dict[str, Any] = (
        strip_status(existing) if existing else {"metadata": {"name": ctx.app, "namespace": ctx.namespace}, "spec": {}}
    )
    metadata = body.setdefault("metadata", {})
    metadata.setdefault("labels", {})[MANAGED_BY_LABEL] = MANAGED_BY_VALUE
    annotations = metadata.setdefault("annotations", {})
    annotations.setdefault(DISPLAY_ANNOTATION, ctx.app)
    if ctx.description:
        annotations[DESCRIPTION_ANNOTATION] = ctx.description
    annotations[OWNER_ANNOTATION] = teams.portal_owner(ctx.team.name)
    annotations[SLUG_ANNOTATION] = ctx.full_name
    spec = body.setdefault("spec", {})
    spec["owner"] = {"projectName": ctx.project}
    spec["componentType"] = {"kind": "ClusterComponentType", "name": ctx.settings.component_type}
    spec["autoDeploy"] = True
    if port is not None:
        spec.setdefault("parameters", {})["port"] = port
    return body


class ComponentStep(BaseStep[AppCtx]):
    name = "component"
    kind = "component"

    def __init__(self, copy_from_old: bool = False) -> None:
        self.copy_from_old = copy_from_old

    def _port(self, ctx: AppCtx) -> int | None:
        if not type_has_port(ctx):
            return None
        if self.copy_from_old and ctx.old_workload:
            return descriptors.http_port(((ctx.old_workload.get("spec") or {}).get("endpoints")) or {})
        return descriptors.http_port(load_parts(ctx).endpoints)

    def observe(self, ctx: AppCtx) -> Obs:
        target = f"{ctx.namespace}/{ctx.app}"
        existing = ctx.oc.get(ctx.namespace, "components", ctx.app)
        port = self._port(ctx)
        shown_port = port if port is not None else self._endpoint_port(ctx)
        detail = f"{ctx.settings.component_type}, project {ctx.project}" + (
            f", port {shown_port}" if shown_port else ""
        )
        if existing is None:
            return Obs(False, target, "+", "create", detail)
        if not is_managed(existing):
            return Obs(
                False,
                target,
                blocking=f"component {target} exists but is not managed by osp "
                f"(no {MANAGED_BY_LABEL}={MANAGED_BY_VALUE})",
                hint="choose another app name, or ask its owner to remove it",
            )
        if strip_status(existing) == component_body(ctx, existing, port):
            return Obs(True, target, action="create", detail=detail)
        return Obs(False, target, "!", "update", detail)

    def _endpoint_port(self, ctx: AppCtx) -> int | None:
        if self.copy_from_old:
            return None
        return descriptors.http_port(load_parts(ctx).endpoints)

    def apply(self, ctx: AppCtx, obs: Obs) -> str:
        existing = ctx.oc.get(ctx.namespace, "components", ctx.app)
        port = self._port(ctx)
        if existing is None:
            try:
                ctx.oc.create(ctx.namespace, "components", component_body(ctx, None, port))
                return "created"
            except Conflict:
                existing = ctx.oc.get(ctx.namespace, "components", ctx.app)
                if existing is None or not is_managed(existing):
                    raise
        ctx.oc.update(ctx.namespace, "components", ctx.app, component_body(ctx, existing, port))
        return "updated"


# --- image and package -------------------------------------------------------------------------------------------


class ImageWait(BaseStep[AppCtx]):
    """CI on the default branch's head succeeded and published its image."""

    name = "image"
    kind = "CI image"
    mode = "wait"
    wait_label = "CI image"
    timeout = IMAGE_TIMEOUT
    interval = IMAGE_INTERVAL

    def observe(self, ctx: AppCtx) -> Obs:
        if ctx.repo_planned or ctx.repo is None:
            return Obs(False, f"ghcr.io/{ctx.full_name}", detail="CI has not run yet")
        ctx.head = ctx.gh.head(ctx.app, ctx.branch)
        sha = ctx.head.sha
        target = IMAGE_REF.format(owner=ctx.owner, name=ctx.app, sha=sha)
        runs = [r for r in ctx.gh.workflow_runs(ctx.app, IMAGE_WORKFLOW, sha) if r.head_sha == sha]
        if not runs:
            return Obs(False, target, detail=f"no CI run for {sha[:12]} yet")
        run = max(runs, key=lambda r: r.id)
        ctx.ci_url = run.url
        ctx.links["ci"] = run.url
        if run.status != "completed":
            return Obs(False, target, detail=f"CI run {run.url} is {run.status}")
        if run.conclusion != "success":
            return Obs(
                False,
                target,
                blocking=f"the CI run for {sha[:12]} concluded {run.conclusion}: {run.url}",
                hint="fix the build on the default branch, then re-run the same command",
            )
        publish = next((j for j in ctx.gh.run_jobs(ctx.app, run.id) if j.name == PUBLISH_JOB), None)
        if publish is None or publish.conclusion != "success":
            state = publish.conclusion if publish else "missing"
            return Obs(
                False,
                target,
                blocking=f"the CI run {run.url} succeeded but its {PUBLISH_JOB} job was {state}, "
                "so no image was published",
                hint="push a commit to the default branch (or re-run CI on it), then re-run the same command",
            )
        ctx.image = target
        return Obs(True, target, action="wait", detail=f"published by {run.url}")

    def tick(self, ctx: AppCtx, obs: Obs, elapsed: float) -> None:
        if elapsed >= CI_DISPATCH_AFTER and not ctx.dispatched and obs.detail.startswith("no CI run"):
            ctx.dispatched = True
            ctx.gh.dispatch(ctx.app, IMAGE_WORKFLOW, ctx.branch)
            event(
                ctx.log,
                logging.INFO,
                "app.create.image.dispatched",
                f"no CI run appeared; dispatched CI on {ctx.branch}",
            )

    def timed_out(self, ctx: AppCtx, obs: Obs, waited: float) -> OspError:
        return OspError(f"no published image yet: {obs.detail}", hint="re-running the same command resumes from here")


class PackageCheck(BaseStep[AppCtx]):
    name = "package"
    kind = "package"
    mode = "check"

    def observe(self, ctx: AppCtx) -> Obs:
        target = f"ghcr.io/{ctx.full_name}"
        manual = "manual: make the package public after its first publish"
        if ctx.image is None or ctx.head is None:
            return Obs(False, target, "!", "check", manual)
        result = ctx.ghcr.pull_check(ctx.owner, ctx.app, ctx.head.sha)
        if result.pullable:
            return Obs(True, target, action="check", detail="anonymously pullable")
        if ctx.settings.pull_check == "warn":
            return Obs(False, target, "!", "check", f"not anonymously pullable ({result.detail}); OSP_PULL_CHECK=warn")
        if ctx.dry_run:
            return Obs(False, target, "!", "check", manual)
        return Obs(
            False,
            target,
            blocking=(
                f"{ctx.image} cannot be pulled anonymously ({result.detail}): new GHCR packages are private, and "
                "only the GitHub web UI can make one public"
            ),
            hint=f"make the package public at {settings_url(ctx.owner, ctx.app)}; re-running the same command resumes",
        )


# --- workload ----------------------------------------------------------------------------------------------------


def workload_fields(ctx: AppCtx) -> tuple[str, list[dict[str, Any]], dict[str, Any], dict[str, Any]]:
    """(image, env, endpoints, source) of the Workload this run wants."""
    if ctx.old_workload is not None:
        spec = ctx.old_workload.get("spec") or {}
        container = spec.get("container") or {}
        return (
            str(container.get("image") or ""),
            list(container.get("env") or []),
            dict(spec.get("endpoints") or {}),
            dict(spec.get("source") or {}),
        )
    parts = load_parts(ctx)
    if ctx.head is None or ctx.image is None or ctx.repo is None:
        raise OspError("the workload needs a published image first", hint="re-run the same command")
    source = {
        "commit": ctx.head.sha,
        "branch": ctx.branch,
        "repository": ctx.repo.url,
        "authoredAt": ctx.head.authored_at,
    }
    return ctx.image, parts.env, parts.endpoints, source


def workload_body(ctx: AppCtx, existing: Mapping[str, Any] | None) -> dict[str, Any]:
    image, env, endpoints, source = workload_fields(ctx)
    body: dict[str, Any] = (
        strip_status(existing) if existing else {"metadata": {"name": ctx.workload_name, "namespace": ctx.namespace}}
    )
    body.setdefault("metadata", {}).setdefault("labels", {})[MANAGED_BY_LABEL] = MANAGED_BY_VALUE
    spec = body.setdefault("spec", {})
    spec["owner"] = {"projectName": ctx.project, "componentName": ctx.app}
    container = spec.setdefault("container", {})
    container["image"] = image
    container["env"] = env
    spec["endpoints"] = endpoints
    if source:
        spec["source"] = source
    return body


class WorkloadStep(BaseStep[AppCtx]):
    name = "workload"
    kind = "workload"

    def observe(self, ctx: AppCtx) -> Obs:
        target = f"{ctx.namespace}/{ctx.workload_name}"
        if ctx.old_workload is None and (ctx.image is None or ctx.head is None):
            if ctx.repo_planned or ctx.head is None:
                return Obs(False, target, "+", "create", f"ghcr.io/{ctx.full_name}:<sha built by CI>")
            existing = ctx.oc.get(ctx.namespace, "workloads", ctx.workload_name)
            image = IMAGE_REF.format(owner=ctx.owner, name=ctx.app, sha=ctx.head.sha)
            return Obs(False, target, "!" if existing else "+", "update" if existing else "create", image)
        existing = ctx.oc.get(ctx.namespace, "workloads", ctx.workload_name)
        image = workload_fields(ctx)[0]
        if existing is None:
            return Obs(False, target, "+", "create", image)
        if not is_managed(existing):
            return Obs(
                False,
                target,
                blocking=f"workload {target} exists but is not managed by osp",
                hint="choose another app name, or ask its owner to remove it",
            )
        if strip_status(existing) == workload_body(ctx, existing):
            return Obs(True, target, action="create", detail=image)
        return Obs(False, target, "!", "update", image)

    def apply(self, ctx: AppCtx, obs: Obs) -> str:
        remember_binding(ctx)
        existing = ctx.oc.get(ctx.namespace, "workloads", ctx.workload_name)
        if existing is None:
            try:
                ctx.oc.create(ctx.namespace, "workloads", workload_body(ctx, None))
                return "created"
            except Conflict:
                existing = ctx.oc.get(ctx.namespace, "workloads", ctx.workload_name)
                if existing is None or not is_managed(existing):
                    raise
        ctx.oc.update(ctx.namespace, "workloads", ctx.workload_name, workload_body(ctx, existing))
        return "updated"


# --- development -------------------------------------------------------------------------------------------------


def remember_binding(ctx: AppCtx) -> None:
    """Before a change that moves the development binding to another image, note the generation its controller
    has seen, so the development wait never counts a Ready condition left from the previous release."""
    binding = ctx.oc.get(ctx.namespace, "releasebindings", ctx.binding_name)
    if binding is None:
        return
    release = str((binding.get("spec") or {}).get("releaseName") or "")
    running = release_image(ctx.oc.get(ctx.namespace, "componentreleases", release)) if release else None
    if running != expected_image(ctx):
        ctx.binding_generation = observed_generation(binding)


def expected_image(ctx: AppCtx) -> str | None:
    if ctx.old_workload is not None:
        return workload_fields(ctx)[0]
    return ctx.image


class DevelopmentWait(BaseStep[AppCtx]):
    """The development release binding is Ready on a release of the expected image."""

    name = "development"
    kind = "development"
    mode = "wait"
    wait_label = "development"
    timeout = DEVELOPMENT_TIMEOUT
    interval = DEVELOPMENT_INTERVAL

    def observe(self, ctx: AppCtx) -> Obs:
        target = f"{ctx.namespace}/{ctx.binding_name}"
        image = expected_image(ctx)
        if image is None:
            return Obs(False, target, detail="no image yet")
        binding = ctx.oc.get(ctx.namespace, "releasebindings", ctx.binding_name)
        if binding is None:
            return Obs(False, target, detail=f"{ctx.binding_name} does not exist yet")
        release_name = str((binding.get("spec") or {}).get("releaseName") or "")
        release = ctx.oc.get(ctx.namespace, "componentreleases", release_name) if release_name else None
        running = release_image(release)
        if running != image:
            return Obs(False, target, detail=f"{ctx.binding_name} is on {running or 'no release'}, not {image}")
        if not is_ready(binding, ctx.binding_generation):
            ready = condition(binding, "Ready") or {}
            message = ready.get("message") or "no condition yet"
            if ready.get("status") == "True":
                message = "its Ready condition predates the new release"
            return Obs(False, target, detail=f"{ctx.binding_name} is not Ready: {message}")
        return Obs(True, target, action="wait", detail=f"Ready on {image}")

    def tick(self, ctx: AppCtx, obs: Obs, elapsed: float) -> None:
        """The D8 fallback: when autoDeploy has not moved the binding, point it at the latest release of the image."""
        if ctx.binding_moved or elapsed < BINDING_FALLBACK_AFTER or "is on" not in obs.detail:
            return
        binding = ctx.oc.get(ctx.namespace, "releasebindings", ctx.binding_name)
        component = ctx.oc.get(ctx.namespace, "components", ctx.app)
        latest = (((component or {}).get("status") or {}).get("latestRelease") or {}).get("name")
        if binding is None or not latest or (binding.get("spec") or {}).get("releaseName") == latest:
            return
        if release_image(ctx.oc.get(ctx.namespace, "componentreleases", str(latest))) != expected_image(ctx):
            return
        body = strip_status(binding)
        body.setdefault("spec", {})["releaseName"] = latest
        ctx.binding_generation = observed_generation(binding)
        ctx.oc.update(ctx.namespace, "releasebindings", ctx.binding_name, body)
        ctx.binding_moved = True
        event(ctx.log, logging.INFO, "app.development.binding.updated", f"pointed {ctx.binding_name} at {latest}")

    def timed_out(self, ctx: AppCtx, obs: Obs, waited: float) -> OspError:
        causes = diagnose(ctx)
        for cause in causes:
            event(ctx.log, logging.WARNING, "app.development.diagnostic", cause)
        message = f"{ctx.binding_name} is not Ready after the wait: {obs.detail}"
        if causes:
            message += "; " + "; ".join(causes)
        return OspError(message, hint="fix the cause above, then re-run the same command (it resumes)")


def diagnose(ctx: AppCtx) -> list[str]:
    """The binding's last condition, then pod reasons and Warning events from its resource tree."""
    causes: list[str] = []
    binding = ctx.oc.get(ctx.namespace, "releasebindings", ctx.binding_name)
    conditions = ((binding or {}).get("status") or {}).get("conditions") or []
    if conditions:
        last = conditions[-1]
        causes.append(f"condition {last.get('type')}: {last.get('message') or last.get('reason')}")
    tree = ctx.oc.binding_tree(ctx.namespace, ctx.binding_name)
    for release in tree.get("renderedReleases") or []:
        for node in release.get("nodes") or []:
            kind = node.get("kind")
            if kind not in ("Pod", "Deployment"):
                continue
            status = ((node.get("object") or {}).get("status")) or {}
            for container in status.get("containerStatuses") or []:
                waiting = (container.get("state") or {}).get("waiting") or {}
                if waiting.get("reason"):
                    causes.append(f"pod {node.get('name')}: {waiting['reason']}")
            events = ctx.oc.binding_events(
                ctx.namespace,
                ctx.binding_name,
                kind=str(kind),
                name=str(node.get("name")),
                group=str(node.get("group") or ""),
                version=str(node.get("version") or "v1"),
            )
            for item in events:
                if item.get("type") == "Warning":
                    causes.append(f"{item.get('reason')}: {item.get('message')}")
    return list(dict.fromkeys(causes))[:12]


# --- old registration (transfers) --------------------------------------------------------------------------------


class OldResourceDelete(BaseStep[AppCtx]):
    """Delete the old namespace's osp-managed Workload, then Component, once the new binding is Ready."""

    def __init__(self, resource: str) -> None:
        self.resource = resource  # "workloads" or "components"
        self.name = f"old-{resource[:-1]}"
        self.kind = resource[:-1]

    def _name(self, ctx: AppCtx) -> str:
        return ctx.workload_name if self.resource == "workloads" else ctx.app

    def observe(self, ctx: AppCtx) -> Obs:
        ns = ctx.old_namespace
        if ns is None:
            return Obs(True, f"-/{self._name(ctx)}", action="delete")
        target = f"{ns}/{self._name(ctx)}"
        existing = ctx.oc.get(ns, self.resource, self._name(ctx))
        if existing is None:
            return Obs(True, target, action="delete")
        if not is_managed(existing):
            return Obs(False, target, blocking=f"{self.kind} {target} is not managed by osp; osp will not delete it")
        return Obs(False, target, "-", "delete", "")

    def apply(self, ctx: AppCtx, obs: Obs) -> str:
        if ctx.old_namespace is not None:
            ctx.oc.delete(ctx.old_namespace, self.resource, self._name(ctx))
        return "deleted"
