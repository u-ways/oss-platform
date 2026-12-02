"""Helpers for the team-tenancy unit tests (standard library only).

Importing this module puts the controller package (platform/team-tenancy/controller) and the
layer's scripts (scripts/team-tenancy) on sys.path. YAML is read through the pinned yq, because
the standard library has no YAML parser; tests that need it skip when yq is missing.
"""

from __future__ import annotations

import copy
import json
import os
import pathlib
import shutil
import subprocess
import sys
from typing import Any

ROOT = pathlib.Path(__file__).resolve().parents[2]
CONTROLLER = ROOT / "platform" / "team-tenancy" / "controller"
SCRIPTS = ROOT / "scripts" / "team-tenancy"
MANIFESTS = ROOT / "platform" / "team-tenancy"
FIXTURES = pathlib.Path(__file__).resolve().parent / "fixtures"
GOLDEN = pathlib.Path(__file__).resolve().parent / "golden"

for p in (CONTROLLER, SCRIPTS):
    if str(p) not in sys.path:
        sys.path.insert(0, str(p))

from teams_controller.config import Config  # noqa: E402
from teams_controller.desired import Reference  # noqa: E402
from teams_controller.idp import Group  # noqa: E402
from teams_controller.model import Quota, Team  # noqa: E402
from teams_controller.observe import ClusterState, IdpState, TeamNamespace  # noqa: E402


def yq() -> str:
    found = shutil.which("yq") or str(ROOT / ".tools" / "bin" / "yq")
    return found if os.path.exists(found) else ""


def yaml_docs(path: pathlib.Path | str) -> list[Any]:
    out = subprocess.run([yq(), "-o=json", "-I=0", ".", str(path)], check=True, capture_output=True, text=True).stdout
    return [json.loads(line) for line in out.splitlines() if line.strip() and line.strip() != "null"]


def yaml_text(text: str) -> list[Any]:
    out = subprocess.run([yq(), "-o=json", "-I=0", "."], input=text, check=True, capture_output=True, text=True).stdout
    return [json.loads(line) for line in out.splitlines() if line.strip() and line.strip() != "null"]


CFG = Config()

REFERENCE = Reference(
    pipeline={
        "apiVersion": "openchoreo.dev/v1alpha1",
        "kind": "DeploymentPipeline",
        "metadata": {
            "name": "default",
            "namespace": "default",
            "annotations": {"openchoreo.dev/display-name": "Default Pipeline", "openchoreo.dev/description": "dev, staging, prod"},
        },
        "spec": {
            "promotionPaths": [
                {"sourceEnvironmentRef": {"name": "development"}, "targetEnvironmentRefs": [{"name": "staging"}]},
                {"sourceEnvironmentRef": {"name": "staging"}, "targetEnvironmentRefs": [{"name": "production"}]},
            ]
        },
    },
    environments=[
        {
            "apiVersion": "openchoreo.dev/v1alpha1",
            "kind": "Environment",
            "metadata": {"name": n, "namespace": "default", "annotations": {"openchoreo.dev/display-name": n.title()}},
            "spec": {"dataPlaneRef": {"kind": "ClusterDataPlane", "name": "default"}, "isProduction": n == "production"},
        }
        for n in ("development", "staging", "production")
    ],
)

PAYMENTS = Team("payments", "Payments", ("u-ways",), "Card payments and refunds.", ("payments-dev@example.org",), Quota("4", "8Gi", 40))
CATALOGUE = Team("catalogue", "Catalogue", ("u-ways",), "", ("catalogue-dev@example.org",))
PLATFORM = Team("platform", "Platform", ("u-ways",), "", ("platform-dev@example.org",))


def with_status(obj: dict[str, Any], **status: Any) -> dict[str, Any]:
    out = copy.deepcopy(obj)
    out["status"] = status
    return out


def ready(binding: dict[str, Any], cell: str) -> dict[str, Any]:
    conditions = [{"type": t, "status": "True"} for t in ("Synced", "NamespaceReady", "ResourcesReady", "Ready")]
    return with_status(binding, conditions=conditions, namespace=cell)


def converged_cluster(teams: list[Team], cfg: Config = CFG, release: str = "rel-1") -> ClusterState:
    """The cluster as the controller leaves it after converging `teams`, with ready bindings."""
    from teams_controller import desired

    namespaces: dict[str, dict[str, Any]] = {}
    contents: dict[str, TeamNamespace] = {}
    access: dict[str, dict[str, Any]] = {}
    for team in teams:
        ns = cfg.team_namespace(team.name)
        ns_obj = desired.namespace(team, cfg)
        ns_obj["metadata"]["labels"]["kubernetes.io/metadata.name"] = ns
        ns_obj["status"] = {"phase": "Active"}
        namespaces[ns] = ns_obj
        project = with_status(desired.project(team, cfg), latestRelease={"name": release})
        bindings = {}
        for env in REFERENCE.environment_names:
            b = desired.binding(team, cfg, team.name, env, f"{team.name}-{env}", release)
            bindings[b["metadata"]["name"]] = ready(b, f"dp-{ns}-{team.name}-{env}-0000abcd")
        contents[ns] = TeamNamespace(
            {
                "Environment": {e["metadata"]["name"]: e for e in desired.environments(team, cfg, REFERENCE)},
                "DeploymentPipeline": {"default": desired.pipeline(team, cfg, REFERENCE)},
                "Project": {team.name: project},
                "ProjectReleaseBinding": bindings,
                "ResourceQuota": {"team-objects": desired.objects_quota(team, cfg)},
            },
            0,
        )
        access[ns] = desired.access_binding(team, cfg)
    return ClusterState(namespaces, contents, access)


def user_id(username: str) -> str:
    return "u-" + username.split("@", 1)[0]


def converged_idp(teams: list[Team], cfg: Config = CFG) -> IdpState:
    from teams_controller import desired

    groups = {}
    users: dict[str, str | None] = {}
    for team in teams:
        name = cfg.team_namespace(team.name)
        groups[name] = Group(f"g-{team.name}", name, desired.group_description(team), "ou-default", {user_id(m) for m in team.members})
        for m in team.members:
            users[m] = user_id(m)
    return IdpState(True, groups, users)
