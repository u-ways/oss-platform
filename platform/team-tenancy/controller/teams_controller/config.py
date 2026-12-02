"""Controller configuration (platform/team-tenancy/config/controller.json, mounted from the
ConfigMap teams-controller-config at /etc/teams-controller/controller.json)."""

from __future__ import annotations

import json
from dataclasses import dataclass
from pathlib import Path
from typing import Any

DEFAULT_PATH = Path("/etc/teams-controller/controller.json")


@dataclass(frozen=True)
class IdpConfig:
    base_url: str = "http://thunder-service.thunder.svc.cluster.local:8090"
    client_id: str = "openchoreo-system-app"
    client_secret_file: str = "/etc/teams-controller/idp/client-secret"
    token_resource: str = "http://thunder.openchoreo.localhost:8180/mcp"
    ou_path: str = "default"
    timeout_seconds: float = 10.0


@dataclass(frozen=True)
class Config:
    interval_seconds: float = 10.0
    pass_deadline_seconds: float = 25.0
    field_manager: str = "oss-platform-teams"
    namespace_prefix: str = "team-"
    controller_namespace: str = "oss-platform-teams"
    source_config_map: str = "teams-source"
    source_key: str = "teams.json"
    status_config_map: str = "teams-status"
    reference_namespace: str = "default"
    reference_pipeline: str = "default"
    project_type: str = "team-project"
    access_claim: str = "groups"
    namespace_role: str = "developer"
    cluster_role: str = "cluster-reader"
    max_removals_per_pass: int = 1
    mass_removal_threshold: int = 2
    allow_empty_source: bool = False
    idp: IdpConfig = IdpConfig()

    def team_namespace(self, team: str) -> str:
        return f"{self.namespace_prefix}{team}"

    def team_of(self, name: str) -> str:
        """The team a team-<name> object belongs to."""
        return name[len(self.namespace_prefix) :]


def from_dict(raw: dict[str, Any]) -> Config:
    source = raw.get("source", {})
    status = raw.get("status", {})
    reference = raw.get("reference", {})
    access = raw.get("access", {})
    guards = raw.get("guards", {})
    idp = raw.get("idp", {})
    base = Config()
    base_idp = IdpConfig()
    return Config(
        interval_seconds=float(raw.get("intervalSeconds", base.interval_seconds)),
        pass_deadline_seconds=float(raw.get("passDeadlineSeconds", base.pass_deadline_seconds)),
        field_manager=str(raw.get("fieldManager", base.field_manager)),
        namespace_prefix=str(raw.get("namespacePrefix", base.namespace_prefix)),
        controller_namespace=str(source.get("namespace", base.controller_namespace)),
        source_config_map=str(source.get("configMap", base.source_config_map)),
        source_key=str(source.get("key", base.source_key)),
        status_config_map=str(status.get("configMap", base.status_config_map)),
        reference_namespace=str(reference.get("namespace", base.reference_namespace)),
        reference_pipeline=str(reference.get("pipeline", base.reference_pipeline)),
        project_type=str(raw.get("projectType", base.project_type)),
        access_claim=str(access.get("claim", base.access_claim)),
        namespace_role=str(access.get("namespaceRole", base.namespace_role)),
        cluster_role=str(access.get("clusterRole", base.cluster_role)),
        max_removals_per_pass=int(guards.get("maxRemovalsPerPass", base.max_removals_per_pass)),
        mass_removal_threshold=int(guards.get("massRemovalThreshold", base.mass_removal_threshold)),
        allow_empty_source=bool(guards.get("allowEmptySource", base.allow_empty_source)),
        idp=IdpConfig(
            base_url=str(idp.get("baseUrl", base_idp.base_url)).rstrip("/"),
            client_id=str(idp.get("clientId", base_idp.client_id)),
            client_secret_file=str(idp.get("clientSecretFile", base_idp.client_secret_file)),
            token_resource=str(idp.get("tokenResource", base_idp.token_resource)),
            ou_path=str(idp.get("ouPath", base_idp.ou_path)),
            timeout_seconds=float(idp.get("timeoutSeconds", base_idp.timeout_seconds)),
        ),
    )


def load(path: Path = DEFAULT_PATH) -> Config:
    with open(path, encoding="utf-8") as f:
        raw = json.load(f)
    if not isinstance(raw, dict):
        raise ValueError(f"{path}: the configuration must be a JSON object")
    return from_dict(raw)
