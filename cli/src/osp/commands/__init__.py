"""The six commands. Each module exposes run(inv, options) -> int."""

import logging
from dataclasses import dataclass, field
from pathlib import Path

from osp import settings as settings_module
from osp import teams
from osp.deps import Deps
from osp.errors import OspError
from osp.logs import Masker
from osp.settings import Settings
from osp.teams import Team


@dataclass
class Invocation:
    """One run of osp: injected dependencies, the logger and the common options."""

    deps: Deps
    log: logging.Logger
    masker: Masker
    fmt: str
    platform_dir: str | None
    _checkout: Path | None = field(default=None, init=False)
    _settings: Settings | None = field(default=None, init=False)

    @property
    def colour(self) -> bool:
        env = self.deps.env
        return not env.get("NO_COLOR") and (self.deps.stdout_tty or bool(env.get("FORCE_COLOR")))

    def checkout(self) -> Path:
        if self._checkout is None:
            self._checkout = teams.find_checkout(self.platform_dir, self.deps.env, self.deps.cwd)
        return self._checkout

    def settings(self, *, need_checkout: bool = True) -> Settings:
        if self._settings is None:
            checkout: Path | None
            try:
                checkout = self.checkout()
            except OspError:
                if need_checkout:
                    raise
                checkout = None
            self._settings = settings_module.load(self.deps.env, checkout)
        return self._settings

    def teams(self) -> list[Team]:
        return teams.require_teams(self.checkout())

    def team(self, name: str, known: list[Team]) -> Team:
        for team in known:
            if team.name == name:
                return team
        names = ", ".join(t.name for t in known) or "none"
        raise OspError(f"unknown team {name!r}; known teams: {names}", hint="teams are declared in teams/*.yaml")

    def write(self, text: str) -> None:
        self.deps.stdout.write(text)
        self.deps.stdout.flush()
