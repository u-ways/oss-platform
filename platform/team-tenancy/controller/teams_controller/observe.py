"""One read of the cluster and of ThunderID for a pass ("One pass", steps 2-4 of the design).

The cluster read lists every team-* namespace, and for each managed or desired one its
environments, pipelines, projects, bindings, quotas and Component count, plus the team-* access
bindings. A failed namespaced list makes the observation incomplete (removals are skipped); a
failed namespace or access-binding list raises ClusterUnavailable. Any ThunderID failure makes the
IdP state unavailable: no IdP write and no removal in that pass, and an unreadable group list is
never read as an empty one.

Observations serialise to JSON (to_dict/from_dict), so `plan --observation FILE` can replay a
recorded one offline.
"""

from __future__ import annotations

from collections.abc import Iterable
from dataclasses import dataclass, field
from typing import Any

from . import GROUP_MARKER
from .config import Config
from .desired import Reference, pipeline_environments
from .idp import Group, Idp, IdpError, IdpUnavailable
from .kube import Kube, KubeError, NotFound, path

NAMESPACED_KINDS = ("Environment", "DeploymentPipeline", "Project", "ProjectReleaseBinding", "ResourceQuota")


class ClusterUnavailable(Exception):
    pass


class ReferenceMissing(Exception):
    pass


@dataclass
class TeamNamespace:
    """What one team namespace holds. None for a kind means its list failed."""

    objects: dict[str, dict[str, dict[str, Any]] | None] = field(default_factory=dict)
    components: int | None = 0

    def of(self, kind: str) -> dict[str, dict[str, Any]]:
        return self.objects.get(kind) or {}

    def known(self, kind: str) -> bool:
        return self.objects.get(kind) is not None


@dataclass
class ClusterState:
    namespaces: dict[str, dict[str, Any]]
    contents: dict[str, TeamNamespace]
    access_bindings: dict[str, dict[str, Any]]
    errors: list[str] = field(default_factory=list)

    @property
    def complete(self) -> bool:
        return not self.errors


@dataclass
class IdpState:
    available: bool
    groups: dict[str, Group] = field(default_factory=dict)  # by name: managed groups and same-named ones
    users: dict[str, str | None] = field(default_factory=dict)  # username -> id (None: does not exist)
    error: str = ""


def is_terminating(obj: dict[str, Any] | None) -> bool:
    if not obj:
        return False
    return bool((obj.get("metadata") or {}).get("deletionTimestamp")) or (obj.get("status") or {}).get("phase") == "Terminating"


def read_reference(kube: Kube, cfg: Config) -> Reference:
    try:
        pipe = kube.get(path("DeploymentPipeline", cfg.reference_namespace, cfg.reference_pipeline))
        envs = {e["metadata"]["name"]: e for e in kube.list(path("Environment", cfg.reference_namespace))}
    except NotFound:
        raise ReferenceMissing(f"DeploymentPipeline {cfg.reference_namespace}/{cfg.reference_pipeline} does not exist") from None
    except KubeError as err:
        raise ReferenceMissing(f"cannot read the reference objects in {cfg.reference_namespace}: {err}") from None
    names = pipeline_environments(pipe)
    missing = [n for n in names if n not in envs]
    if not names or missing:
        what = ", ".join(missing) if missing else "no environment"
        where = f"{cfg.reference_namespace}/{cfg.reference_pipeline}"
        raise ReferenceMissing(f"DeploymentPipeline {where} names {what} missing from {cfg.reference_namespace}")
    return Reference(pipe, [envs[n] for n in names])


def _by_name(items: Iterable[dict[str, Any]]) -> dict[str, dict[str, Any]]:
    return {str(i["metadata"]["name"]): i for i in items}


def read_cluster(kube: Kube, cfg: Config, desired: Iterable[str]) -> ClusterState:
    """Read every team-* namespace and access binding, and the contents of the managed or desired
    namespaces among them."""
    try:
        namespaces = {n: o for n, o in _by_name(kube.list(path("Namespace"))).items() if n.startswith(cfg.namespace_prefix)}
        access = {n: o for n, o in _by_name(kube.list(path("ClusterAuthzRoleBinding"))).items() if n.startswith(cfg.namespace_prefix)}
    except KubeError as err:
        raise ClusterUnavailable(str(err)) from None
    state = ClusterState(namespaces, {}, access)
    wanted = {cfg.team_namespace(t) for t in desired}
    for name, ns in sorted(namespaces.items()):
        if name not in wanted and not is_managed(ns):
            continue
        contents = TeamNamespace()
        for kind in NAMESPACED_KINDS:
            try:
                contents.objects[kind] = _by_name(kube.list(path(kind, name)))
            except KubeError as err:
                contents.objects[kind] = None
                state.errors.append(f"list {kind} in {name}: {err}")
        try:
            contents.components = len(kube.list(path("Component", name)))
        except KubeError as err:
            contents.components = None
            state.errors.append(f"count Components in {name}: {err}")
        state.contents[name] = contents
    return state


def is_managed(obj: dict[str, Any]) -> bool:
    """Either ownership mark is enough, so an orphan whose label was stripped is still ours."""
    meta = obj.get("metadata") or {}
    labels = meta.get("labels") or {}
    annotations = meta.get("annotations") or {}
    return labels.get("app.kubernetes.io/managed-by") == "oss-platform-teams" or "oss-platform.dev/team" in annotations


def is_managed_group(group: Group, cfg: Config) -> bool:
    return group.name.startswith(cfg.namespace_prefix) and group.description.startswith(GROUP_MARKER)


def read_idp(idp: Idp, cfg: Config, desired_names: Iterable[str], usernames: Iterable[str]) -> IdpState:
    """Managed groups and groups named like a desired team, their user members, and the ids of
    every listed member."""
    wanted = {cfg.team_namespace(n) for n in desired_names}
    try:
        groups: dict[str, Group] = {}
        for group in idp.list_groups():
            if group.name in wanted or is_managed_group(group, cfg):
                group.members = idp.member_ids(group.id)
                groups[group.name] = group
        users = {u: idp.find_user(u) for u in sorted(set(usernames))}
    except (IdpUnavailable, IdpError) as err:
        return IdpState(False, error=str(err))
    return IdpState(True, groups, users)


# --- recorded observations (plan --observation FILE) ------------------------------------------


def cluster_to_dict(state: ClusterState) -> dict[str, Any]:
    return {
        "namespaces": state.namespaces,
        "contents": {n: {"objects": c.objects, "components": c.components} for n, c in state.contents.items()},
        "accessBindings": state.access_bindings,
        "errors": state.errors,
    }


def cluster_from_dict(raw: dict[str, Any]) -> ClusterState:
    contents = {}
    for name, c in (raw.get("contents") or {}).items():
        objects = {kind: c.get("objects", {}).get(kind, {}) for kind in NAMESPACED_KINDS}
        contents[name] = TeamNamespace(objects, c.get("components", 0))
    return ClusterState(raw.get("namespaces") or {}, contents, raw.get("accessBindings") or {}, list(raw.get("errors") or []))


def idp_to_dict(state: IdpState) -> dict[str, Any]:
    return {
        "available": state.available,
        "error": state.error,
        "groups": {
            n: {"id": g.id, "name": g.name, "description": g.description, "ouId": g.ou_id, "members": sorted(g.members)}
            for n, g in state.groups.items()
        },
        "users": state.users,
    }


def idp_from_dict(raw: dict[str, Any]) -> IdpState:
    groups = {
        n: Group(g["id"], g["name"], g.get("description", ""), g.get("ouId", ""), set(g.get("members") or []))
        for n, g in (raw.get("groups") or {}).items()
    }
    return IdpState(bool(raw.get("available", True)), groups, dict(raw.get("users") or {}), str(raw.get("error", "")))
