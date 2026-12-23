#!/usr/bin/env python3
"""Read-only live verification of the team tenancy (design D16 of add-team-tenancy).

Every check prints one PASS, FAIL or SKIP line under its stable id (VERIFY_IDS; renaming one is a
breaking change for add-capstone-demo) and, with VERIFY_ROWS set, appends one v1 row. The expected
teams are the ones teams/*.yaml render to on this machine, so an unpublished edit shows up in
teams-in-sync. The last check, unchanged, compares a fingerprint of every team-owned object and
every group's members taken before the first check with one taken after the last.

Usage: verify_teams.py [check-id…]   (default: every check, in the order of VERIFY_IDS)
Environment: TEAMS_CONTROLLER_IMAGE (from versions.env, exported by verify-teams.sh).
Exit codes: 0 every check passed or skipped; 1 a check failed; 2 an unknown check id.
"""

from __future__ import annotations

import base64
import calendar
import hashlib
import json
import os
import re
import sys
import time
from collections.abc import Callable
from typing import Any

import ttlib
from ttlib import NS, R_BINDINGS, SA, Fail, Skip, kget, klist, kubectl
from teams_controller import desired, portal
from teams_controller.config import Config
from teams_controller.model import Team, parse_snapshot
from teams_controller.observe import is_managed
from teams_controller.report import parse_log_line

sys.path.insert(0, str(ttlib.ROOT))
from scripts.queue import manifests as queue  # noqa: E402

VERIFY_IDS = [
    "controller-ready",
    "controller-hardened",
    "action-log",
    "teams-in-sync",
    "namespace-marks",
    "scaffolding",
    "cells-ready",
    "cell-labels",
    "cell-quota",
    "cell-limits",
    "cell-netpol",
    "team-objects-quota",
    "agent-quota-rbac",
    "access-bindings",
    "groups-in-sync",
    "portal-groups",
    "idp-credentials-current",
    "authz-allow",
    "authz-deny",
    "delete-guard",
    "scope-guard",
    "project-type-guard",
    "least-privilege",
    "unchanged",
]

CFG = Config()
AGENT = "system:serviceaccount:openchoreo-data-plane:cluster-agent-dataplane"
# The pinned portal stores its processed catalogue in SQLite. Read it as the operator,
# using the portal's own driver. Return only references, never profiles or credentials.
PORTAL_QUERY = """
const db = require('better-sqlite3')(process.env.SQLITE_STORAGE_DIR + '/catalog.sqlite',
                                    {readonly: true, fileMustExist: true});
const groups = [], owners = {};
const rows = db.prepare(`
  SELECT entity_ref, final_entity FROM final_entities
   WHERE entity_ref GLOB 'group:default/*' OR entity_ref GLOB 'system:*'
      OR entity_ref GLOB 'component:*' OR entity_ref GLOB 'api:*'
`);
for (const {entity_ref: ref, final_entity} of rows.iterate()) {
  const entity = JSON.parse(final_entity);
  if (entity.metadata.annotations?.['backstage.io/orphan'] === 'true') continue;
  if (ref.startsWith('group:')) groups.push(ref);
  else owners[ref] = entity.relations.filter(r => r.type === 'ownedBy').map(r => r.targetRef);
}
console.log(JSON.stringify({groups, owners}));
"""


def millicores(value: str) -> int:
    value = str(value)
    if value.endswith("m"):
        return int(value[:-1])
    return int(round(float(value) * 1000))


def mebibytes(value: str) -> int:
    value = str(value)
    units = {"Mi": 1, "Gi": 1024, "Ki": 1 / 1024}
    for unit, factor in units.items():
        if value.endswith(unit):
            return int(float(value[: -len(unit)]) * factor)
    return int(int(value) / (1024 * 1024))


class Verify:
    def __init__(self) -> None:
        digest, text = ttlib.render_teams()
        self.render_hash = digest
        self.teams: dict[str, Team] = {t.name: t for t in parse_snapshot(json.loads(text))}
        self._bindings: dict[str, list[dict[str, Any]]] = {}
        self._idp: Any = None

    # --- shared reads -----------------------------------------------------------------------

    def idp(self) -> Any:
        if self._idp is None:
            self._idp = ttlib.idp_client()
        return self._idp

    def bindings(self, team: str) -> list[dict[str, Any]]:
        if team not in self._bindings:
            self._bindings[team] = klist(R_BINDINGS, CFG.team_namespace(team))
        return self._bindings[team]

    def cells(self) -> list[tuple[str, dict[str, Any], dict[str, Any]]]:
        """(team, binding, cell namespace) for every binding of every team."""
        out = []
        for team in sorted(self.teams):
            for b in self.bindings(team):
                cell = (b.get("status") or {}).get("namespace")
                ns = kget("namespace", cell) if cell else None
                if not ns:
                    raise Fail(f"binding {CFG.team_namespace(team)}/{b['metadata']['name']} has no existing cell namespace")
                out.append((team, b, ns))
        if not out:
            raise Fail("no team binding found")
        return out

    def managed_groups(self) -> dict[str, Any]:
        return {
            g.name: g
            for g in self.idp().list_groups()
            if g.name.startswith("team-") and g.description.startswith("managed-by=oss-platform-teams;")
        }

    def fingerprint(self) -> dict[str, Any]:
        """Content (not resourceVersion) of every team-owned object and every group's members."""
        out: dict[str, Any] = {
            "hash": ((ttlib.published() or {}).get("metadata") or {}).get("annotations", {}).get("oss-platform.dev/source-sha256")
        }

        def strip(obj: dict[str, Any]) -> dict[str, Any]:
            meta = obj.get("metadata") or {}
            return {"labels": meta.get("labels"), "annotations": meta.get("annotations"), "spec": obj.get("spec")}

        for ns in klist("namespaces", selector="app.kubernetes.io/managed-by=oss-platform-teams"):
            name = ns["metadata"]["name"]
            out[f"namespace/{name}"] = strip(ns)
            for kind in (
                "resourcequotas",
                "environments.openchoreo.dev",
                "deploymentpipelines.openchoreo.dev",
                "projects.openchoreo.dev",
                R_BINDINGS,
            ):
                for obj in klist(kind, name):
                    out[f"{kind}/{name}/{obj['metadata']['name']}"] = strip(obj)
        for carb in klist("clusterauthzrolebindings.openchoreo.dev"):
            if carb["metadata"]["name"].startswith("team-"):
                out[f"carb/{carb['metadata']['name']}"] = strip(carb)
        for name, group in self.managed_groups().items():
            out[f"group/{name}"] = {"description": group.description, "members": sorted(self.idp().member_ids(group.id))}
        return out

    # --- checks -----------------------------------------------------------------------------

    def controller_ready(self) -> str:
        dep = kget("deployment", "teams-controller", NS)
        if not dep:
            raise Fail("no deployment oss-platform-teams/teams-controller; run just install-team-tenancy")
        if dep["spec"].get("replicas") != 1 or (dep["spec"].get("strategy") or {}).get("type") != "Recreate":
            raise Fail("the deployment must run one replica with strategy Recreate")
        if (dep.get("status") or {}).get("availableReplicas") != 1:
            raise Fail("the controller is not available")
        doc = ttlib.status()
        last = doc.get("pass") or {}
        finished = calendar.timegm(time.strptime(last.get("finishedAt", "1970-01-01T00:00:00Z"), "%Y-%m-%dT%H:%M:%SZ"))
        age = time.time() - finished
        if age > 30:
            raise Fail(f"the last pass finished {age:.0f}s ago (more than 30 s)")
        if last.get("outcome") != "converged":
            raise Fail(f"the last pass's outcome is {last.get('outcome')}, not converged")
        return f"last pass {age:.0f}s ago"

    def controller_hardened(self) -> str:
        pods = klist("pods", NS, selector="app.kubernetes.io/name=teams-controller")
        if len(pods) != 1:
            raise Fail(f"{len(pods)} controller pods, expected 1")
        spec = pods[0]["spec"]
        (c,) = [c for c in spec["containers"] if c["name"] == "controller"]
        pod_sc, sc = spec.get("securityContext") or {}, c.get("securityContext") or {}
        problems = []
        if not (sc.get("runAsNonRoot") or pod_sc.get("runAsNonRoot")):
            problems.append("runAsNonRoot is not set")
        if not (sc.get("runAsUser") or pod_sc.get("runAsUser")):
            problems.append("runAsUser is not a non-zero user")
        if sc.get("readOnlyRootFilesystem") is not True:
            problems.append("the root filesystem is writable")
        if sc.get("allowPrivilegeEscalation") is not False:
            problems.append("privilege escalation is allowed")
        if (sc.get("capabilities") or {}).get("drop") != ["ALL"]:
            problems.append("capabilities are not all dropped")
        if ((sc.get("seccompProfile") or pod_sc.get("seccompProfile")) or {}).get("type") != "RuntimeDefault":
            problems.append("no RuntimeDefault seccomp profile")
        if "@sha256:" not in c["image"] or c["image"] != os.environ.get("TEAMS_CONTROLLER_IMAGE", c["image"]):
            problems.append(f"image {c['image']} is not the pinned digest")
        for probe in ("livenessProbe", "readinessProbe"):
            p = c.get(probe) or {}
            if (p.get("httpGet") or {}).get("path") != "/healthz" or p.get("periodSeconds") != 10 or p.get("failureThreshold") != 3:
                problems.append(f"{probe} is not GET /healthz every 10 s with failure threshold 3")
        if any(e.get("valueFrom") for e in c.get("env") or []):
            problems.append("an environment variable is read from a Secret or ConfigMap")
        if problems:
            raise Fail("; ".join(problems))
        return f"uid {sc.get('runAsUser') or pod_sc.get('runAsUser')}"

    def action_log(self) -> str:
        lines = [
            line for line in kubectl("-n", NS, "logs", "deployment/teams-controller", "--since=60s").stdout.splitlines() if line.strip()
        ]
        if not lines:
            raise Fail("no controller log line in the last 60 s")
        parsed = []
        for line in lines:
            try:
                parsed.append(parse_log_line(line))
            except ValueError as err:
                raise Fail(f"not a key=value line: {line[:80]} ({err})") from None
        if not any(p.get("action") == "pass" and p.get("outcome") == "converged" for p in parsed):
            raise Fail("no action=pass outcome=converged line in the last 60 s")
        return f"{len(lines)} lines"

    def teams_in_sync(self) -> str:
        files = set(self.teams)
        cm = ttlib.published()
        if not cm:
            raise Fail("no published snapshot; run just apply-teams")
        snapshot = {t.name for t in parse_snapshot(json.loads(cm["data"]["teams.json"]))}
        published_hash = cm["metadata"]["annotations"].get("oss-platform.dev/source-sha256")
        namespaces = {
            n["metadata"]["name"][5:]
            for n in klist("namespaces", selector="app.kubernetes.io/managed-by=oss-platform-teams")
            if n["metadata"]["name"].startswith("team-")
        }
        listed = ttlib.api_get("/api/v1/namespaces", ttlib.automation_token())
        api = {i["metadata"]["name"][5:] for i in listed.get("items", []) if i["metadata"]["name"].startswith("team-")}
        carbs = {
            c["metadata"]["name"][5:]
            for c in klist("clusterauthzrolebindings.openchoreo.dev")
            if c["metadata"]["name"].startswith("team-")
            and (c["metadata"].get("labels") or {}).get("app.kubernetes.io/managed-by") == "oss-platform-teams"
        }
        groups = {n[5:] for n in self.managed_groups()}
        problems = []
        for label, found in (
            ("published snapshot", snapshot),
            ("namespaces", namespaces),
            ("OpenChoreo API", api),
            ("access bindings", carbs),
            ("ThunderID groups", groups),
        ):
            for team in sorted(files - found):
                problems.append(f"{team} is missing from the {label}")
            for team in sorted(found - files):
                problems.append(f"{team} is extra in the {label}")
        if published_hash != self.render_hash:
            problems.append(
                f"the render of teams/ ({self.render_hash[:12]}…) differs from the published snapshot ({str(published_hash)[:12]}…)"
            )
        if problems:
            raise Fail("; ".join(problems))
        return f"{len(files)} teams"

    def namespace_marks(self) -> str:
        problems = []
        for name, team in sorted(self.teams.items()):
            ns = kget("namespace", CFG.team_namespace(name))
            if not ns:
                problems.append(f"namespace team-{name} is missing")
                continue
            want = desired.namespace(team, CFG)["metadata"]
            meta = ns["metadata"]
            for key in ("labels", "annotations"):
                for k, v in want[key].items():
                    if (meta.get(key) or {}).get(k) != v:
                        problems.append(f"team-{name}: {key[:-1]} {k} is not {v}")
        if problems:
            raise Fail("; ".join(problems))
        return ""

    def scaffolding(self) -> str:
        envs = ["development", "staging", "production"]
        pipeline = kget("deploymentpipelines.openchoreo.dev", "default", "default")
        if pipeline:
            envs = desired.pipeline_environments(pipeline)
        problems = []
        for name in sorted(self.teams):
            ns = CFG.team_namespace(name)
            have_envs = {e["metadata"]["name"] for e in klist("environments.openchoreo.dev", ns)}
            for env in envs:
                if env not in have_envs:
                    problems.append(f"{ns}: environment {env} is missing")
            if not kget("deploymentpipelines.openchoreo.dev", "default", ns):
                problems.append(f"{ns}: pipeline default is missing")
            projects = {p["metadata"]["name"]: p for p in klist("projects.openchoreo.dev", ns)}
            if name not in projects:
                problems.append(f"{ns}: team project {name} is missing")
            for pname, p in projects.items():
                ptype = (p["spec"].get("type") or {}).get("name")
                if ptype != "team-project":
                    problems.append(f"{ns}: project {pname} uses type {ptype}")
                    continue
                for env in envs:
                    found = [
                        b for b in self.bindings(name) if b["spec"]["owner"]["projectName"] == pname and b["spec"]["environment"] == env
                    ]
                    if len(found) != 1:
                        problems.append(f"{ns}: project {pname} has {len(found)} bindings for {env}")
        if problems:
            raise Fail("; ".join(problems))
        return ""

    def cells_ready(self) -> str:
        problems = []
        cells = self.cells()
        for team, b, _ns in cells:
            conds = {c["type"]: c["status"] for c in (b.get("status") or {}).get("conditions") or []}
            if conds.get("Ready") != "True" or conds.get("ResourcesReady") != "True":
                problems.append(
                    f"team-{team}/{b['metadata']['name']}: Ready={conds.get('Ready')} ResourcesReady={conds.get('ResourcesReady')}"
                )
        if problems:
            raise Fail("; ".join(problems))
        return f"{len(cells)} cells"

    def cell_labels(self) -> str:
        problems = []
        for team, b, ns in self.cells():
            labels = ns["metadata"].get("labels") or {}
            want = {
                "openchoreo.dev/environment": b["spec"]["environment"],
                "openchoreo.dev/namespace": CFG.team_namespace(team),
                "openchoreo.dev/project": b["spec"]["owner"]["projectName"],
                "oss-platform.dev/team": team,
            }
            for k, v in want.items():
                if labels.get(k) != v:
                    problems.append(f"{ns['metadata']['name']}: {k}={labels.get(k)}, want {v}")
        if problems:
            raise Fail("; ".join(problems))
        return ""

    def cell_quota(self) -> str:
        problems = []
        for team, _b, ns in self.cells():
            name = ns["metadata"]["name"]
            quota = kget("resourcequota", "team-quota", name)
            if not quota:
                problems.append(f"{name}: no ResourceQuota team-quota")
                continue
            hard = quota["spec"]["hard"]
            q = self.teams[team].quota
            if (
                millicores(hard.get("limits.cpu", "0")) != millicores(q.cpu)
                or mebibytes(hard.get("limits.memory", "0")) != mebibytes(q.memory)
                or int(hard.get("pods", 0)) != q.pods
            ):
                problems.append(f"{name}: {hard} is not cpu {q.cpu}, memory {q.memory}, pods {q.pods}")
        if problems:
            raise Fail("; ".join(problems))
        return ""

    def cell_limits(self) -> str:
        missing = [ns["metadata"]["name"] for _t, _b, ns in self.cells() if not kget("limitrange", "team-limits", ns["metadata"]["name"])]
        if missing:
            raise Fail("no LimitRange team-limits in " + ", ".join(missing))
        return ""

    def cell_netpol(self) -> str:
        problems = []
        for _team, _b, ns in self.cells():
            name = ns["metadata"]["name"]
            policies = {p["metadata"]["name"]: p for p in klist("networkpolicies", name)}
            for required in ("deny-ingress-by-default", "allow-prometheus-scrape"):
                if required not in policies:
                    problems.append(f"{name}: {required} is missing")
            for pname, p in policies.items():
                if pname in ("deny-ingress-by-default", "allow-prometheus-scrape"):
                    continue
                labels = p["metadata"].get("labels") or {}
                if pname in (queue.BROKER, queue.RUNNER) or labels.get(queue.MANAGED) == queue.MANAGER:
                    try:
                        cells = queue.discover(lambda resource, ns, key: kget(resource, key, ns), klist)
                        if pname == queue.BROKER and cells.platform == name:
                            queue.check_policies(cells, list(policies.values()))
                        elif pname == queue.RUNNER and cells.payments == name:
                            queue.check_runner_policies(cells, list(policies.values()))
                        else:
                            raise ValueError("unexpected receipt queue policy")
                    except ValueError as err:
                        problems.append(f"{name}: {err}")
                    continue
                if not (pname.startswith("openchoreo-") or "openchoreo.dev/component" in labels or pname.endswith("-prometheus-scrape")):
                    problems.append(f"{name}: unexpected NetworkPolicy {pname}")
        if problems:
            raise Fail("; ".join(problems))
        return ""

    def team_objects_quota(self) -> str:
        problems = []
        for name, team in sorted(self.teams.items()):
            quota = kget("resourcequota", "team-objects", CFG.team_namespace(name))
            hard = (quota or {}).get("spec", {}).get("hard", {})
            if hard.get("count/components.openchoreo.dev") != str(team.quota.components) or hard.get(
                "count/projects.openchoreo.dev"
            ) != str(team.quota.projects):
                problems.append(f"team-{name}: team-objects is {hard or 'missing'}")
        if problems:
            raise Fail("; ".join(problems))
        return ""

    def agent_quota_rbac(self) -> str:
        cell = str(self.cells()[0][2]["metadata"]["name"])
        for resource in ("resourcequotas", "limitranges"):
            answer = kubectl("auth", "can-i", "create", resource, "-n", cell, f"--as={AGENT}", check=False).stdout.strip()
            if answer != "yes":
                raise Fail(f"the data-plane agent may not create {resource} in {cell} ({answer})")
        return cell

    def access_bindings(self) -> str:
        problems = []
        for name, team in sorted(self.teams.items()):
            carb = kget("clusterauthzrolebindings.openchoreo.dev", CFG.team_namespace(name))
            want = desired.access_binding(team, CFG)["spec"]
            if not carb:
                problems.append(f"team-{name} is missing")
            elif {k: carb["spec"].get(k) for k in want} != want:
                problems.append(f"team-{name} grants {json.dumps(carb['spec'], sort_keys=True)}")
        if problems:
            raise Fail("; ".join(problems))
        return ""

    def groups_in_sync(self) -> str:
        idp = self.idp()
        groups = self.managed_groups()
        problems = []
        for name, team in sorted(self.teams.items()):
            group = groups.get(CFG.team_namespace(name))
            if not group:
                problems.append(f"group team-{name} is missing")
                continue
            want = {uid for m in team.members if (uid := idp.find_user(m))}
            have = idp.member_ids(group.id)
            if want != have:
                problems.append(f"team-{name}: {len(have)} user members, want {len(want)}")
        if problems:
            raise Fail("; ".join(problems))
        return ""

    def portal_groups(self) -> str:
        # Include teams held for their Components even after their source files disappear.
        namespaces = {
            ns["metadata"]["name"]
            for ns in klist("namespaces")
            if ns["metadata"]["name"].startswith(CFG.namespace_prefix) and is_managed(ns)
        }
        result = kubectl("-n", portal.NAMESPACE, "exec", "deployment/backstage", "--", "node", "-e", PORTAL_QUERY)
        catalogue = json.loads(result.stdout)
        groups = set(catalogue["groups"])
        owners = catalogue["owners"]
        expected = {f"group:default/{name}" for name in namespaces | {portal.DEFAULT_OWNER}}
        problems = [f"missing {ref}" for ref in sorted(expected - groups)]
        problems.extend(f"stale {ref}" for ref in sorted(groups - expected) if ref.startswith("group:default/team-"))
        for name in sorted(namespaces):
            system = f"system:{name}/{CFG.team_of(name)}"
            if system not in owners:
                problems.append(f"missing {system}")
            elif owners[system] != [f"group:default/{name}"]:
                problems.append(f"{system} needs owner group:default/{name}")
        # Additional projects may have other owners. Check every link to a team Group.
        links = 0
        for ref, targets in sorted(owners.items()):
            for target in targets:
                if target.startswith("group:default/team-"):
                    links += 1
                    if target not in groups:
                        problems.append(f"{ref} points to missing {target}")
        if problems:
            raise Fail("; ".join(problems))
        return f"team Groups {len(namespaces)}, resolved owner links {links}"

    def idp_credentials_current(self) -> str:
        source = hashlib.sha256(ttlib.credential("thunder-system-app-client-secret").encode()).hexdigest()
        secret = kget("secret", "teams-controller-idp", NS)
        if not secret:
            raise Fail("no Secret oss-platform-teams/teams-controller-idp")
        copy = hashlib.sha256(base64.b64decode(secret["data"]["client-secret"])).hexdigest()
        if source != copy:
            raise Fail(
                "the controller's copy of the System client secret differs from the platform credential; run just install-team-tenancy"
            )
        return ""

    def authz(self, team: str, namespace_team: str) -> bool:
        if not {team, namespace_team} <= set(self.teams):
            raise Skip(f"needs the teams {team} and {namespace_team}")
        allowed, _reason = ttlib.authz(
            ttlib.automation_token(), CFG.team_namespace(team), CFG.team_namespace(namespace_team), namespace_team
        )
        return allowed

    def authz_allow(self) -> str:
        if not self.authz("payments", "payments"):
            raise Fail("component:create in team-payments is denied for groups: team-payments")
        return ""

    def authz_deny(self) -> str:
        if self.authz("payments", "catalogue"):
            raise Fail("component:create in team-catalogue is allowed for groups: team-payments")
        return ""

    def denied(self, args: list[str], needle: str, stdin: str | None = None) -> None:
        result = kubectl(*args, "--dry-run=server", stdin=stdin, check=False)
        text = result.stderr + result.stdout
        if result.returncode == 0:
            raise Fail(f"kubectl {' '.join(args[:4])} was allowed")
        if needle not in text:
            raise Fail(f"denied, but not by {needle}: {text.strip()[:200]}")

    def delete_guard(self) -> str:
        self.denied(["delete", "namespace", "openchoreo-control-plane", f"--as={SA}"], "oss-platform-teams-scope-guard")
        return ""

    def scope_guard(self) -> str:
        patch = json.dumps({"metadata": {"labels": {"oss-platform.dev/scope-probe": "x"}}})
        self.denied(["patch", "namespace", "default", "--type=merge", "-p", patch, f"--as={SA}"], "oss-platform-teams-scope-guard")
        return ""

    def project_type_guard(self) -> str:
        team = "payments" if "payments" in self.teams else sorted(self.teams)[0]
        project = {
            "apiVersion": "openchoreo.dev/v1alpha1",
            "kind": "Project",
            "metadata": {"name": "verify-default-type", "namespace": CFG.team_namespace(team)},
            "spec": {"deploymentPipelineRef": {"name": "default"}, "type": {"kind": "ClusterProjectType", "name": "default"}},
        }
        self.denied(["create", "-f", "-"], "team-project", stdin=json.dumps(project))
        return ""

    def least_privilege(self) -> str:
        team_ns = CFG.team_namespace("payments" if "payments" in self.teams else sorted(self.teams)[0])
        group_file = f"configmaps/{portal.CONFIG_MAP}"
        problems = []
        for verb, resource, ns in (
            ("create", "deployments", team_ns),
            ("create", "pods", team_ns),
            ("create", "pods/exec", NS),
            ("get", "secrets", team_ns),
            ("get", "secrets", NS),
            ("create", "deployments", NS),
            ("get", "secrets", portal.NAMESPACE),
            ("create", "configmaps", portal.NAMESPACE),
            ("list", "configmaps", portal.NAMESPACE),
            ("get", "configmaps", portal.NAMESPACE),
            ("patch", "configmaps", portal.NAMESPACE),
            ("delete", group_file, portal.NAMESPACE),
            ("update", group_file, portal.NAMESPACE),
        ):
            answer = kubectl("auth", "can-i", verb, resource, "-n", ns, f"--as={SA}", check=False).stdout.strip()
            if answer != "no":
                problems.append(f"{verb} {resource} in {ns}: {answer}")
        for verb in ("get", "patch"):
            answer = kubectl("auth", "can-i", verb, group_file, "-n", portal.NAMESPACE, f"--as={SA}", check=False).stdout.strip()
            if answer != "yes":
                problems.append(f"cannot {verb} {group_file} in {portal.NAMESPACE}")
        if problems:
            raise Fail("unexpected controller permissions: " + "; ".join(problems))
        return ""


def main(argv: list[str]) -> int:
    unknown = [a for a in argv if a not in VERIFY_IDS]
    if unknown:
        print(f"error: unknown check(s) {', '.join(unknown)}; known: {' '.join(VERIFY_IDS)}", file=sys.stderr)
        return 2
    wanted = argv or VERIFY_IDS
    report = ttlib.Report()
    try:
        verify = Verify()
    except Exception as err:  # noqa: BLE001 (every wanted check reports it, with a row each)
        reason = f"setup failed: {str(err) or type(err).__name__}"

        def setup_failed() -> str:
            raise Fail(reason)

        for check in wanted:
            report.run(check, setup_failed)
        return report.summary()
    # the fingerprint reads ThunderID too, so it is taken only when `unchanged` is wanted, and a
    # failure fails that check alone
    before: dict[str, Any] | None = None
    before_error = ""
    if "unchanged" in wanted:
        try:
            before = verify.fingerprint()
        except Exception as err:  # noqa: BLE001
            before_error = str(err) or type(err).__name__
    for check in wanted:
        if check == "unchanged":
            continue
        fn: Callable[[], str | None] = getattr(verify, re.sub(r"-", "_", check))
        report.run(check, fn)
    if "unchanged" in wanted:

        def unchanged() -> str:
            if before is None:
                raise Fail(f"no fingerprint before the first check: {before_error}")
            after = verify.fingerprint()
            changed = sorted(k for k in set(before) | set(after) if before.get(k) != after.get(k))
            if changed:
                raise Fail("changed during the run: " + ", ".join(changed[:8]))
            return f"{len(after)} objects"

        report.run("unchanged", unchanged)
    return report.summary()


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
