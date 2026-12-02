"""Shared fixtures: no network, a scratch platform checkout and a World of fakes to run osp against."""

import io
import json
import shutil
import socket
from collections.abc import Iterator
from dataclasses import dataclass, field
from pathlib import Path
from typing import Any

import pytest
from fakes import FIXTURES, OWNER, FakeClock, FakeGhcr, FakeGitHub, FakeOpenChoreo, FakeRunner

from osp.__main__ import main
from osp.deps import Deps
from osp.github import Completed

REPO_ROOT = Path(__file__).resolve().parents[2]


class NetworkBlocked(RuntimeError):
    pass


def _blocked(*args: object, **kwargs: object) -> None:
    raise NetworkBlocked("the test suite runs offline: a test tried to open a network connection")


@pytest.fixture(autouse=True)
def no_network(monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.setattr(socket.socket, "connect", _blocked)
    monkeypatch.setattr(socket.socket, "connect_ex", _blocked)
    monkeypatch.setattr(socket, "create_connection", _blocked)
    monkeypatch.setattr(socket, "getaddrinfo", _blocked)


def make_checkout(root: Path) -> Path:
    """A scratch oss-platform checkout from the recorded fixtures (teams, port registry, versions)."""
    shutil.copytree(FIXTURES / "platform" / "teams", root / "teams")
    (root / "platform" / "foundation").mkdir(parents=True)
    shutil.copy(FIXTURES / "platform" / "ports.tsv", root / "platform" / "foundation" / "ports.tsv")
    (root / "cli").mkdir()
    (root / "cli" / "pyproject.toml").write_text('[project]\nname = "osp-cli"\n')
    (root / "versions.env").write_text("OPENCHOREO_VERSION=1.3.3\n")
    (root / "docs").mkdir()
    return root


@pytest.fixture
def checkout(tmp_path: Path) -> Path:
    return make_checkout(tmp_path / "oss-platform")


@dataclass
class Result:
    code: int
    out: str
    err: str

    def json(self) -> Any:
        return json.loads(self.out)

    def records(self) -> list[dict[str, Any]]:
        return [json.loads(line) for line in self.err.splitlines() if line.strip()]

    def last(self) -> dict[str, Any]:
        return self.records()[-1]


@dataclass
class World:
    checkout: Path
    clock: FakeClock = field(default_factory=FakeClock)
    env: dict[str, str] = field(default_factory=dict)
    runner: FakeRunner = field(default_factory=FakeRunner)
    cwd: Path | None = None
    home: Path | None = None

    def __post_init__(self) -> None:
        self.ghcr = FakeGhcr()
        self.github = FakeGitHub(self.clock, self.ghcr)
        self.oc = FakeOpenChoreo(self.clock)
        self.runner.answers[("gh", "--version")] = Completed(0, "gh version 2.102.0 (2026-09-30)\n", "")
        self.runner.answers[("occ", "version")] = Completed(0, "Version: 1.3.3\n", "")
        self.runner.answers[("ssh",)] = Completed(0, "", "")
        self.resolved: list[tuple[str, int]] = [("127.0.0.1", 8180)]
        self.listening: set[tuple[str, int]] = {("127.0.0.1", 8180)}

    def deps(self, stdout: io.StringIO, stderr: io.StringIO, *, tty: bool = False) -> Deps:
        def connect(address: tuple[str, int], timeout: float) -> None:
            if address not in self.listening:
                raise ConnectionRefusedError(address)

        return Deps(
            env={"OSP_PLATFORM_DIR": str(self.checkout), **self.env},
            cwd=self.cwd or self.checkout,
            home=self.home or self.checkout / "home",
            stdout=stdout,
            stderr=stderr,
            stdout_tty=tty,
            stderr_tty=tty,
            clock=self.clock,
            runner=self.runner,
            resolve=lambda host, port: list(self.resolved),
            connect=connect,
            make_github=lambda deps, settings, masker: self.github,
            make_ghcr=lambda deps, settings: self.ghcr,
            make_openchoreo=lambda deps, settings, masker, log: self.oc,
        )

    def run(self, *argv: str, tty: bool = False) -> Result:
        out, err = io.StringIO(), io.StringIO()
        code = main(list(argv), self.deps(out, err, tty=tty))
        return Result(code, out.getvalue(), err.getvalue())

    def create_app(self, name: str = "orders-api", team: str = "payments", *, public: bool = True) -> Result:
        """A full successful `osp app create` (the package is made public as soon as it exists)."""
        if public:
            self.ghcr.public.add(f"{OWNER}/{name}")
        return self.run("app", "create", name, "--team", team, "--format", "json")


@pytest.fixture
def world(checkout: Path) -> Iterator[World]:
    yield World(checkout)
