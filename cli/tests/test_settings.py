"""Settings: flag, then environment, then defaults; the registry port and versions from the checkout."""

import re
from pathlib import Path

from conftest import REPO_ROOT

from osp import settings
from osp.settings import ENVIRONMENT_VARIABLES, RESERVED_PORTS_DEFAULT


def test_defaults_from_the_checkout(checkout: Path) -> None:
    s = settings.load({}, checkout)
    assert s.registry_port == 8180
    assert s.default_api_url == "http://api.openchoreo.localhost:8180"
    assert s.portal_url == "http://openchoreo.localhost:8180"
    assert s.app_oidc_issuer == "http://thunder.openchoreo.localhost:8180"
    assert s.app_oidc_jwks_url == "http://thunder.openchoreo.localhost:8180/oauth2/jwks"
    assert (s.github_owner, s.template_repo, s.component_type, s.pull_check) == (
        "u-ways",
        "u-ways/fastapi-app-template",
        "deployment/rollout-service",
        "fail",
    )
    assert s.openchoreo_version == "1.3.3" and s.server == "u-server"
    assert s.reserved_ports == RESERVED_PORTS_DEFAULT


def test_environment_overrides_defaults(checkout: Path) -> None:
    env = {
        "OSP_GITHUB_OWNER": "someone",
        "OSP_OPENCHOREO_URL": "http://api.example.invalid:9000",
        "OSP_APP_OIDC_ISSUER": "http://issuer.invalid/",
        "OSP_PULL_CHECK": "WARN",
        "OSS_WORKSTATION_RESERVED_PORTS": "1, 2 3",
        "OSS_PLATFORM_SERVER": "box",
        "OSP_PORTAL_URL": "http://portal.invalid/",
    }
    s = settings.load(env, checkout)
    assert (s.github_owner, s.openchoreo_url, s.pull_check, s.server) == (
        "someone",
        "http://api.example.invalid:9000",
        "warn",
        "box",
    )
    assert s.app_oidc_issuer == "http://issuer.invalid" and s.app_oidc_jwks_url == "http://issuer.invalid/oauth2/jwks"
    assert s.reserved_ports == (1, 2, 3) and s.portal_url == "http://portal.invalid"


def test_registry_port_follows_the_registry(checkout: Path) -> None:
    ports = checkout / "platform" / "foundation" / "ports.tsv"
    ports.write_text(
        ports.read_text().replace(
            "openchoreo\t8180\t8180\tloadbalancer\t8180", "openchoreo\t8180\t8180\tloadbalancer\t8280"
        )
    )
    assert settings.registry_port(checkout) == 8280
    assert settings.registry_port(None) == 8180
    ports.unlink()
    assert settings.registry_port(checkout) == 8180


def test_openchoreo_version_from_versions_env(checkout: Path) -> None:
    (checkout / "versions.env").write_text('# pins\nOPENCHOREO_VERSION="v1.4.0"\n')
    assert settings.openchoreo_version(checkout) == "1.4.0"
    (checkout / "versions.env").write_text("OTHER=1\n")
    assert settings.openchoreo_version(checkout) == "1.3.3"
    (checkout / "versions.env").unlink()
    assert settings.openchoreo_version(checkout) == "1.3.3" and settings.openchoreo_version(None) == "1.3.3"


def test_reserved_port_default_matches_the_foundation() -> None:
    text = (REPO_ROOT / "scripts" / "lib" / "ports.sh").read_text()
    match = re.search(r'^PORTS_RESERVED_DEFAULT="([0-9 ]+)"', text, re.MULTILINE)
    assert match is not None
    assert tuple(int(p) for p in match.group(1).split()) == RESERVED_PORTS_DEFAULT


def test_repository_registry_and_versions_agree_with_the_defaults() -> None:
    assert settings.registry_port(REPO_ROOT) == settings.DEFAULT_REGISTRY_PORT
    assert settings.openchoreo_version(REPO_ROOT) == settings.DEFAULT_OPENCHOREO_VERSION


def test_docs_list_every_osp_variable() -> None:
    guide = (REPO_ROOT / "docs" / "osp-cli.md").read_text()
    source = (Path(settings.__file__)).read_text()
    used = set(re.findall(r'"(OSP_[A-Z_]+)"', source))
    assert used == set(ENVIRONMENT_VARIABLES)
    for name in used:
        assert f"`{name}`" in guide, f"docs/osp-cli.md does not list {name}"
