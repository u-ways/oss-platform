"""The published snapshot (design D2 and D6 of add-team-tenancy).

The source ConfigMap oss-platform-teams/teams-source holds the canonical snapshot under one key,
annotated with its SHA-256. The checks run in a fixed order and the first failure is the reason
the pass stops: source-unavailable (no ConfigMap or no key), source-unreadable (not JSON),
source-hash-mismatch, source-invalid (naming the team), source-empty. A stop means no create,
update or delete anywhere in that pass.
"""

from __future__ import annotations

import json
from collections.abc import Mapping
from dataclasses import dataclass, field
from typing import Any

from . import APPROVAL_ANNOTATION, SOURCE_HASH_ANNOTATION
from .config import Config
from .model import Team, ValidationError, parse_snapshot, sha256


@dataclass(frozen=True)
class Snapshot:
    teams: list[Team]
    hash: str
    approval: str = ""


@dataclass(frozen=True)
class SourceProblem:
    reason: str  # source-unavailable | source-unreadable | source-hash-mismatch | source-invalid | source-empty
    detail: str
    hash: str = ""
    problems: list[str] = field(default_factory=list)


def read(config_map: Mapping[str, Any] | None, cfg: Config) -> Snapshot | SourceProblem:
    """Check a source ConfigMap (None when it does not exist) in the D6 order."""
    where = f"{cfg.controller_namespace}/{cfg.source_config_map}"
    if config_map is None:
        return SourceProblem("source-unavailable", f"ConfigMap {where} does not exist")
    data = config_map.get("data") or {}
    raw = data.get(cfg.source_key)
    if not isinstance(raw, str):
        return SourceProblem("source-unavailable", f"ConfigMap {where} has no key {cfg.source_key}")
    actual = sha256(raw)
    try:
        value = json.loads(raw)
    except ValueError as err:
        return SourceProblem("source-unreadable", f"{cfg.source_key} is not JSON: {err}", actual)
    annotations = (config_map.get("metadata") or {}).get("annotations") or {}
    expected = annotations.get(SOURCE_HASH_ANNOTATION, "")
    if expected != actual:
        return SourceProblem(
            "source-hash-mismatch",
            f"the content's SHA-256 is {actual}, the annotation {SOURCE_HASH_ANNOTATION} says {expected or '(none)'}",
            actual,
        )
    try:
        teams = parse_snapshot(value)
    except ValidationError as err:
        return SourceProblem("source-invalid", "; ".join(err.problems), actual, err.problems)
    if not teams and not cfg.allow_empty_source:
        return SourceProblem("source-empty", "the snapshot lists no team; publishing an empty set is refused", actual)
    return Snapshot(teams, actual, str(annotations.get(APPROVAL_ANNOTATION, "")))


def from_text(text: str, cfg: Config) -> Snapshot | SourceProblem:
    """A snapshot given as text (plan --source -): checked like a published one with a matching hash."""
    data = {"data": {cfg.source_key: text}, "metadata": {"annotations": {SOURCE_HASH_ANNOTATION: sha256(text)}}}
    return read(data, cfg)
