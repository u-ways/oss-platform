"""Teams as code, read from the platform checkout under the team-tenancy contract (design D5).

osp reads only the flat fields it needs; full validation belongs to `just validate-teams`. Every name
osp derives from a team comes from one function here.
"""

from collections.abc import Mapping
from dataclasses import dataclass
from pathlib import Path
from typing import Any

from ruamel.yaml import YAML
from ruamel.yaml.error import YAMLError

from osp.errors import OspError
from osp.naming import handle_problem, team_name_problem
from osp.settings import LOGIN_RECIPE, TEAMS_APPLY_RECIPE, TEAMS_PLAN_RECIPE, TEAMS_STATUS_RECIPE

PROJECT_TYPE = "team-project"
PIPELINE = "default"
PUBLICATION_HINT = (
    f"check `{TEAMS_STATUS_RECIPE}`. After review and merge, the operator checks `{TEAMS_PLAN_RECIPE}` "
    f"from updated `main` and runs `{TEAMS_APPLY_RECIPE}` there only if the plan matches the reviewed change."
)
ACCESS_HINT = (
    f"{PUBLICATION_HINT} Wait for membership reconciliation. "
    f"Refresh `OSP_OPENCHOREO_TOKEN` if set, or unset it and run `{LOGIN_RECIPE}`."
)


@dataclass(frozen=True)
class Diagnostic:
    severity: str  # ERROR or WARNING
    file: str
    line: int
    message: str

    def document(self) -> dict[str, Any]:
        return {"severity": self.severity, "file": self.file, "line": self.line, "message": self.message}

    def text(self) -> str:
        return f"{self.severity} {self.file}:{self.line} {self.message}"


@dataclass(frozen=True)
class Team:
    name: str
    display_name: str
    codeowners: tuple[str, ...]
    description: str = ""
    members: tuple[str, ...] = ()  # identity-provider usernames; read only to explain missing access


def namespace(team: str) -> str:
    return f"team-{team}"


def project(team: str) -> str:
    return team


def portal_owner(team: str) -> str:
    """The owner the portal shows, set on the Component (team-tenancy "Derived names")."""
    return f"group:default/team-{team}"


def catalog_owner(team: str) -> str:
    """The template's owner form in catalog-info.yaml (platform-integration "Catalogue entity names the owning
    team")."""
    return f"group:default/{team}"


def topic(team: str) -> str:
    return f"team-{team}"


def team_from_topic(value: str) -> str | None:
    return value.removeprefix("team-") if value.startswith("team-") and len(value) > 5 else None


def team_from_namespace(value: str) -> str | None:
    return team_from_topic(value)


def codeowner_handles(team: Team) -> list[str]:
    return [f"@{handle}" for handle in team.codeowners]


def find_checkout(flag: str | None, env: Mapping[str, str], cwd: Path) -> Path:
    """--platform-dir, then OSP_PLATFORM_DIR, then the nearest ancestor holding teams/ and cli/pyproject.toml."""
    for source, value in (("--platform-dir", flag), ("OSP_PLATFORM_DIR", env.get("OSP_PLATFORM_DIR"))):
        if value:
            path = Path(value).expanduser()
            if not (path / "teams").is_dir():
                raise OspError(f"{source} {value} has no teams/ directory", hint="point it at an oss-platform checkout")
            return path.resolve()
    for candidate in [cwd, *cwd.parents]:
        if (candidate / "teams").is_dir() and (candidate / "cli" / "pyproject.toml").is_file():
            return candidate
    raise OspError(
        f"no oss-platform checkout found from {cwd}",
        hint="run osp inside a checkout, or pass --platform-dir or set OSP_PLATFORM_DIR",
    )


def _line(node: Any, key: str | None = None) -> int:
    """1-based line of a mapping key (or of the node itself) in a ruamel round-trip document."""
    try:
        if key is not None:
            return int(node.lc.key(key)[0]) + 1
        return int(node.lc.line) + 1
    except AttributeError, KeyError, TypeError:
        return 1


def load_yaml(text: str) -> Any:
    return YAML(typ="rt").load(text)


def parse_team(path: Path, display: str) -> tuple[Team | None, list[Diagnostic]]:
    """Read the fields osp needs from one team file; diagnostics carry the file's line numbers.

    A file with a readable name yields a Team even when it has problems, so duplicates are still found."""
    problems: list[Diagnostic] = []

    def error(line: int, message: str) -> None:
        problems.append(Diagnostic("ERROR", display, line, message))

    try:
        data = load_yaml(path.read_text(encoding="utf-8"))
    except (OSError, YAMLError) as exc:
        error(1, f"cannot read the team file: {exc}")
        return None, problems
    if not isinstance(data, Mapping):
        error(1, "a team file is a mapping of fields")
        return None, problems
    name = data.get("name")
    if not isinstance(name, str) or not name:
        error(1, "name is required")
        return None, problems
    problem = team_name_problem(name)
    if problem:
        error(_line(data, "name"), f"name {name!r}: {problem}")
    if name != path.stem:
        error(_line(data, "name"), f"name {name!r} must equal the file name {path.stem!r}")
    display_name = data.get("displayName")
    if not isinstance(display_name, str) or not display_name.strip():
        error(_line(data, "displayName") if "displayName" in data else 1, "displayName is required")
        display_name = name
    owners = data.get("codeowners")
    handles: list[str] = []
    if not isinstance(owners, list) or not owners:
        error(_line(data, "codeowners") if "codeowners" in data else 1, "codeowners needs at least one GitHub handle")
    else:
        for handle in owners:
            text = str(handle)
            handle_issue = handle_problem(text)
            if handle_issue:
                error(_line(data, "codeowners"), f"codeowners entry {text!r}: {handle_issue}")
            else:
                handles.append(text)
    description = data.get("description")
    members = data.get("members")
    team = Team(
        name=name,
        display_name=display_name,
        codeowners=tuple(handles),
        description=str(description or ""),
        members=tuple(str(m) for m in members) if isinstance(members, list) else (),
    )
    return team, problems


def load_teams(checkout: Path) -> tuple[list[Team], list[Diagnostic]]:
    """Every teams/*.yaml of the checkout, sorted by name, with diagnostics (duplicates reported on both files)."""
    teams: list[Team] = []
    diagnostics: list[Diagnostic] = []
    seen: dict[str, tuple[str, int]] = {}
    for path in sorted((checkout / "teams").glob("*.yaml")):
        display = f"teams/{path.name}"
        team, problems = parse_team(path, display)
        diagnostics.extend(problems)
        if team is None:
            continue
        line = _team_name_line(path)
        if team.name in seen:
            first_file, first_line = seen[team.name]
            message = f"team name {team.name!r} is declared in {first_file}:{first_line} and {display}:{line}"
            diagnostics.append(Diagnostic("ERROR", first_file, first_line, message))
            diagnostics.append(Diagnostic("ERROR", display, line, message))
            teams = [t for t in teams if t.name != team.name]
            continue
        seen[team.name] = (display, line)
        if not problems:
            teams.append(team)
    return sorted(teams, key=lambda t: t.name), diagnostics


def _team_name_line(path: Path) -> int:
    try:
        return _line(load_yaml(path.read_text(encoding="utf-8")), "name")
    except OSError, YAMLError:
        return 1


def require_teams(checkout: Path) -> list[Team]:
    """The checkout's teams, failing when any file osp reads is invalid."""
    teams, diagnostics = load_teams(checkout)
    errors = [d for d in diagnostics if d.severity == "ERROR"]
    if errors:
        raise OspError(
            "team files are invalid: " + "; ".join(d.text() for d in errors),
            hint="run `osp validate` and `just validate-teams`",
        )
    return teams
