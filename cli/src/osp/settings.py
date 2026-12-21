"""Every default and every assumption about other components, in one place (design D10).

Precedence: flags, then environment variables, then these defaults. There is no configuration file.
"""

from collections.abc import Mapping
from dataclasses import dataclass
from pathlib import Path

# Contract constants: the template (fastapi-app-template), the foundation and the team layer.
BOOTSTRAP_WORKFLOW = ".github/workflows/BOOTSTRAP.yml"  # template-bootstrap: "First-run workflow"
IMAGE_WORKFLOW = ".github/workflows/CI.yml"  # delivery-pipeline: "CI is a thin orchestrator"
PUBLISH_JOB = "Publish"  # delivery-pipeline: "Build once, publish from main only"
BOOTSTRAP_COMMIT = "chore: bootstrap from fastapi-app-template"  # template-bootstrap
IMAGE_REF = "ghcr.io/{owner}/{name}:{sha}"  # container-image: tagged with the full git SHA
DEFAULT_PORT = 8080  # platform-integration: "Single listening port"
DEFAULT_ENDPOINT = "http"  # platform-integration: one endpoint named http
CATALOG_FILE = "catalog-info.yaml"  # platform-integration: "Catalogue entity"
CODEOWNERS_FILE = ".github/CODEOWNERS"  # platform-integration: "Code owners"
WORKLOAD_FILE = "workload.yaml"  # platform-integration: "OpenChoreo workload descriptor"
DEVELOPMENT_ENVIRONMENT = "development"
APP_TOPIC = "oss-platform-app"
MANAGED_BY_LABEL = "app.kubernetes.io/managed-by"
MANAGED_BY_VALUE = "osp"
OWNER_ANNOTATION = "backstage.io/owner"
SLUG_ANNOTATION = "github.com/project-slug"
TUNNEL_RECIPE = "just open-tunnels openchoreo"
LOGIN_RECIPE = "just login-occ"
TEAMS_PLAN_RECIPE = "just plan-teams"
TEAMS_APPLY_RECIPE = "just apply-teams"
TEAMS_STATUS_RECIPE = "just show-team-status"
DESK_TOOLS_RECIPE = "just install-desk-tools"
REGISTRY_ROW = "openchoreo"
DEFAULT_REGISTRY_PORT = 8180
DEFAULT_OPENCHOREO_VERSION = "1.3.3"
RESERVED_REPOSITORIES = frozenset({"oss-platform", "fastapi-app-template", "oss-security-workflows"})
# The foundation's default (scripts/lib/ports.sh PORTS_RESERVED_DEFAULT); a test keeps them equal.
RESERVED_PORTS_DEFAULT = (8080, 8085, 18080, 18888, 2222, 4317, 4318, 3333, 631)
MIN_GH_VERSION = (2, 40, 0)

# Polling and time limits, in seconds (design D8 and D13).
BOOTSTRAP_TIMEOUT = 300.0
BOOTSTRAP_INTERVAL = 5.0
IMAGE_TIMEOUT = 1200.0
IMAGE_INTERVAL = 15.0
CI_DISPATCH_AFTER = 120.0
PROJECT_BINDING_TIMEOUT = 60.0
DEVELOPMENT_TIMEOUT = 600.0
DEVELOPMENT_INTERVAL = 5.0
BINDING_FALLBACK_AFTER = 30.0
TOKEN_MARGIN = 60.0
OCC_REFRESH_TIMEOUT = 30.0
DOCTOR_BUDGET = 5.0
DOCTOR_SSH_BUDGET = 10.0

# Every variable osp reads (docs/osp-cli.md lists each OSP_ one; a test checks it).
ENVIRONMENT_VARIABLES = {
    "OSP_GITHUB_OWNER": "GitHub owner of app repositories",
    "OSP_TEMPLATE_REPO": "template repository",
    "OSP_PLATFORM_DIR": "oss-platform checkout",
    "OSP_OPENCHOREO_URL": "OpenChoreo API URL",
    "OSP_OPENCHOREO_TOKEN": "OpenChoreo bearer token",
    "OSP_PORTAL_URL": "portal URL",
    "OSP_COMPONENT_TYPE": "component type",
    "OSP_PULL_CHECK": "fail or warn",
    "OSP_APP_OIDC_ISSUER": "app identity issuer",
    "OSP_APP_OIDC_JWKS_URL": "app JWKS URL",
    "OSP_LOG_FORMAT": "pretty or json",
}


@dataclass(frozen=True)
class Settings:
    github_owner: str
    template_repo: str
    checkout: Path | None
    registry_port: int
    openchoreo_url: str | None
    openchoreo_token: str | None
    portal_url: str
    component_type: str
    pull_check: str
    app_oidc_issuer: str
    app_oidc_jwks_url: str
    server: str
    reserved_ports: tuple[int, ...]
    openchoreo_version: str

    @property
    def default_api_url(self) -> str:
        return f"http://api.openchoreo.localhost:{self.registry_port}"


def registry_port(checkout: Path | None) -> int:
    """The workstation port of the `openchoreo` row of platform/foundation/ports.tsv (8180 without a checkout)."""
    if checkout is None:
        return DEFAULT_REGISTRY_PORT
    path = checkout / "platform" / "foundation" / "ports.tsv"
    try:
        lines = path.read_text(encoding="utf-8").splitlines()
    except OSError:
        return DEFAULT_REGISTRY_PORT
    for line in lines:
        cells = line.split("\t")
        if line.startswith("#") or len(cells) < 5 or cells[0] != REGISTRY_ROW:
            continue
        if cells[4].isdigit():
            return int(cells[4])
    return DEFAULT_REGISTRY_PORT


def openchoreo_version(checkout: Path | None) -> str:
    """OPENCHOREO_VERSION from the checkout's versions.env (1.3.3 without a checkout)."""
    if checkout is None:
        return DEFAULT_OPENCHOREO_VERSION
    try:
        lines = (checkout / "versions.env").read_text(encoding="utf-8").splitlines()
    except OSError:
        return DEFAULT_OPENCHOREO_VERSION
    for line in lines:
        key, sep, value = line.partition("=")
        if sep and key.strip() == "OPENCHOREO_VERSION":
            return value.strip().strip('"').removeprefix("v")
    return DEFAULT_OPENCHOREO_VERSION


def parse_ports(value: str) -> tuple[int, ...]:
    ports = []
    for item in value.replace(",", " ").split():
        if item.isdigit():
            ports.append(int(item))
    return tuple(ports)


def load(env: Mapping[str, str], checkout: Path | None) -> Settings:
    """Settings from the environment and the checkout; `checkout` already honours --platform-dir."""
    port = registry_port(checkout)
    issuer = env.get("OSP_APP_OIDC_ISSUER") or f"http://thunder.openchoreo.localhost:{port}"
    reserved = env.get("OSS_WORKSTATION_RESERVED_PORTS")
    return Settings(
        github_owner=env.get("OSP_GITHUB_OWNER") or "u-ways",
        template_repo=env.get("OSP_TEMPLATE_REPO") or "u-ways/fastapi-app-template",
        checkout=checkout,
        registry_port=port,
        openchoreo_url=env.get("OSP_OPENCHOREO_URL") or None,
        openchoreo_token=env.get("OSP_OPENCHOREO_TOKEN") or None,
        portal_url=(env.get("OSP_PORTAL_URL") or f"http://openchoreo.localhost:{port}").rstrip("/"),
        component_type=env.get("OSP_COMPONENT_TYPE") or "deployment/rollout-service",
        pull_check="warn" if env.get("OSP_PULL_CHECK", "").strip().lower() == "warn" else "fail",
        app_oidc_issuer=issuer.rstrip("/"),
        app_oidc_jwks_url=env.get("OSP_APP_OIDC_JWKS_URL") or f"{issuer.rstrip('/')}/oauth2/jwks",
        server=env.get("OSS_PLATFORM_SERVER") or "u-server",
        reserved_ports=RESERVED_PORTS_DEFAULT if reserved is None else parse_ports(reserved),
        openchoreo_version=openchoreo_version(checkout),
    )
