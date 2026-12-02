"""The team model (design D12-D14 of add-team-tenancy): field rules, defaults, canonical JSON, hash.

teams/team.schema.json states the same rules as a JSON Schema; a unit test runs both over the
shared fixtures and fails if they disagree. Every error names the file (when known), the field and
the rule, so `just validate-teams` and the controller's `source-invalid` reason read the same.
"""

from __future__ import annotations

import hashlib
import json
import re
from collections.abc import Iterable, Mapping
from dataclasses import dataclass, field
from typing import Any

SCHEMA_VERSION = 1

NAME_RULE = "2-24 lower-case letters, digits and single hyphens, starting with a letter and ending with a letter or digit"
NAME_RE = re.compile(r"^[a-z][a-z0-9]*(-[a-z0-9]+)*$")
HANDLE_RULE = "a GitHub handle without '@': 1-39 letters, digits and single inner hyphens"
HANDLE_RE = re.compile(r"^[A-Za-z0-9](?:[A-Za-z0-9]|-(?=[A-Za-z0-9])){0,38}$")
MEMBER_RULE = "1-128 characters of letters, digits and ._%+@-"
MEMBER_RE = re.compile(r"^[A-Za-z0-9._%+@-]{1,128}$")
CPU_RULE = 'cores ("2", "0.5") or millicores ("500m")'
CPU_RE = re.compile(r"^([0-9]+(\.[0-9]+)?|[0-9]+m)$")
MEMORY_RULE = 'whole Mi or Gi ("512Mi", "8Gi")'
MEMORY_RE = re.compile(r"^[0-9]+(Mi|Gi)$")

TEAM_FIELDS = ("name", "displayName", "description", "codeowners", "members", "quota")
QUOTA_DEFAULTS: dict[str, str | int] = {"cpu": "8", "memory": "16Gi", "pods": 60, "projects": 10, "components": 20}
QUOTA_RANGES = {"pods": (1, 200), "projects": (1, 50), "components": (1, 100)}


@dataclass(frozen=True)
class Quota:
    """The per-cell (cpu, memory, pods) and per-team (projects, components) limits."""

    cpu: str = "8"
    memory: str = "16Gi"
    pods: int = 60
    projects: int = 10
    components: int = 20

    def to_dict(self) -> dict[str, Any]:
        return {"cpu": self.cpu, "memory": self.memory, "pods": self.pods, "projects": self.projects, "components": self.components}


@dataclass(frozen=True)
class Team:
    name: str
    display_name: str
    codeowners: tuple[str, ...]
    description: str = ""
    members: tuple[str, ...] = ()
    quota: Quota = field(default_factory=Quota)

    def to_dict(self) -> dict[str, Any]:
        """The team's canonical form: every field, members sorted, the effective quota."""
        return {
            "name": self.name,
            "displayName": self.display_name,
            "description": self.description,
            "codeowners": list(self.codeowners),
            "members": sorted(self.members),
            "quota": self.quota.to_dict(),
        }


class ValidationError(Exception):
    """One or more rule violations, one message per line."""

    def __init__(self, problems: list[str]) -> None:
        super().__init__("\n".join(problems))
        self.problems = problems


def _prefix(file: str | None, fieldname: str) -> str:
    return f"{file}: {fieldname}" if file else fieldname


def _is_int(value: object) -> bool:
    return isinstance(value, int) and not isinstance(value, bool)


def _check_list(
    doc: Mapping[str, Any], key: str, file: str | None, pattern: re.Pattern[str], rule: str, problems: list[str]
) -> tuple[str, ...]:
    where = _prefix(file, key)
    value = doc.get(key)
    if not isinstance(value, list):
        problems.append(f"{where}: must be a list")
        return ()
    items: list[str] = []
    seen: set[str] = set()
    for item in value:
        if not isinstance(item, str) or not pattern.fullmatch(item):
            problems.append(f"{where}: {json.dumps(item)} is not {rule}")
            continue
        if item in seen:
            problems.append(f"{where}: {item} is listed twice")
            continue
        seen.add(item)
        items.append(item)
    return tuple(items)


def _check_quota(raw: object, file: str | None, problems: list[str]) -> Quota:
    if not isinstance(raw, dict):
        problems.append(f"{_prefix(file, 'quota')}: must be a mapping")
        return Quota()
    values: dict[str, Any] = dict(QUOTA_DEFAULTS)
    for key, value in raw.items():
        where = _prefix(file, f"quota.{key}")
        if key not in QUOTA_DEFAULTS:
            problems.append(f"{where}: unknown field (allowed: {', '.join(QUOTA_DEFAULTS)})")
        elif key == "cpu":
            if not isinstance(value, str) or not CPU_RE.fullmatch(value):
                problems.append(f"{where}: {json.dumps(value)} is not {CPU_RULE}; quote it in YAML")
            else:
                values[key] = value
        elif key == "memory":
            if not isinstance(value, str) or not MEMORY_RE.fullmatch(value):
                problems.append(f"{where}: {json.dumps(value)} is not {MEMORY_RULE}")
            else:
                values[key] = value
        else:
            low, high = QUOTA_RANGES[key]
            if isinstance(value, float) and value.is_integer():
                value = int(value)
            if not _is_int(value) or not low <= value <= high:
                problems.append(f"{where}: {json.dumps(value)} is not a whole number from {low} to {high}")
            else:
                values[key] = value
    return Quota(**values)


def parse_team(doc: object, file: str | None = None, expected_name: str | None = None) -> Team:
    """Validate one team document and return it with defaults applied, or raise ValidationError."""
    problems: list[str] = []
    if not isinstance(doc, dict):
        raise ValidationError([f"{file or 'team'}: a team file must be one YAML mapping"])
    for key in doc:
        if key not in TEAM_FIELDS:
            problems.append(f"{_prefix(file, str(key))}: unknown field (allowed: {', '.join(TEAM_FIELDS)})")

    name = doc.get("name")
    if not isinstance(name, str) or not 2 <= len(name) <= 24 or not NAME_RE.fullmatch(name):
        problems.append(f"{_prefix(file, 'name')}: {json.dumps(name)} is not {NAME_RULE}")
        name = ""
    elif expected_name is not None and name != expected_name:
        problems.append(f"{_prefix(file, 'name')}: {json.dumps(name)} must equal the file name: expected {expected_name}")

    display = doc.get("displayName")
    if not isinstance(display, str) or not 1 <= len(display) <= 64:
        problems.append(f"{_prefix(file, 'displayName')}: must be 1 to 64 characters")
        display = ""

    description = doc.get("description", "")
    if not isinstance(description, str) or len(description) > 256:
        problems.append(f"{_prefix(file, 'description')}: must be text of at most 256 characters")
        description = ""

    codeowners: tuple[str, ...] = ()
    if "codeowners" not in doc:
        problems.append(f"{_prefix(file, 'codeowners')}: is required: 1 to 10 entries, each {HANDLE_RULE}")
    else:
        codeowners = _check_list(doc, "codeowners", file, HANDLE_RE, HANDLE_RULE, problems)
        raw = doc.get("codeowners")
        if isinstance(raw, list) and not 1 <= len(raw) <= 10:
            problems.append(f"{_prefix(file, 'codeowners')}: must hold 1 to 10 entries, each {HANDLE_RULE}")

    members: tuple[str, ...] = ()
    if "members" in doc:
        members = _check_list(doc, "members", file, MEMBER_RE, MEMBER_RULE, problems)

    quota = _check_quota(doc["quota"], file, problems) if "quota" in doc else Quota()
    if problems:
        raise ValidationError(problems)
    return Team(
        name=name,
        display_name=display,
        description=description,
        codeowners=codeowners,
        members=tuple(sorted(members)),
        quota=quota,
    )


def parse_files(entries: Iterable[Mapping[str, Any]]) -> list[Team]:
    """Validate rendered team files ({"file": "payments.yaml", "document": {...}}): every rule, the
    file-name rule and unique names. Raise ValidationError with every problem found."""
    problems: list[str] = []
    teams: list[Team] = []
    seen: dict[str, str] = {}
    for entry in entries:
        file = str(entry.get("file", "team"))
        base = file.rsplit("/", 1)[-1]
        if not base.endswith(".yaml"):
            problems.append(f"{file}: team files must end in .yaml")
            continue
        try:
            team = parse_team(entry.get("document"), file, base[: -len(".yaml")])
        except ValidationError as err:
            problems.extend(err.problems)
            continue
        if team.name in seen:
            problems.append(f"{file}: name: {team.name} is already declared by {seen[team.name]}")
            continue
        seen[team.name] = file
        teams.append(team)
    if problems:
        raise ValidationError(problems)
    return sorted(teams, key=lambda t: t.name)


def snapshot_dict(teams: Iterable[Team]) -> dict[str, Any]:
    return {"schemaVersion": SCHEMA_VERSION, "teams": [t.to_dict() for t in sorted(teams, key=lambda t: t.name)]}


def canonical_json(value: object) -> str:
    """Sorted keys, no whitespace, UTF-8 characters kept: the bytes the hash covers."""
    return json.dumps(value, sort_keys=True, separators=(",", ":"), ensure_ascii=False)


def sha256(text: str) -> str:
    return hashlib.sha256(text.encode("utf-8")).hexdigest()


def render_snapshot(teams: Iterable[Team]) -> tuple[str, str]:
    """The canonical snapshot text and its SHA-256."""
    text = canonical_json(snapshot_dict(teams))
    return text, sha256(text)


def parse_snapshot(value: object) -> list[Team]:
    """Validate a published snapshot's parsed JSON and return its teams (raise ValidationError)."""
    if not isinstance(value, dict):
        raise ValidationError(["snapshot: must be a JSON object"])
    problems: list[str] = []
    if value.get("schemaVersion") != SCHEMA_VERSION:
        problems.append(f"snapshot: schemaVersion must be {SCHEMA_VERSION}")
    unknown = sorted(set(value) - {"schemaVersion", "teams"})
    if unknown:
        problems.append(f"snapshot: unknown field(s) {', '.join(unknown)}")
    raw_teams = value.get("teams")
    if not isinstance(raw_teams, list):
        problems.append("snapshot: teams must be a list")
        raise ValidationError(problems)
    teams: list[Team] = []
    seen: set[str] = set()
    for index, doc in enumerate(raw_teams):
        label = f"team {doc.get('name')}" if isinstance(doc, dict) and isinstance(doc.get("name"), str) else f"teams[{index}]"
        try:
            team = parse_team(doc, label)
        except ValidationError as err:
            problems.extend(err.problems)
            continue
        if team.name in seen:
            problems.append(f"{label}: name: {team.name} is listed twice")
            continue
        seen.add(team.name)
        teams.append(team)
    if problems:
        raise ValidationError(problems)
    return sorted(teams, key=lambda t: t.name)
