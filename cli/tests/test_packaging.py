"""Packaging and the offline guarantee: exact pins equal uv.lock, and the suite cannot reach the network."""

import socket
import tomllib
from pathlib import Path

import pytest
from conftest import NetworkBlocked

CLI = Path(__file__).resolve().parents[1]


def pins(pyproject: dict[str, object]) -> dict[str, str]:
    project = pyproject["project"]
    assert isinstance(project, dict)
    found = {}
    for requirement in project["dependencies"]:
        name, _, version = str(requirement).partition("==")
        assert version, f"{requirement} is not an exact pin"
        found[name.lower().replace(".", "-")] = version
    return found


def locked(lock: dict[str, object]) -> dict[str, str]:
    packages = lock["package"]
    assert isinstance(packages, list)
    return {str(p["name"]).lower(): str(p["version"]) for p in packages}


def test_runtime_pins_equal_the_lock() -> None:
    pyproject = tomllib.loads((CLI / "pyproject.toml").read_text())
    lock = locked(tomllib.loads((CLI / "uv.lock").read_text()))
    for name, version in pins(pyproject).items():
        assert lock.get(name) == version, f"{name}=={version} in pyproject.toml, {lock.get(name)} in uv.lock"


def test_a_hand_edited_pin_is_caught() -> None:
    pyproject = tomllib.loads((CLI / "pyproject.toml").read_text().replace("httpx==0.29.0", "httpx==0.29.1"))
    lock = locked(tomllib.loads((CLI / "uv.lock").read_text()))
    assert any(lock.get(name) != version for name, version in pins(pyproject).items())


def test_required_uv_version_matches_versions_env() -> None:
    required = tomllib.loads((CLI / "pyproject.toml").read_text())["tool"]["uv"]["required-version"]
    pinned = next(
        line.split("=", 1)[1].strip()
        for line in (CLI.parent / "versions.env").read_text().splitlines()
        if line.startswith("UV_VERSION=")
    )
    assert required == f"=={pinned}", f"cli/pyproject.toml requires uv {required}, versions.env pins {pinned}"


def test_licence_matches_the_repository() -> None:
    licence = tomllib.loads((CLI / "pyproject.toml").read_text())["project"]["license"]
    assert licence == "MIT"
    assert (CLI.parent / "LICENSE").read_text().startswith("MIT License")


def test_dev_tools_match_the_shared_tools_project() -> None:
    shared = tomllib.loads((CLI.parent / "tools" / "pyproject.toml").read_text())["project"]["dependencies"]
    dev = tomllib.loads((CLI / "pyproject.toml").read_text())["dependency-groups"]["dev"]
    for tool in ("ruff", "mypy"):
        assert next(d for d in dev if d.startswith(tool + "==")) == next(d for d in shared if d.startswith(tool + "=="))


def test_tests_pass_offline() -> None:
    with pytest.raises(NetworkBlocked):
        socket.create_connection(("ghcr.io", 443), timeout=1)
    with pytest.raises(NetworkBlocked):
        socket.socket().connect(("127.0.0.1", 8180))
    with pytest.raises(NetworkBlocked):
        socket.getaddrinfo("api.openchoreo.localhost", 8180)
