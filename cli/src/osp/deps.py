"""Everything a command touches outside its own code, injected so tests can replace it (design D10)."""

import logging
import os
import socket
import sys
import time
from collections.abc import Callable, Mapping
from dataclasses import dataclass, field
from pathlib import Path
from typing import IO, Any

from osp.ghcr import Ghcr, HttpGhcr
from osp.github import GhCli, GitHub, Runner, subprocess_runner
from osp.logs import Masker
from osp.openchoreo import HttpOpenChoreo, OpenChoreo, TokenSource
from osp.settings import Settings


class SystemClock:
    def now(self) -> float:
        return time.time()

    def sleep(self, seconds: float) -> None:
        time.sleep(seconds)


def system_resolve(host: str, port: int) -> list[tuple[str, int]]:
    """Every address a host name resolves to, in resolver order (as socket.create_connection tries them)."""
    infos = socket.getaddrinfo(host, port, type=socket.SOCK_STREAM)
    return [(str(info[4][0]), int(info[4][1])) for info in infos]


def system_connect(address: tuple[str, int], timeout: float) -> None:
    with socket.create_connection(address, timeout=timeout):
        return


@dataclass
class Deps:
    env: Mapping[str, str]
    cwd: Path
    home: Path
    stdout: IO[str]
    stderr: IO[str]
    stdout_tty: bool
    stderr_tty: bool
    clock: Any = field(default_factory=SystemClock)
    runner: Runner = subprocess_runner
    resolve: Callable[[str, int], list[tuple[str, int]]] = system_resolve
    connect: Callable[[tuple[str, int], float], None] = system_connect
    make_github: Callable[[Deps, Settings, Masker], GitHub] | None = None
    make_ghcr: Callable[[Deps, Settings], Ghcr] | None = None
    make_openchoreo: Callable[[Deps, Settings, Masker, logging.Logger], OpenChoreo] | None = None

    @classmethod
    def system(cls) -> Deps:
        return cls(
            env=dict(os.environ),
            cwd=Path.cwd(),
            home=Path.home(),
            stdout=sys.stdout,
            stderr=sys.stderr,
            stdout_tty=sys.stdout.isatty(),
            stderr_tty=sys.stderr.isatty(),
        )

    def github(self, settings: Settings, masker: Masker) -> GitHub:
        if self.make_github is not None:
            return self.make_github(self, settings, masker)
        return GhCli(self.runner, self.env, settings.github_owner, settings.template_repo, masker)

    def ghcr(self, settings: Settings) -> Ghcr:
        if self.make_ghcr is not None:
            return self.make_ghcr(self, settings)
        return HttpGhcr()

    def openchoreo(self, settings: Settings, masker: Masker, log: logging.Logger) -> OpenChoreo:
        if self.make_openchoreo is not None:
            return self.make_openchoreo(self, settings, masker, log)
        tokens = TokenSource(settings, self.home, self.runner, self.clock.now, masker, log)
        return HttpOpenChoreo(tokens, log)
