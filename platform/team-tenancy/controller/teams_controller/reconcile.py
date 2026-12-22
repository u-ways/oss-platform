"""One reconcile pass (design "One pass" of add-team-tenancy): read the snapshot, the reference
objects, the cluster and ThunderID; plan; apply in dependency order; report.

A pass that converged writes nothing to team objects; its only writes are the controller's own
bookkeeping (the status ConfigMap and Events). A pass never runs past its deadline: the actions
left are retried on the next pass.
"""

from __future__ import annotations

import time
from collections import defaultdict
from collections.abc import Callable
from dataclasses import dataclass
from typing import Any

from . import FIELD_MANAGER, portal
from . import source as source_mod
from .config import Config
from .idp import Idp, IdpError, IdpUnavailable
from .kube import Kube, KubeError, NotFound, object_path, path
from .model import canonical_json
from .observe import ClusterUnavailable, ReferenceMissing, read_cluster, read_idp, read_reference
from .plan import Action, Plan, make_plan, stopped
from .report import ActionLog, Health, Metrics, status_document, utc_now


@dataclass
class PassResult:
    outcome: str
    plan: Plan
    duration_ms: int
    applied: int


class Reconciler:
    def __init__(
        self,
        kube: Kube,
        idp: Idp,
        cfg: Config,
        log: ActionLog,
        metrics: Metrics | None = None,
        health: Health | None = None,
        clock: Callable[[], float] = time.monotonic,
        instance: str = "teams-controller",
    ) -> None:
        self.kube = kube
        self.idp = idp
        self.cfg = cfg
        self.log = log
        self.metrics = metrics or Metrics()
        self.health = health
        self.clock = clock
        self.instance = instance
        self.last_notices: dict[str, str] = {}

    # --- one pass ---------------------------------------------------------------------------

    def run_pass(self) -> PassResult:
        cfg = self.cfg
        start = self.clock()
        deadline = start + cfg.pass_deadline_seconds
        errors: dict[str, list[str]] = defaultdict(list)
        applied = 0
        partial = False

        snapshot = self.read_source()
        if isinstance(snapshot, source_mod.SourceProblem):
            return self.finish(stopped(snapshot.reason, snapshot.detail, snapshot.hash), start, errors, 0)
        try:
            reference = read_reference(self.kube, cfg)
        except ReferenceMissing as err:
            return self.finish(stopped("reference-missing", str(err), snapshot.hash), start, errors, 0)
        names = [t.name for t in snapshot.teams]
        try:
            cluster = read_cluster(self.kube, cfg, names)
        except ClusterUnavailable as err:
            self.metrics.inc("teams_errors_total", "kubernetes")
            plan = Plan(snapshot.hash, desired=len(names), partial=True, idp="unknown")
            errors["*"].append(f"cannot list team namespaces or access bindings: {err}")
            self.log.write("error", target="kubernetes", reason=str(err))
            return self.finish(plan, start, errors, 0)
        idp_state = read_idp(self.idp, cfg, names, sorted({m for t in snapshot.teams for m in t.members}))
        if not idp_state.available:
            self.metrics.inc("teams_errors_total", "idp")
            self.log.write("error", target="idp", reason=idp_state.error)
        plan = make_plan(snapshot.teams, reference, cluster, idp_state, cfg, snapshot.hash, snapshot.approval)
        for problem in cluster.errors:
            self.metrics.inc("teams_errors_total", "kubernetes")
            self.log.write("error", target="kubernetes", reason=problem)

        for action in plan.actions:
            if self.clock() > deadline:
                partial = True
                errors[action.team].append(f"pass deadline reached before {action.verb} {action.kind} {action.ref}")
                continue
            try:
                self.apply(action)
            except Exception as err:  # noqa: BLE001 (one failed action never ends the pass)
                partial = True
                known = isinstance(err, (KubeError, IdpError, IdpUnavailable))
                target = ("idp" if action.kind.startswith("Group") else "kubernetes") if known else "controller"
                self.metrics.inc("teams_errors_total", target)
                errors[action.team].append(f"{action.verb} {action.kind} {action.ref}: {err}")
                self.log.write("error", target=target, kind=action.kind, name=action.ref, team=action.team, reason=str(err))
                continue
            applied += 1
            self.metrics.inc("teams_actions_total", action.kind, action.verb)
            self.log.write(action.verb, kind=action.kind, name=action.ref, team=action.team, reason=action.reason or None)

        if cluster.complete and self.clock() <= deadline:
            try:
                # A delete can leave a namespace terminating for several passes. Publish observed names,
                # including those held for Components, even if they have disappeared from the source.
                changed = any(a.kind == "Namespace" for a in plan.actions)
                namespaces = self.kube.list(path("Namespace")) if changed else cluster.namespaces.values()
                if portal.sync(self.kube, namespaces, cfg.namespace_prefix, cfg.field_manager):
                    applied += 1
                    self.metrics.inc("teams_actions_total", "ConfigMap", "change")
                    self.log.write("change", kind="ConfigMap", name=portal.CONFIG_MAP)
            except KubeError as err:
                partial = True
                self.metrics.inc("teams_errors_total", "kubernetes")
                self.log.write("error", target="kubernetes", kind="ConfigMap", name=portal.CONFIG_MAP, reason=str(err))
        self.team_events(plan)
        self.removal_notices(plan)
        plan.partial = plan.partial or partial
        return self.finish(plan, start, errors, applied)

    def read_source(self) -> source_mod.Snapshot | source_mod.SourceProblem:
        try:
            cm: dict[str, Any] | None = self.kube.get(path("ConfigMap", self.cfg.controller_namespace, self.cfg.source_config_map))
        except NotFound:
            cm = None
        except KubeError as err:
            self.metrics.inc("teams_errors_total", "source")
            return source_mod.SourceProblem("source-unavailable", f"cannot read the source ConfigMap: {err}")
        return source_mod.read(cm, self.cfg)

    # --- applying actions -------------------------------------------------------------------

    def apply(self, action: Action) -> None:
        if action.kind in ("Group", "GroupMembers"):
            self.apply_group(action)
            return
        if action.verb == "remove":
            # observed objects from a list carry no kind, so the path comes from the action
            self.kube.delete(path(action.kind, action.namespace, action.name))
            return
        assert action.obj is not None
        if action.clear:
            patch = {"spec": {"environmentConfigs": {k: None for k in action.clear}}}
            self.kube.merge_patch(object_path(action.obj), patch, FIELD_MANAGER)
        self.kube.apply(action.obj, self.cfg.field_manager)

    def apply_group(self, action: Action) -> None:
        if action.verb == "create" and action.kind == "Group":
            group = self.idp.create_group(action.name, action.description)
            self.idp.add_members(group.id, action.add)
            return
        assert action.group is not None
        if action.verb == "remove":
            self.idp.delete_group(action.group.id)
        elif action.kind == "Group":
            self.idp.update_group(action.group, action.description)
        else:
            self.idp.add_members(action.group.id, action.add)
            self.idp.remove_members(action.group.id, action.remove)

    # --- events, log and status --------------------------------------------------------------

    def event(self, reason: str, message: str, warning: bool = False) -> None:
        now = utc_now()
        cfg = self.cfg
        body = {
            "apiVersion": "v1",
            "kind": "Event",
            "metadata": {"generateName": "teams-controller-", "namespace": cfg.controller_namespace},
            "involvedObject": {
                "apiVersion": "v1",
                "kind": "ConfigMap",
                "name": cfg.source_config_map,
                "namespace": cfg.controller_namespace,
            },
            "reason": reason,
            "message": message[:1000],
            "type": "Warning" if warning else "Normal",
            "source": {"component": "teams-controller"},
            "reportingComponent": "oss-platform-teams",
            "reportingInstance": self.instance,
            "firstTimestamp": now,
            "lastTimestamp": now,
            "count": 1,
        }
        try:
            self.kube.create(path("Event", cfg.controller_namespace), body)
        except KubeError as err:
            self.metrics.inc("teams_errors_total", "kubernetes")
            self.log.write("error", target="kubernetes", kind="Event", reason=str(err))

    def team_events(self, plan: Plan) -> None:
        for team in sorted({a.team for a in plan.actions}):
            actions = plan.team_actions(team)
            kinds = ", ".join(f"{a.kind} {a.ref}" for a in actions)
            if any(a.verb == "remove" for a in actions):
                self.event("TeamRemovalStarted", f"team {team}: removing {kinds}")
            elif any(a.verb == "create" and a.kind == "Namespace" for a in actions):
                self.event("TeamCreated", f"team {team}: created {kinds}")
            elif any(a.verb == "adopt" for a in actions):
                self.event("TeamAdopted", f"team {team}: adopted {kinds}")
            else:
                self.event("TeamChanged", f"team {team}: {kinds}")

    def notice(self, key: str, value: str, reason: str, message: str, warning: bool = True) -> None:
        """An Event only when a hold, block, deferral or stop starts or changes."""
        if self.last_notices.get(key) != value:
            self.event(reason, message, warning)
        self.last_notices[key] = value

    def removal_notices(self, plan: Plan) -> None:
        seen = set()
        for team, reason in plan.removals.deferred:
            self.log.write("defer", team=team, reason=reason)
            message = f"team {team}: removal deferred ({reason})"
            self.notice(f"team:{team}", f"deferred:{reason}", "TeamRemovalDeferred", message, reason != "rate-limit")
            seen.add(f"team:{team}")
        for team, count in plan.removals.held:
            what = "unknown" if count is None else count
            self.log.write("hold", team=team, reason="components", count=what)
            self.notice(f"team:{team}", f"held:{what}", "TeamRemovalHeld", f"team {team}: removal held, {what} component(s) remain")
            seen.add(f"team:{team}")
        blocked = plan.removals.blocked
        if blocked:
            teams = ",".join(blocked["teams"])
            self.log.write("block", reason="mass-delete", teams=teams, hash=plan.hash)
            self.notice(
                "blocked",
                f"{plan.hash}:{teams}",
                "TeamRemovalBlocked",
                f"removal of {len(blocked['teams'])} teams ({teams}) is blocked until approved: just approve-team-removal {plan.hash}",
            )
            seen.add("blocked")
        for key in [k for k in self.last_notices if k not in seen and k != "stop"]:
            del self.last_notices[key]

    def finish(self, plan: Plan, start: float, errors: dict[str, list[str]], applied: int) -> PassResult:
        if plan.stop:
            outcome = f"stopped: {plan.stop}"
            self.log.write("stop", reason=plan.stop, detail=plan.detail)
            self.notice("stop", plan.stop, "ReconcileStopped", f"no change made: {plan.stop}: {plan.detail}")
            self.metrics.inc("teams_errors_total", "source")
        else:
            self.last_notices.pop("stop", None)
            if plan.partial or any(errors.values()):
                outcome = "partial"
            elif applied:
                outcome = "applied"
            else:
                outcome = "converged"
        duration = int((self.clock() - start) * 1000)
        doc = status_document(plan, outcome, utc_now(), duration, errors)
        self.write_status(doc)
        self.metrics.inc("teams_passes_total", outcome)
        self.metrics.set("teams_desired", plan.desired)
        self.metrics.set("teams_managed", plan.managed)
        self.metrics.set("teams_removals_deferred", len(plan.removals.deferred))
        self.metrics.set("teams_removals_held", len(plan.removals.held))
        self.metrics.set("teams_removals_blocked", len(plan.removals.blocked["teams"]) if plan.removals.blocked else 0)
        self.metrics.set("teams_idp_up", 1 if plan.idp == "ok" else 0)
        self.metrics.set("teams_last_pass_finished_timestamp_seconds", time.time())
        if self.health:
            self.health.mark()
        self.log.write("pass", outcome=outcome, durationMs=duration, hash=plan.hash or "none", applied=applied)
        return PassResult(outcome, plan, duration, applied)

    def write_status(self, doc: dict[str, Any]) -> None:
        cfg = self.cfg
        cm = {
            "apiVersion": "v1",
            "kind": "ConfigMap",
            "metadata": {
                "name": cfg.status_config_map,
                "namespace": cfg.controller_namespace,
                "labels": {"app.kubernetes.io/name": "teams-controller", "app.kubernetes.io/managed-by": "oss-platform-teams"},
            },
            "data": {"status.json": canonical_json(doc)},
        }
        try:
            self.kube.apply(cm, self.cfg.field_manager)
        except KubeError as err:
            self.metrics.inc("teams_errors_total", "kubernetes")
            self.log.write("error", target="kubernetes", kind="ConfigMap", name=cfg.status_config_map, reason=str(err))
