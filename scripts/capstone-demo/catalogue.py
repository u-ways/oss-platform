"""The proof catalogue, verify/catalogue.toml, and what is generated from it (add-capstone-demo
design D11): the capstone map in docs/capstone.md and the rubric summary of `just verify`.

Every capstone item is one entry: its stable id, group, a short paraphrase (never the course's
text), the delivering changes, the code that implements it, the check ids that prove it, the
recipe that runs them and the expected output. Rubric lines carry points; the two understanding
lines are presenter-judged (`manual = true`).
"""

from __future__ import annotations

import dataclasses
import pathlib
import re
from collections.abc import Iterable, Mapping, Sequence
from typing import Any

from caplib import ROOT, VERIFY_DIR, Row, UsageError, load_toml, rel
from registry import Registry

BEGIN = "<!-- BEGIN GENERATED: capstone-matrix -->"
END = "<!-- END GENERATED: capstone-matrix -->"
CAPSTONE_DOC = ROOT / "docs" / "capstone.md"

SEEDED_IDS = (
    [f"AREA-{i}" for i in range(1, 7)]
    + [f"M8-{i}" for i in range(1, 10)]
    + [f"GRD-{i}" for i in range(1, 5)]
    + [f"GAP-{i}" for i in range(1, 6)]
    + [f"RUB-T{i}" for i in range(1, 6)]
    + [f"RUB-I{i}" for i in range(1, 4)]
    + ["RUB-U1", "RUB-U2"]
)
NEW_IDS = (
    ["RQ-api", "RQ-policy", "RQ-app"]
    + ["CL-rollouts", "CL-image", "CL-deploy", "CL-production", "CL-verify", "CL-bonus"]
    + ["OPT-auth", "OPT-tenancy", "OPT-scanner", "OPT-dashboard"]
    + ["PF-cluster", "PF-policy", "PF-api", "PF-dns", "PF-idp", "PF-origins"]
    + ["MVC-api", "MVC-policy", "MVC-rollout", "MVC-verify"]
    + ["OUT-vulnerable", "OUT-falco", "OUT-api", "OUT-cli", "OUT-automation", "OUT-ui"]
    + [f"MOD-M{i}" for i in range(1, 9)]
)
REQUIRED_IDS = tuple(SEEDED_IDS + NEW_IDS)
RUBRIC_POINTS = {
    "RUB-T1": 15, "RUB-T2": 10, "RUB-T3": 10, "RUB-T4": 10, "RUB-T5": 5,
    "RUB-I1": 15, "RUB-I2": 10, "RUB-I3": 5,
    "RUB-U1": 10, "RUB-U2": 10,
}
RUBRIC_TOTALS = {"technical": 50, "integration": 30, "understanding": 20}
GROUPS = {
    "requirement": "Capstone requirements",
    "checklist": "Submission checklist",
    "optional": "Optional extensions",
    "preflight": "Pre-flight",
    "mvc": "Minimum viable capstone",
    "area": "Requirement areas",
    "rubric": "Rubric",
    "success": "Success checklist (module 8)",
    "guardrail": "Module 2 and 3 guardrails",
    "output": "Expected outputs",
    "module": "Modules",
    "gap": "Closed gaps",
}
PROOF_LAYERS = ("golden-path-run", "team-lifecycle", "drill")


@dataclasses.dataclass(frozen=True)
class Item:
    id: str
    group: str
    item: str
    source: str
    delivered_by: tuple[str, ...]
    code: tuple[str, ...]
    checks: tuple[str, ...]
    recipe: str
    expected: str
    points: int
    rubric: str
    manual: bool
    note: str


@dataclasses.dataclass(frozen=True)
class Catalogue:
    items: tuple[Item, ...]

    def get(self, item_id: str) -> Item:
        for item in self.items:
            if item.id == item_id:
                return item
        raise KeyError(item_id)

    @property
    def rubric(self) -> list[Item]:
        return [item for item in self.items if item.group == "rubric"]


def _strings(value: Any, where: str, key: str) -> tuple[str, ...]:
    if value is None:
        return ()
    if isinstance(value, str):
        return (value,)
    if not isinstance(value, list) or not all(isinstance(v, str) for v in value):
        raise UsageError(f"{where}: {key} must be a string or a list of strings")
    return tuple(value)


def parse(data: Mapping[str, Any], source: str = "verify/catalogue.toml") -> Catalogue:
    entries = data.get("item")
    if not isinstance(entries, list):
        raise UsageError(f"{source}: no [[item]] tables")
    items: list[Item] = []
    seen: set[str] = set()
    for index, entry in enumerate(entries, 1):
        if not isinstance(entry, dict) or not isinstance(entry.get("id"), str):
            raise UsageError(f"{source}: item {index} has no id")
        where = f"{source}: {entry['id']}"
        if entry["id"] in seen:
            raise UsageError(f"{where}: duplicate id")
        seen.add(entry["id"])
        group = entry.get("group")
        if group not in GROUPS:
            raise UsageError(f"{where}: unknown group {group!r}")
        for key in ("item", "source", "recipe", "expected"):
            if not isinstance(entry.get(key), str) or not entry.get(key):
                raise UsageError(f"{where}: {key} is missing")
        points = entry.get("points", 0)
        if not isinstance(points, int) or isinstance(points, bool) or points < 0:
            raise UsageError(f"{where}: points must be a whole number")
        items.append(
            Item(
                id=entry["id"],
                group=str(group),
                item=entry["item"],
                source=entry["source"],
                delivered_by=_strings(entry.get("delivered_by"), where, "delivered_by"),
                code=_strings(entry.get("code"), where, "code"),
                checks=_strings(entry.get("checks"), where, "checks"),
                recipe=entry["recipe"],
                expected=entry["expected"],
                points=points,
                rubric=str(entry.get("rubric", "")),
                manual=bool(entry.get("manual", False)),
                note=str(entry.get("note", "")),
            )
        )
    return Catalogue(tuple(items))


def load(path: pathlib.Path | None = None) -> Catalogue:
    path = path or VERIFY_DIR / "catalogue.toml"
    return parse(load_toml(path), rel(path))


def expand(check: str, registry: Registry) -> list[str]:
    """A check reference: `<layer>.<id>`, or `layer:<id>` for every declared check of a layer."""
    if check.startswith("layer:"):
        layer = registry.get(check.split(":", 1)[1])
        return list(layer.declared)
    return [check]


def recipe_names(recipe: str) -> list[str]:
    """The recipes a proving command names: every word after `just`."""
    return re.findall(r"(?:^|[^A-Za-z0-9_.-])just\s+([a-z][a-z0-9-]*)", recipe)


def validate(
    catalogue: Catalogue, registry: Registry, recipes: Iterable[str], root: pathlib.Path = ROOT
) -> list[str]:
    """Every problem `just check` reports for the catalogue (design D11)."""
    problems: list[str] = []
    ids = {item.id for item in catalogue.items}
    for required in REQUIRED_IDS:
        if required not in ids:
            problems.append(f"missing required id {required}")
    known = registry.all_checks()
    layer_ids = set(registry.ids)
    recipe_set = set(recipes)
    for item in catalogue.items:
        if not item.checks and not item.manual:
            problems.append(f"{item.id}: names no check id")
        for check in item.checks:
            if check.startswith("layer:"):
                if check.split(":", 1)[1] not in layer_ids:
                    problems.append(f"{item.id}: unknown layer {check.split(':', 1)[1]}")
            elif check not in known:
                problems.append(f"{item.id}: check {check} is not declared in verify/layers.toml")
        for path in item.code:
            if not (root / path.rstrip("/")).exists():
                problems.append(f"{item.id}: code path {path} does not exist")
        for name in recipe_names(item.recipe):
            if recipe_set and name not in recipe_set:
                problems.append(f"{item.id}: recipe {name} is not in the justfile")
        if item.group == "rubric":
            want = RUBRIC_POINTS.get(item.id)
            if want is None:
                problems.append(f"{item.id}: not a known rubric line")
            if item.rubric not in RUBRIC_TOTALS:
                problems.append(f"{item.id}: rubric must be one of {', '.join(RUBRIC_TOTALS)}")
        elif item.points:
            problems.append(f"{item.id}: only rubric lines carry points")
    for part, total in RUBRIC_TOTALS.items():
        got = sum(item.points for item in catalogue.rubric if item.rubric == part)
        if got != total:
            problems.append(f"rubric {part} totals {got} points, want {total}")
    return problems


# --- rubric ---------------------------------------------------------------------------------------


@dataclasses.dataclass(frozen=True)
class RubricLine:
    id: str
    title: str
    points: int
    status: str
    note: str

    def to_json(self) -> dict[str, Any]:
        return dataclasses.asdict(self)


def rubric(catalogue: Catalogue, registry: Registry, rows: Sequence[Row]) -> list[RubricLine]:
    """PASS when every mapped check passed, FAIL when any failed, NOT PROVEN when any was skipped,
    manual or not run; presenter-judged lines are MANUAL with their supporting checks (D11)."""
    by_id = {row.check: row for row in rows}
    lines: list[RubricLine] = []
    for item in catalogue.rubric:
        checks = [c for ref in item.checks for c in expand(ref, registry)]
        found = [by_id.get(c) for c in checks]
        statuses = [r.status if r else "not run" for r in found]
        if item.manual:
            support = ", ".join(f"{c} {s.upper()}" for c, s in zip(checks, statuses, strict=True))
            lines.append(RubricLine(item.id, item.item, item.points, "MANUAL", f"({support})" if support else ""))
            continue
        note = ""
        if any(s == "fail" for s in statuses):
            failed = [c for c, s in zip(checks, statuses, strict=True) if s == "fail"]
            status, note = "FAIL", f"({', '.join(failed[:3])}{' …' if len(failed) > 3 else ''})"
        elif all(s in ("pass", "warn") for s in statuses) and statuses:
            status = "PASS"
            proofs = sorted({r.detail.split(":", 1)[0] for r in found if r and r.detail.startswith("proof ")})
            if proofs:
                note = f"({proofs[-1]})"
        else:
            status = "NOT PROVEN"
            if any(c.split(".", 1)[0] in PROOF_LAYERS for c in checks):
                note = "(run just prove-capstone)"
            else:
                missing = [c for c, s in zip(checks, statuses, strict=True) if s not in ("pass", "warn")]
                note = f"({', '.join(missing[:3])}{' …' if len(missing) > 3 else ''})"
        lines.append(RubricLine(item.id, item.item, item.points, status, note))
    return lines


def render_rubric(lines: Sequence[RubricLine]) -> str:
    width = max([len(f"{line.title} ({line.id})") for line in lines] + [30])
    out = [f"{'Rubric':<{width + 2}}  points  status"]
    for line in lines:
        label = f"{line.title} ({line.id})"
        out.append(f"  {label:<{width}}  {line.points:<6}  {line.status}{' ' + line.note if line.note else ''}")
    return "\n".join(out)


# --- the capstone map --------------------------------------------------------------------------


def _cell(text: str) -> str:
    return text.replace("|", "\\|").replace("\n", " ").strip()


def _code(paths: Sequence[str]) -> str:
    links = []
    for path in paths:
        target = "../" + path
        links.append(f"[`{path}`]({target})")
    return ", ".join(links) or "—"


def _checks(checks: Sequence[str]) -> str:
    return ", ".join(f"`{c}`" for c in checks) or "—"


def render_matrix(catalogue: Catalogue) -> str:
    """The generated map: one table per group, with the ID and Delivered by columns that
    scripts/check-docs.sh reads, and no status column."""
    parts = [BEGIN, ""]
    for group, title in GROUPS.items():
        items = [item for item in catalogue.items if item.group == group]
        if not items:
            continue
        parts.append(f"### {title}")
        parts.append("")
        if group == "rubric":
            parts.append("| ID | Capstone item | Points | Source | Delivered by | Code | Proof | Expected |")
            parts.append("| --- | --- | --- | --- | --- | --- | --- | --- |")
        else:
            parts.append("| ID | Capstone item | Source | Delivered by | Code | Proof | Expected |")
            parts.append("| --- | --- | --- | --- | --- | --- | --- |")
        for item in items:
            delivered = ", ".join(f"`{d}`" for d in item.delivered_by) or "—"
            proof = f"`{item.recipe}`: {_checks(item.checks)}"
            if item.manual:
                proof += " (presenter-judged)"
            expected = item.expected + (f" {item.note}" if item.note else "")
            cells = [item.id, _cell(item.item)]
            if group == "rubric":
                cells.append(str(item.points))
            cells += [_cell(item.source), delivered, _code(item.code), _cell(proof), _cell(expected)]
            parts.append("| " + " | ".join(cells) + " |")
        parts.append("")
    parts.append(END)
    return "\n".join(parts)


def splice(document: str, matrix: str) -> str:
    """The document with the text between the markers replaced by the matrix."""
    start, end = document.find(BEGIN), document.find(END)
    if start < 0 or end < start:
        raise UsageError(f"docs/capstone.md has no {BEGIN} … {END} block")
    return document[:start] + matrix + document[end + len(END):]


def matrix_drift(catalogue: Catalogue, path: pathlib.Path = CAPSTONE_DOC) -> str | None:
    """None when the committed map equals the generated one, else the reason."""
    try:
        document = path.read_text(encoding="utf-8")
    except OSError:
        return f"{rel(path)} is missing"
    try:
        wanted = splice(document, render_matrix(catalogue))
    except UsageError as exc:
        return str(exc)
    if wanted != document:
        return f"{rel(path)} differs from the catalogue; run just render-capstone"
    return None
