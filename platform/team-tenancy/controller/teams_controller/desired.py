"""Desired objects of a team (design D1, D7-D11 of add-team-tenancy): pure functions from a team,
the configuration and the reference objects to plain Kubernetes dicts, as server-side apply sends
them. Nothing here reads the cluster.
"""

from __future__ import annotations

import copy
from collections.abc import Mapping
from dataclasses import dataclass
from typing import Any

from . import MANAGED_BY, MANAGED_BY_LABEL, TEAM_ANNOTATION, TEAM_LABEL
from .config import Config
from .model import Team

OC = "openchoreo.dev/v1alpha1"
DISPLAY = "openchoreo.dev/display-name"
DESCRIPTION = "openchoreo.dev/description"
OWNER = "backstage.io/owner"
PROJECT_LABEL = "openchoreo.dev/project"
ENVIRONMENT_LABEL = "openchoreo.dev/environment"


@dataclass(frozen=True)
class Reference:
    """The platform's reference pipeline and the environments it names, in promotion order."""

    pipeline: dict[str, Any]
    environments: list[dict[str, Any]]

    @property
    def environment_names(self) -> list[str]:
        return [str(e["metadata"]["name"]) for e in self.environments]


def pipeline_environments(pipeline: Mapping[str, Any]) -> list[str]:
    """Every environment a DeploymentPipeline names, in order of first appearance."""
    names: list[str] = []
    for path in (pipeline.get("spec") or {}).get("promotionPaths") or []:
        refs = [path.get("sourceEnvironmentRef") or {}] + list(path.get("targetEnvironmentRefs") or [])
        for ref in refs:
            name = ref.get("name")
            if isinstance(name, str) and name and name not in names:
                names.append(name)
    return names


def marks(team: Team) -> dict[str, str]:
    return {MANAGED_BY_LABEL: MANAGED_BY, TEAM_LABEL: team.name}


def owner(team: Team, cfg: Config) -> str:
    return f"group:default/{cfg.team_namespace(team.name)}"


def namespace(team: Team, cfg: Config) -> dict[str, Any]:
    return {
        "apiVersion": "v1",
        "kind": "Namespace",
        "metadata": {
            "name": cfg.team_namespace(team.name),
            "labels": {"openchoreo.dev/control-plane": "true", **marks(team)},
            "annotations": {TEAM_ANNOTATION: team.name, DISPLAY: team.display_name},
        },
    }


def objects_quota(team: Team, cfg: Config) -> dict[str, Any]:
    """team-objects: the number of Projects and Components in the team namespace. OpenChoreo's own
    objects (releases, bindings) are not counted, so the quota never blocks its controllers."""
    return {
        "apiVersion": "v1",
        "kind": "ResourceQuota",
        "metadata": {"name": "team-objects", "namespace": cfg.team_namespace(team.name), "labels": marks(team)},
        "spec": {
            "hard": {
                "count/components.openchoreo.dev": str(team.quota.components),
                "count/projects.openchoreo.dev": str(team.quota.projects),
            }
        },
    }


def _copied_annotations(source: Mapping[str, Any]) -> dict[str, str]:
    annotations = (source.get("metadata") or {}).get("annotations") or {}
    return {k: str(annotations[k]) for k in (DISPLAY, DESCRIPTION) if k in annotations}


def environments(team: Team, cfg: Config, reference: Reference) -> list[dict[str, Any]]:
    out = []
    for env in reference.environments:
        meta: dict[str, Any] = {"name": env["metadata"]["name"], "namespace": cfg.team_namespace(team.name), "labels": marks(team)}
        annotations = _copied_annotations(env)
        if annotations:
            meta["annotations"] = annotations
        out.append({"apiVersion": OC, "kind": "Environment", "metadata": meta, "spec": copy.deepcopy(env.get("spec") or {})})
    return out


def pipeline(team: Team, cfg: Config, reference: Reference) -> dict[str, Any]:
    meta: dict[str, Any] = {"name": cfg.reference_pipeline, "namespace": cfg.team_namespace(team.name), "labels": marks(team)}
    annotations = _copied_annotations(reference.pipeline)
    if annotations:
        meta["annotations"] = annotations
    return {"apiVersion": OC, "kind": "DeploymentPipeline", "metadata": meta, "spec": copy.deepcopy(reference.pipeline.get("spec") or {})}


def project(team: Team, cfg: Config) -> dict[str, Any]:
    return {
        "apiVersion": OC,
        "kind": "Project",
        "metadata": {
            "name": team.name,
            "namespace": cfg.team_namespace(team.name),
            "labels": marks(team),
            "annotations": {OWNER: owner(team, cfg), DISPLAY: team.display_name},
        },
        "spec": {
            "deploymentPipelineRef": {"name": cfg.reference_pipeline},
            "type": {"kind": "ClusterProjectType", "name": cfg.project_type},
        },
    }


def environment_configs(team: Team) -> dict[str, Any]:
    return {"team": team.name, "cpu": team.quota.cpu, "memory": team.quota.memory, "pods": team.quota.pods}


def binding(team: Team, cfg: Config, project_name: str, environment: str, name: str, release: str | None) -> dict[str, Any]:
    spec: dict[str, Any] = {
        "owner": {"projectName": project_name},
        "environment": environment,
        "environmentConfigs": environment_configs(team),
    }
    if release:
        spec["projectRelease"] = release
    return {
        "apiVersion": OC,
        "kind": "ProjectReleaseBinding",
        "metadata": {
            "name": name,
            "namespace": cfg.team_namespace(team.name),
            "labels": {PROJECT_LABEL: project_name, ENVIRONMENT_LABEL: environment},
        },
        "spec": spec,
    }


def access_binding(team: Team, cfg: Config) -> dict[str, Any]:
    ns = cfg.team_namespace(team.name)
    return {
        "apiVersion": OC,
        "kind": "ClusterAuthzRoleBinding",
        "metadata": {"name": ns, "labels": marks(team), "annotations": {TEAM_ANNOTATION: team.name}},
        "spec": {
            "entitlement": {"claim": cfg.access_claim, "value": ns},
            "roleMappings": [
                {"roleRef": {"kind": "ClusterAuthzRole", "name": cfg.namespace_role}, "scope": {"namespace": ns}},
                {"roleRef": {"kind": "ClusterAuthzRole", "name": cfg.cluster_role}},
            ],
            "effect": "allow",
        },
    }


def group_description(team: Team) -> str:
    return f"managed-by=oss-platform-teams; team={team.name}; {team.display_name}"
