"""Server-side evidence for the Teams API. Reuse the controller's observation and planning code.

Kubernetes and identity data stay here. The workstation receives the source identifiers, a
redacted pass summary and enough live evidence to bind a request and prove its result.
"""

from __future__ import annotations

import json
import re
import sys
import time
from concurrent.futures import ThreadPoolExecutor
from dataclasses import dataclass, field
from datetime import UTC, datetime
from typing import Any
from urllib.parse import urlencode

import ttlib
from teams_controller import APPROVAL_ANNOTATION, MANAGED_BY_LABEL, TEAM_LABEL, desired, source
from teams_controller.config import Config
from teams_controller.idp import IdpError, IdpUnavailable
from teams_controller.kube import KINDS, Kube, path
from teams_controller.model import NAME_RE, Team, canonical_json, sha256
from teams_controller.observe import NAMESPACED_KINDS, ClusterState, IdpState, TeamNamespace, is_terminating, read_cluster, read_reference
from teams_controller.plan import Plan, make_plan, object_diff

CFG = Config()
DEMO = "demo-orbit"
SEEDED = frozenset({"payments", "platform", "catalogue"})
SESSION = "oss-platform.dev/team-lab-session"
DECLARATION = ttlib.ROOT / "platform" / "team-tenancy" / f"{DEMO}.yaml"
ADR = ttlib.ROOT / "docs" / "adr" / "017-limit-team-publication-to-one-reviewed-lab-rehearsal.md"
ENVIRONMENTS = {"development", "staging", "production"}
Doc = dict[str, Any]


class Refused(Exception):
    """An actionable message safe for both clients. Never pass through provider error bodies."""


def lab_accepted() -> bool:
    if not ADR.is_file() or ADR.resolve() != ADR:
        return False
    rows = [line for line in ADR.read_text(encoding="utf-8").splitlines() if line.startswith("|")]
    return len(rows) >= 3 and rows[0].startswith("| Status |") and rows[2].startswith("| Accepted |")


def _resource(kind: str) -> str:
    plural, prefix, _ = KINDS[kind]
    return plural + (".openchoreo.dev" if prefix.startswith("/apis/") else "")


class _Reads(Kube):
    """Serve the controller's reads from a single paginated kubectl inventory.

    The team objects cost one list per kind regardless of team count. Read each kind
    without a label selector so a name collision or stripped label cannot be missed.
    """

    def __init__(self) -> None:
        kinds = ("Namespace", "ClusterAuthzRoleBinding", *NAMESPACED_KINDS, "Component")
        result = ttlib.kjson("get", ",".join(map(_resource, kinds)), "-A")
        if not isinstance(result.get("items"), list) or (result.get("metadata") or {}).get("continue"):
            raise Refused("Kubernetes returned an incomplete inventory. Run just verify-teams.")
        self.objects: dict[str, dict[str, Doc]] = {}
        for item in result["items"]:
            meta = item["metadata"]
            key = path(item["kind"], meta.get("namespace"))
            self.objects.setdefault(key, {})[meta["name"]] = item
        self.namespaces = self.objects[path("Namespace")]

    def list(self, url_path: str, label_selector: str | None = None, limit: int = 500) -> list[Doc]:
        return list(self.objects.get(url_path, {}).values())

    def get(self, url_path: str) -> Doc:
        prefix, name = url_path.rsplit("/", 1)
        return self.objects[prefix][name]


# The team controller inventories its own namespaced kinds. OpenChoreo adds a
# ProjectRelease and one RenderedRelease per binding. The cell type supplies the rest.
CONTROL = set(map(_resource, NAMESPACED_KINDS))
RELEASES = {"projectreleases.openchoreo.dev", "renderedreleases.openchoreo.dev"}
GUARDS = {"resourcequotas", "limitranges", "networkpolicies.networking.k8s.io"}


def _resources() -> set[str]:
    # Discover the kinds the namespace controller can remove, once per inspection.
    # Metrics are read-only and Events are transient, including our own controller Events.
    result = ttlib.kubectl("api-resources", "--namespaced", "--verbs=list,delete", "-o", "name")
    kinds = set(result.stdout.split())
    required = CONTROL | RELEASES | GUARDS | {"configmaps", "serviceaccounts", "secrets", "pods", "components.openchoreo.dev"}
    if not required <= kinds:
        raise Refused("Incomplete Kubernetes resource discovery. Run just verify-teams before deleting.")
    return kinds - {"events", "events.events.k8s.io"}


def _scaffold(kinds: set[str], name: str, contents: TeamNamespace, cells: dict[str, str]) -> str:
    """Return the identity of the remaining scaffold, or no digest if anything else exists."""
    ns = CFG.team_namespace(name)
    project = contents.of("Project")[name]
    latest = project.get("status", {}).get("latestRelease", {}).get("name")
    bindings = {b["spec"]["environment"]: b["metadata"]["uid"] for b in contents.of("ProjectReleaseBinding").values()}

    def inspect(target: str) -> dict[str, list[Any]]:
        known = RELEASES if target == ns else GUARDS
        other = kinds - known - (CONTROL if target == ns else set())
        # The server's Table response shows Secret names and counts, never values.
        # No JSON or custom columns here: either would request full Secret objects.
        table = ttlib.kubectl("get", ",".join(sorted(other)), "-n", target, "--server-print", "--show-kind", "--no-headers")
        names = sorted(line.split()[0] for line in table.stdout.splitlines() if line.strip())
        if names != ["configmap/kube-root-ca.crt", "serviceaccount/default"]:
            return {}
        result = ttlib.kjson("get", ",".join(sorted(known)), "-n", target)
        if not isinstance(result.get("items"), list) or (result.get("metadata") or {}).get("continue"):
            raise Refused("Incomplete team resource list. Refresh before deleting.")
        expected = (
            {"ProjectRelease", *cells} if target == ns else
            {"ResourceQuota/team-quota", "LimitRange/team-limits", "NetworkPolicy/deny-ingress-by-default",
             "NetworkPolicy/allow-prometheus-scrape"}
        )
        fields = {}
        for obj in result["items"]:
            kind, meta = obj["kind"], obj["metadata"]
            if meta.get("namespace") != target or not meta.get("uid") or is_terminating(obj):
                return {}
            if target == ns:
                spec = obj["spec"]
                if spec.get("owner") != {"projectName": name}:
                    return {}
                if kind == "ProjectRelease" and meta["name"] == latest:
                    key = kind
                elif kind == "RenderedRelease":
                    key = spec["environmentName"]
                    refs = meta.get("ownerReferences") or []
                    if not any(r.get("controller") and r.get("kind") == "ProjectReleaseBinding"
                               and r.get("uid") == bindings.get(key) for r in refs):
                        return {}
                else:
                    return {}
            else:
                key = f"{kind}/{meta['name']}"
                labels = meta.get("labels") or {}
                env = labels.get("openchoreo.dev/environment", "")
                if (
                    cells.get(env) != target or labels.get("openchoreo.dev/namespace") != ns or labels.get("openchoreo.dev/project") != name
                    or labels.get("openchoreo.dev/project-uid") != project["metadata"]["uid"]
                    or labels.get("openchoreo.dev/environment-uid") != contents.of("Environment")[env]["metadata"]["uid"]
                ):
                    return {}
            if key not in expected:
                return {}
            expected.remove(key)
            fields[key] = [meta["uid"], meta.get("labels"), meta.get("annotations"), obj.get("spec")]
        return {} if expected else fields

    # Only the control namespace and its three verified cells. Bound the work per team.
    with ThreadPoolExecutor(max_workers=4) as pool:
        observed = list(pool.map(inspect, [ns, *sorted(cells.values())]))
    return sha256(canonical_json(observed)) if all(observed) else ""


def _groups(teams: list[Team]) -> tuple[IdpState, dict[str, list[str]]]:
    # The controller normally omits undeclared, unmanaged groups. A create must see those too.
    client = ttlib.idp_client()
    state = IdpState(True)
    nested: dict[str, list[str]] = {}
    for group in client.list_groups():
        if group.name.startswith(CFG.namespace_prefix):
            if group.name in state.groups or not group.id:
                raise Refused("ThunderID group identities are ambiguous. Check the groups before continuing.")
            members = client.group_members(group.id)
            group.members = {m["id"] for m in members if m.get("type") == "user"}
            nested[group.name] = sorted(m["id"] for m in members if m.get("type") != "user")
            state.groups[group.name] = group
    state.users = {user: client.find_user(user) for user in sorted({member for team in teams for member in team.members})}
    return state, nested


def _openchoreo() -> set[str]:
    token = ttlib.automation_token()
    names: set[str] = set()
    cursors: set[str] = set()
    url = "/api/v1/namespaces"
    while True:
        page = ttlib.api_get(url, token)
        if not isinstance(page.get("items"), list):
            raise Refused("OpenChoreo returned an incomplete namespace list. Run just verify-teams.")
        names.update(item["metadata"]["name"] for item in page["items"])
        cursor = (page.get("pagination") or {}).get("nextCursor")
        if not cursor:
            return names
        if cursor in cursors:
            raise Refused("OpenChoreo repeated a namespace page. Check the API before continuing.")
        cursors.add(cursor)
        url = "/api/v1/namespaces?" + urlencode({"cursor": cursor})


def _controller(doc: Doc) -> Doc:
    last = doc["pass"]
    finished = datetime.strptime(last["finishedAt"], "%Y-%m-%dT%H:%M:%SZ").replace(tzinfo=UTC).timestamp()
    allowed = {"ready", "progressing", "terminating", "removing", "held", "deferred", "blocked", "project-type-mismatch"}
    states = {}
    for name, entry in doc["teams"].items():
        state = entry["state"].partition(":")[0]
        states[name] = state if state in allowed and not entry.get("errors") else "error"
    outcome = last["outcome"].partition(":")[0]
    digest = doc["source"]["hash"]
    return {
        "hash": digest if re.fullmatch("[0-9a-f]{64}", digest) else "",
        "finishedAt": finished,
        "outcome": outcome if outcome in {"converged", "applied", "partial", "stopped"} else "unknown",
        "idp": "ok" if doc["idp"] == "ok" else "unavailable",
        "teams": states,
    }


@dataclass
class Inventory:
    cm: Doc
    snapshot: source.Snapshot
    controller: Doc
    namespaces: dict[str, Doc]
    cluster: ClusterState
    idp: IdpState
    reference: desired.Reference
    openchoreo: set[str]
    observed_at: float
    occupied: set[str] = field(default_factory=set)
    nested: dict[str, list[str]] = field(default_factory=dict)
    scaffold: dict[str, str] = field(default_factory=dict)

    def plan(self, snapshot: source.Snapshot) -> Plan:
        return make_plan(snapshot.teams, self.reference, self.cluster, self.idp, CFG, snapshot.hash, snapshot.approval)

    def report(self) -> Doc:
        if not self.cluster.complete or not self.idp.available:
            raise Refused("Kubernetes or ThunderID inventory is incomplete. Run just verify-teams.")
        meta = self.cm["metadata"]
        annotations = meta["annotations"]
        session = annotations.get(SESSION, "")
        if SESSION in annotations and not re.fullmatch("[0-9a-f]{64}", session):
            raise Refused("The published lab session is invalid. Inspect teams-source before continuing.")
        target = self.namespaces["kube-system"]["metadata"]["uid"]
        if not target or not meta["uid"] or not meta["resourceVersion"] or is_terminating(self.cm):
            raise Refused("Cannot establish the cluster and source identity. Inspect teams-source before continuing.")
        plan = self.plan(self.snapshot)
        declared = {t.name: t for t in self.snapshot.teams}
        occupied = self.cluster.namespaces.keys() | self.cluster.access_bindings.keys() | self.idp.groups.keys() | self.openchoreo
        # A leftover cell is evidence of incomplete cleanup even after the control namespace goes.
        for item in self.namespaces.values():
            labels = item["metadata"].get("labels") or {}
            occupied.add(labels.get("openchoreo.dev/namespace", ""))
            if TEAM_LABEL in labels:
                occupied.add(CFG.team_namespace(labels[TEAM_LABEL]))
        names = set(declared) | {CFG.team_of(n) for n in occupied if n.startswith(CFG.namespace_prefix)}
        return {
            "target": target,
            "sourceUid": meta["uid"],
            "version": meta["resourceVersion"],
            "hash": self.snapshot.hash,
            "approval": APPROVAL_ANNOTATION in annotations,
            "session": session,
            "observedAt": self.observed_at,
            "controller": self.controller,
            "namespaces": sorted(self.namespaces),
            "teams": {name: self._team(name, declared.get(name), plan) for name in sorted(names) if NAME_RE.fullmatch(name)},
        }

    def _team(self, name: str, team: Team | None, plan: Plan) -> Doc:
        ns = CFG.team_namespace(name)
        namespace = self.cluster.namespaces.get(ns, {})
        access = self.cluster.access_bindings.get(ns, {})
        group = self.idp.groups.get(ns)
        contents = self.cluster.contents.get(ns, TeamNamespace())
        project = contents.of("Project").get(name, {})
        status = plan.teams.get(name)
        cells = status.cells if status else {}
        labels = namespace.get("metadata", {}).get("labels") or {}
        core = bool(
            team and group and group.id and group.description == desired.group_description(team)
            and all(obj.get("metadata", {}).get("uid") for obj in (namespace, project, access))
            and not object_diff(desired.namespace(team, CFG), namespace)
            and not object_diff(desired.project(team, CFG), project)
            and not object_diff(desired.access_binding(team, CFG), access)
            and not any(is_terminating(obj) for obj in (namespace, project, access))
        )
        ready = bool(
            core and status and status.state == "ready" and ns in self.openchoreo
            and self._cells_ready(name, contents, cells)
        )
        objects = {"namespace": namespace, "access": access}
        for kind, items in contents.objects.items():
            for key, obj in (items or {}).items():
                objects[f"{kind}/{key}"] = obj
        objects.update({f"cell/{env}": self.namespaces.get(cell, {}) for env, cell in cells.items()})
        ids = {key: obj.get("metadata", {}).get("uid") for key, obj in objects.items()}
        ids["group"] = group.id if group else None
        identity = sha256(canonical_json(ids)) if ready and all(ids.values()) else ""
        phase, reason = self._phase(name, team, plan, bool(identity))
        fingerprint = {
            key: [obj.get("metadata", {}).get("labels"), obj.get("metadata", {}).get("annotations"), obj.get("spec")]
            for key, obj in objects.items()
        }
        if group:
            fingerprint["group"] = [group.description, sorted(group.members), self.nested.get(ns, [])]
        if ns in self.scaffold:
            fingerprint["scaffold"] = [self.scaffold[ns]]
        refusal = self._delete_reason(name, phase, contents, objects, identity, set(cells.values()))
        return {
            "published": team is not None,
            "namespaceUid": ids["namespace"] or "",
            "labels": {k: labels[k] for k in (TEAM_LABEL, MANAGED_BY_LABEL) if k in labels},
            "identity": identity,
            "fingerprint": sha256(canonical_json([ids, fingerprint])),
            "phase": phase,
            "reason": reason,
            "coreReady": core,
            "cells": cells,
            "deletable": not refusal,
            "deleteReason": refusal,
            "openchoreo": ns in self.openchoreo,
            "access": bool(access),
            "group": group is not None,
            "terminating": is_terminating(namespace),
        }

    def _cells_ready(self, team: str, contents: TeamNamespace, cells: dict[str, str]) -> bool:
        if set(cells) != ENVIRONMENTS or len(set(cells.values())) != len(ENVIRONMENTS):
            return False
        seen = set()
        for binding in contents.of("ProjectReleaseBinding").values():
            spec = binding["spec"]
            if spec["owner"]["projectName"] != team:
                continue
            env = spec["environment"]
            status = binding.get("status") or {}
            generation = binding["metadata"].get("generation")
            conditions = {c["type"]: c["status"] for c in status.get("conditions") or [] if c.get("observedGeneration") == generation}
            if env in seen or env not in cells or status.get("namespace") != cells[env] or is_terminating(binding):
                return False
            if any(conditions.get(key) != "True" for key in ("Ready", "ResourcesReady")):
                return False
            ns = self.namespaces.get(cells[env], {})
            labels = ns.get("metadata", {}).get("labels") or {}
            if (
                is_terminating(ns) or labels.get("openchoreo.dev/namespace") != CFG.team_namespace(team)
                or labels.get("openchoreo.dev/project") != team or labels.get("openchoreo.dev/environment") != env
                or labels.get(TEAM_LABEL) != team
            ):
                return False
            seen.add(env)
        return seen == ENVIRONMENTS

    def _phase(self, name: str, team: Team | None, plan: Plan, ready: bool) -> tuple[str, str]:
        report = self.controller
        state = report["teams"].get(name)
        observed = plan.teams.get(name)
        if not 0 <= self.observed_at - report["finishedAt"] <= 30:
            return "Failed", "No recent controller pass. Check just show-team-status."
        for status in (state, observed.state if observed else ""):
            if status in {"held", "deferred", "blocked"}:
                reason = {
                    "held": "Move or remove the remaining Components.",
                    "deferred": "Retry after the next pass.",
                    "blocked": "Inspect the proposed removals.",
                }[status]
                return "Held", f"Removal {status}. {reason} Check just show-team-status."
        if report["idp"] != "ok" or report["outcome"] not in {"applied", "converged"} or state in {"project-type-mismatch", "error"}:
            return "Failed", "Reconciliation failed. Check just show-team-status and just verify-teams."
        if report["hash"] != self.snapshot.hash:
            return ("Reconciling" if team else "Deleting"), "Waiting for the controller to observe the published snapshot."
        if not team:
            ns = CFG.team_namespace(name)
            remains = ns in self.cluster.namespaces or ns in self.cluster.access_bindings or ns in self.idp.groups
            if remains and not observed and state != "removing":
                return "Held", "The name is occupied by undeclared resources. Check their ownership."
            return "Deleting", "Waiting for the namespace, access, group and cells to disappear."
        if ready and state == "ready":
            return "Ready", ""
        return "Reconciling", "Waiting for the team and three environment cells. Check just show-team-status."

    def _delete_reason(
        self, name: str, phase: str, contents: TeamNamespace, objects: dict[str, Doc], identity: str, cells: set[str]
    ) -> str:
        if name in SEEDED:
            return "Seeded teams are permanent."
        ns = CFG.team_namespace(name)
        group = self.idp.groups.get(ns)
        if (group and group.members) or self.nested.get(ns) or any(t.members for t in self.snapshot.teams if t.name == name):
            return "Remove team membership through review before deleting the team."
        if contents.components != 0:
            return "Move or remove all Components first."
        if set(contents.of("Project")) - {name}:
            return "Move or remove extra projects first."
        if phase != "Ready" or not identity or any(is_terminating(obj) for obj in objects.values()):
            return "Wait for all managed resources to be Ready and verify their identities."
        live_cells = set()
        for key, value in self.namespaces.items():
            labels = value["metadata"].get("labels") or {}
            if key != ns and (labels.get("openchoreo.dev/namespace") == ns or labels.get(TEAM_LABEL) == name):
                live_cells.add(key)
        if live_cells != cells or self.occupied.intersection({ns, *cells}):
            return "Unexpected resources or incomplete scaffolding in the team or its cells. Check ownership first."
        if (
            set(contents.of("Environment")) != ENVIRONMENTS or set(contents.of("ResourceQuota")) != {"team-objects"}
            or set(contents.of("DeploymentPipeline")) != {CFG.reference_pipeline} or len(contents.of("ProjectReleaseBinding")) != 3
        ):
            return "Unexpected team resources exist. Check their ownership first."
        return ""


def observe() -> Inventory:
    cm = ttlib.published()
    snapshot = source.read(cm, CFG)
    if isinstance(snapshot, source.SourceProblem) or not cm:
        issue = snapshot.reason if isinstance(snapshot, source.SourceProblem) else "source-unavailable"
        raise Refused(f"Cannot use the published team snapshot ({issue}). Check teams-source and just show-team-status.")
    deployment = ttlib.kget("deployment", "teams-controller", ttlib.NS)
    if not deployment or deployment.get("status", {}).get("availableReplicas") != 1:
        raise Refused("The teams controller is unavailable. Check just verify-teams.")
    controller = _controller(ttlib.status())
    kube = _Reads()
    reference = read_reference(kube, CFG)
    cluster = read_cluster(kube, CFG, [t.name for t in snapshot.teams])
    try:
        groups, nested = _groups(snapshot.teams)
    except (ttlib.Fail, IdpUnavailable, IdpError):
        raise Refused("ThunderID is unavailable. Restore identity checks and retry.") from None
    api = _openchoreo()
    inventory = Inventory(cm, snapshot, controller, kube.namespaces, cluster, groups, reference, api, time.time(), nested=nested)
    kinds: set[str] = set()
    for name, row in inventory.report()["teams"].items():
        if row["deletable"]:
            ns = CFG.team_namespace(name)
            kinds = kinds or _resources()
            if digest := _scaffold(kinds, name, cluster.contents[ns], row["cells"]):
                inventory.scaffold[ns] = digest
            else:
                inventory.occupied.add(ns)
    if (ttlib.published() or {}).get("metadata", {}).get("resourceVersion") != cm["metadata"]["resourceVersion"]:
        raise Refused("The published source changed during inspection. Refresh and retry.")
    inventory.observed_at = time.time()
    return inventory


def failure(error: Exception) -> str:
    return str(error) if isinstance(error, Refused) else "Could not verify the live team inventory. Run just verify-teams and retry."


def main() -> int:
    try:
        result = observe().report()
    except Exception as err:  # Provider errors can contain credentials. Return only controlled messages.
        print(json.dumps({"error": failure(err)}))
        return 1
    print(json.dumps(result))
    return 0


if __name__ == "__main__":
    sys.exit(main())
