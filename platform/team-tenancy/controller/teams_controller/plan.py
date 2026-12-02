"""Planning (design D5, D6, D8-D11 of add-team-tenancy): pure, from the snapshot, the reference
objects and one observation to the actions of a pass, plus per-team state and the removal guards.

Desired fields are compared as a subset of the observed object (labels and annotations key by
key, the rest by value; lists element by element), so fields other tools or the API server add
survive and a converged pass plans nothing. A binding's environmentConfigs is compared exactly: a
foreign key is listed in Action.clear so the executor removes it with a merge patch first.
"""

from __future__ import annotations

from dataclasses import dataclass, field
from typing import Any

from . import desired
from .config import Config
from .desired import Reference
from .idp import Group
from .model import Team
from .observe import ClusterState, IdpState, TeamNamespace, is_managed, is_managed_group, is_terminating

MISSING = object()


@dataclass
class Action:
    verb: str  # create | change | adopt | remove
    kind: str  # a Kubernetes kind, Group or GroupMembers
    name: str
    team: str
    namespace: str | None = None
    obj: dict[str, Any] | None = None
    reason: str = ""
    clear: list[str] = field(default_factory=list)
    group: Group | None = None
    description: str = ""
    add: list[str] = field(default_factory=list)
    remove: list[str] = field(default_factory=list)

    @property
    def ref(self) -> str:
        return f"{self.namespace}/{self.name}" if self.namespace else self.name


@dataclass
class TeamStatus:
    state: str
    namespace: str
    projects: list[str] = field(default_factory=list)
    cells: dict[str, str] = field(default_factory=dict)
    missing_members: list[str] = field(default_factory=list)
    errors: list[str] = field(default_factory=list)
    reason: str = ""


@dataclass
class Removals:
    removed: list[str] = field(default_factory=list)
    deferred: list[tuple[str, str]] = field(default_factory=list)
    held: list[tuple[str, int | None]] = field(default_factory=list)
    blocked: dict[str, Any] | None = None


@dataclass
class Plan:
    hash: str
    actions: list[Action] = field(default_factory=list)
    teams: dict[str, TeamStatus] = field(default_factory=dict)
    removals: Removals = field(default_factory=Removals)
    idp: str = "ok"
    desired: int = 0
    managed: int = 0
    stop: str = ""
    detail: str = ""
    partial: bool = False

    def team_actions(self, team: str) -> list[Action]:
        return [a for a in self.actions if a.team == team]


def subset_diff(want: Any, have: Any, where: str = "") -> list[str]:
    """The paths where `want` is not contained in `have`."""
    if isinstance(want, dict):
        if not isinstance(have, dict):
            return [where or "."]
        out: list[str] = []
        for key, value in want.items():
            out += subset_diff(value, have.get(key, MISSING), f"{where}.{key}")
        return out
    if isinstance(want, list):
        if not isinstance(have, list) or len(want) != len(have):
            return [where or "."]
        out = []
        for i, (w, h) in enumerate(zip(want, have, strict=True)):
            out += subset_diff(w, h, f"{where}[{i}]")
        return out
    return [] if want == have else [where or "."]


def object_diff(want: dict[str, Any], have: dict[str, Any]) -> list[str]:
    """Differences in labels, annotations and every desired top-level field but metadata."""
    meta_want = want.get("metadata") or {}
    meta_have = have.get("metadata") or {}
    out: list[str] = []
    for key in ("labels", "annotations"):
        if key in meta_want:
            out += subset_diff(meta_want[key], meta_have.get(key) or {}, f"metadata.{key}")
    for key, value in want.items():
        if key not in ("apiVersion", "kind", "metadata"):
            out += subset_diff(value, have.get(key, MISSING), key)
    return out


def _conditions_true(obj: dict[str, Any], *types: str) -> bool:
    conditions = {c.get("type"): c.get("status") for c in (obj.get("status") or {}).get("conditions") or []}
    return all(conditions.get(t) == "True" for t in types)


def _project_type(project: dict[str, Any]) -> tuple[str, str]:
    t = (project.get("spec") or {}).get("type") or {}
    return str(t.get("kind", "")), str(t.get("name", ""))


class _Planner:
    def __init__(
        self, teams: list[Team], reference: Reference, cluster: ClusterState, idp: IdpState, cfg: Config, hash_: str, approval: str
    ) -> None:
        self.teams = teams
        self.reference = reference
        self.cluster = cluster
        self.idp = idp
        self.cfg = cfg
        self.approval = approval
        self.plan = Plan(hash_, idp="ok" if idp.available else "unavailable", desired=len(teams), partial=not cluster.complete)

    def add(self, verb: str, obj: dict[str, Any], team: Team | str, reason: str = "", clear: list[str] | None = None) -> None:
        meta = obj["metadata"]
        name = team.name if isinstance(team, Team) else team
        self.plan.actions.append(Action(verb, str(obj["kind"]), str(meta["name"]), name, meta.get("namespace"), obj, reason, clear or []))

    def converge(self, team: Team, want: dict[str, Any], have: dict[str, Any] | None) -> None:
        if have is None:
            self.add("create", want, team)
            return
        diffs = object_diff(want, have)
        if diffs:
            self.add("change", want, team, ", ".join(diffs))

    def team(self, team: Team) -> None:
        cfg = self.cfg
        ns_name = cfg.team_namespace(team.name)
        status = TeamStatus("progressing", ns_name)
        self.plan.teams[team.name] = status
        ns_obj = self.cluster.namespaces.get(ns_name)
        before = len(self.plan.actions)
        mismatched: list[str] = []
        bindings_ready = True

        if is_terminating(ns_obj):
            status.state = "terminating"
        else:
            want_ns = desired.namespace(team, cfg)
            if ns_obj is None:
                self.add("create", want_ns, team)
            elif not is_managed(ns_obj):
                self.add("adopt", want_ns, team, "the namespace carries no ownership mark")
            else:
                self.converge(team, want_ns, ns_obj)
            contents = self.cluster.contents.get(ns_name) if ns_obj is not None else TeamNamespace()
            if contents is None:
                contents = TeamNamespace()
            mismatched, bindings_ready = self.scaffolding(team, contents, fresh=ns_obj is None, status=status)

        self.converge(team, desired.access_binding(team, cfg), self.cluster.access_bindings.get(ns_name))
        if self.idp.available:
            self.group(team, status)

        if status.state != "terminating":
            if mismatched:
                status.state = "project-type-mismatch"
                status.errors += [f"project {p} does not use ClusterProjectType {cfg.project_type}; it is left alone" for p in mismatched]
            elif len(self.plan.actions) == before and bindings_ready and not status.errors:
                status.state = "ready"

    def scaffolding(self, team: Team, contents: TeamNamespace, fresh: bool, status: TeamStatus) -> tuple[list[str], bool]:
        cfg = self.cfg

        def known(kind: str) -> bool:
            if fresh or contents.known(kind):
                return True
            status.errors.append(f"cannot list {kind}; it is reconciled once the list succeeds")
            return False

        if known("ResourceQuota"):
            self.converge(team, desired.objects_quota(team, cfg), contents.of("ResourceQuota").get("team-objects"))
        if known("Environment"):
            for want_env in desired.environments(team, cfg, self.reference):
                self.converge(team, want_env, contents.of("Environment").get(want_env["metadata"]["name"]))
        if known("DeploymentPipeline"):
            self.converge(team, desired.pipeline(team, cfg, self.reference), contents.of("DeploymentPipeline").get(cfg.reference_pipeline))

        mismatched: list[str] = []
        ready = True
        if not known("Project"):
            return mismatched, False
        observed_projects = {n: p for n, p in contents.of("Project").items() if not is_terminating(p)}
        want_project = desired.project(team, cfg)
        team_project = observed_projects.get(team.name)
        projects: dict[str, dict[str, Any]] = dict(observed_projects)
        if team_project is None:
            self.add("create", want_project, team)
            projects[team.name] = want_project
        elif _project_type(team_project) != ("ClusterProjectType", cfg.project_type):
            mismatched.append(team.name)
        else:
            self.converge(team, want_project, team_project)
        if not known("ProjectReleaseBinding"):
            return mismatched, False

        bindings = contents.of("ProjectReleaseBinding")
        for project_name in sorted(projects):
            project = projects[project_name]
            if _project_type(project) != ("ClusterProjectType", cfg.project_type):
                if project_name not in mismatched:
                    mismatched.append(project_name)
                continue
            status.projects.append(project_name)
            latest = ((project.get("status") or {}).get("latestRelease") or {}).get("name")
            for env in self.reference.environment_names:
                existing = sorted(
                    (
                        b
                        for b in bindings.values()
                        if (b.get("spec") or {}).get("owner", {}).get("projectName") == project_name
                        and (b.get("spec") or {}).get("environment") == env
                    ),
                    key=lambda b: str(b["metadata"]["name"]),
                )
                have = existing[0] if existing else None
                name = str(have["metadata"]["name"]) if have else f"{project_name}-{env}"
                want = desired.binding(team, cfg, project_name, env, name, latest)
                if have is None:
                    self.add("create", want, team)
                    ready = False
                    continue
                self.binding(team, want, have)
                if project_name == team.name and (b_ns := (have.get("status") or {}).get("namespace")):
                    status.cells[env] = str(b_ns)
                if not _conditions_true(have, "Ready", "ResourcesReady"):
                    ready = False
        return mismatched, ready

    def binding(self, team: Team, want: dict[str, Any], have: dict[str, Any]) -> None:
        configs = dict(want["spec"]["environmentConfigs"])
        observed = (have.get("spec") or {}).get("environmentConfigs") or {}
        shell = {**want, "spec": {k: v for k, v in want["spec"].items() if k != "environmentConfigs"}}
        diffs = object_diff(shell, have)
        foreign = sorted(set(observed) - set(configs))
        changed = sorted(k for k in configs if observed.get(k, MISSING) != configs[k])
        diffs += [f"spec.environmentConfigs.{k}" for k in changed]
        diffs += [f"spec.environmentConfigs.{k} (foreign key)" for k in foreign]
        if diffs:
            self.add("change", want, team, ", ".join(diffs), foreign)

    def group(self, team: Team, status: TeamStatus) -> None:
        name = self.cfg.team_namespace(team.name)
        description = desired.group_description(team)
        ids = sorted({uid for u in team.members if (uid := self.idp.users.get(u))})
        status.missing_members = sorted(u for u in team.members if not self.idp.users.get(u))
        group = self.idp.groups.get(name)
        if group is None:
            self.plan.actions.append(Action("create", "Group", name, team.name, description=description, add=ids))
            return
        if not is_managed_group(group, self.cfg):
            reason = "the group carries no ownership marker"
            self.plan.actions.append(Action("adopt", "Group", name, team.name, group=group, description=description, reason=reason))
        elif group.description != description:
            self.plan.actions.append(Action("change", "Group", name, team.name, group=group, description=description, reason="description"))
        add = sorted(set(ids) - group.members)
        remove = sorted(group.members - set(ids))
        if add or remove:
            members = Action("change", "GroupMembers", name, team.name, group=group, add=add, remove=remove, reason="members")
            self.plan.actions.append(members)

    def orphans(self) -> None:
        cfg = self.cfg
        wanted = {t.name for t in self.teams}
        names: set[str] = set()
        for ns_name, ns in self.cluster.namespaces.items():
            if is_managed(ns):
                names.add(cfg.team_of(ns_name))
        for carb_name, carb in self.cluster.access_bindings.items():
            if is_managed(carb):
                names.add(cfg.team_of(carb_name))
        if self.idp.available:
            for group in self.idp.groups.values():
                if is_managed_group(group, cfg):
                    names.add(cfg.team_of(group.name))
        orphans = sorted(names - wanted)
        removals = self.plan.removals
        removing = [o for o in orphans if is_terminating(self.cluster.namespaces.get(cfg.team_namespace(o)))]
        candidates = [o for o in orphans if o not in removing]
        for name in removing:
            self.plan.teams[name] = TeamStatus("removing", cfg.team_namespace(name))
            self.remove(name, namespace=False)

        if not candidates:
            return
        if not self.cluster.complete:
            self.defer(candidates, "observation-incomplete")
            return
        if not self.idp.available:
            self.defer(candidates, "idp-unavailable")
            return
        if len(candidates) > cfg.mass_removal_threshold and self.approval != self.plan.hash:
            removals.blocked = {"reason": "mass-delete", "teams": candidates, "hash": self.plan.hash}
            for name in candidates:
                self.plan.teams[name] = TeamStatus("blocked", cfg.team_namespace(name), reason="mass-delete")
            return
        eligible = []
        for name in candidates:
            contents = self.cluster.contents.get(cfg.team_namespace(name))
            count = contents.components if contents is not None else 0
            if count is None or count > 0:
                removals.held.append((name, count))
                reason = "components cannot be counted" if count is None else f"{count} component{'s' if count != 1 else ''}"
                self.plan.teams[name] = TeamStatus("held", cfg.team_namespace(name), reason=reason)
            else:
                eligible.append(name)
        for name in eligible[: cfg.max_removals_per_pass]:
            removals.removed.append(name)
            self.plan.teams[name] = TeamStatus("removing", cfg.team_namespace(name))
            self.remove(name, namespace=True)
        self.defer(eligible[cfg.max_removals_per_pass :], "rate-limit")

    def defer(self, names: list[str], reason: str) -> None:
        for name in names:
            self.plan.removals.deferred.append((name, reason))
            self.plan.teams[name] = TeamStatus("deferred", self.cfg.team_namespace(name), reason=reason)

    def remove(self, team: str, namespace: bool) -> None:
        """Access ends first, then the group, then the namespace (OpenChoreo's finalizers remove
        the cells)."""
        cfg = self.cfg
        name = cfg.team_namespace(team)
        carb = self.cluster.access_bindings.get(name)
        if carb is not None and is_managed(carb):
            self.plan.actions.append(Action("remove", "ClusterAuthzRoleBinding", name, team, obj=carb))
        group = self.idp.groups.get(name) if self.idp.available else None
        if group is not None and is_managed_group(group, cfg):
            self.plan.actions.append(Action("remove", "Group", name, team, group=group))
        ns = self.cluster.namespaces.get(name)
        if namespace and ns is not None and is_managed(ns) and not is_terminating(ns):
            self.plan.actions.append(Action("remove", "Namespace", name, team, obj=ns))


def make_plan(
    teams: list[Team],
    reference: Reference,
    cluster: ClusterState,
    idp: IdpState,
    cfg: Config,
    snapshot_hash: str,
    approval: str = "",
) -> Plan:
    planner = _Planner(teams, reference, cluster, idp, cfg, snapshot_hash, approval)
    for team in sorted(teams, key=lambda t: t.name):
        planner.team(team)
    planner.orphans()
    plan = planner.plan
    plan.managed = len({cfg.team_of(n) for n, ns in cluster.namespaces.items() if is_managed(ns)})
    return plan


def stopped(reason: str, detail: str, snapshot_hash: str = "") -> Plan:
    return Plan(snapshot_hash, stop=reason, detail=detail, idp="unknown")


# --- text -----------------------------------------------------------------------------------

SYMBOL = {"create": "+", "adopt": "+", "change": "!", "remove": "-"}


def render_text(plan: Plan, published: bool = True) -> str:
    """The plan in osp's symbols: + create, ! change, - remove, = deferral, hold or block.

    `published` says whether the planned snapshot is the one published: only that one can be
    approved, so a blocked plan of an unpublished snapshot says to publish it first."""
    lines = [f"snapshot {plan.hash or '(none)'}"]
    if plan.stop:
        lines.append(f"= stopped: {plan.stop}: {plan.detail}")
        return "\n".join(lines) + "\n"
    teams = sorted({a.team for a in plan.actions} | set(plan.teams))
    for team in teams:
        actions = plan.team_actions(team)
        status = plan.teams.get(team)
        if status and status.state in ("deferred", "held", "blocked"):
            lines.append(f"= team {team}: {status.state} ({status.reason})")
            continue
        if not actions:
            continue
        verbs = {a.verb for a in actions}
        if "remove" in verbs:
            symbol = "-"
        elif any(a.verb == "create" and a.kind == "Namespace" for a in actions):
            symbol = "+"
        else:
            symbol = "!"
        lines.append(f"{symbol} team {team}")
        for a in actions:
            detail = f" ({a.reason})" if a.reason else ""
            if a.kind == "GroupMembers":
                detail = f" (add {len(a.add)}, remove {len(a.remove)})"
            lines.append(f"    {SYMBOL[a.verb]} {a.kind} {a.ref}{detail}")
    for team, status in sorted(plan.teams.items()):
        if status.missing_members:
            lines.append(f"= team {team}: missing members {', '.join(status.missing_members)}")
    if plan.idp == "unavailable":
        lines.append("= ThunderID is unavailable: no group change and no removal in this pass")
    if plan.removals.blocked and published:
        lines.append(f"= removals blocked (mass-delete): approve with `just approve-team-removal {plan.hash}`")
    elif plan.removals.blocked:
        lines.append(
            "= removals blocked (mass-delete): this snapshot is not published yet; publish it with `just apply-teams`, "
            f"then approve it with `just approve-team-removal {plan.hash}`"
        )
    if len(lines) == 1:
        lines.append("no changes")
    return "\n".join(lines) + "\n"
