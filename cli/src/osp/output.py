"""Data on stdout: fixed-width tables, one JSON document per command, and dry-run plans (design D9)."""

import json
from collections.abc import Sequence
from dataclasses import dataclass, field
from typing import Any

MARKER_COLOURS = {"+": "\033[32m", "!": "\033[33m", "-": "\033[31m"}
RESET = "\033[0m"


@dataclass
class Row:
    """One step of a run: a plan row before it acts, a result row after."""

    step: str
    marker: str
    action: str
    kind: str
    target: str
    detail: str = ""
    result: str | None = None

    def document(self) -> dict[str, Any]:
        return {
            "marker": self.marker,
            "action": self.action,
            "kind": self.kind,
            "target": self.target,
            "detail": self.detail,
            "result": self.result,
        }


@dataclass
class RunReport:
    """What `app create` and `app owner set` print: a plan (dry run) or the results of a real run."""

    title: str
    app: str
    team: str
    namespace: str
    project: str
    dry_run: bool
    rows: list[Row] = field(default_factory=list)
    waits: list[str] = field(default_factory=list)
    blocking: list[str] = field(default_factory=list)
    hints: list[str] = field(default_factory=list)
    links: dict[str, str] = field(default_factory=dict)
    next_steps: list[str] = field(default_factory=list)

    def changes(self) -> list[Row]:
        return [row for row in self.rows if row.marker]

    def document(self) -> dict[str, Any]:
        rows = self.changes() if self.dry_run else self.rows
        return {
            "app": self.app,
            "team": self.team,
            "namespace": self.namespace,
            "project": self.project,
            "dryRun": self.dry_run,
            "steps": [row.document() for row in rows],
            "links": dict(self.links),
        }


def to_json(document: object) -> str:
    return json.dumps(document, indent=2, sort_keys=True) + "\n"


def table(headers: Sequence[str], rows: Sequence[Sequence[str]]) -> str:
    """Columns padded to their widest cell, two spaces apart, no trailing spaces."""
    widths = [len(h) for h in headers]
    for row in rows:
        for i, cell in enumerate(row):
            widths[i] = max(widths[i], len(cell))
    lines = []
    for row in [list(headers), *[list(r) for r in rows]]:
        cells = [cell.ljust(widths[i]) for i, cell in enumerate(row)]
        lines.append("  ".join(cells).rstrip())
    return "\n".join(lines) + "\n"


def _count_line(rows: Sequence[Row], waits: Sequence[str]) -> str:
    create = sum(1 for r in rows if r.marker == "+")
    change = sum(1 for r in rows if r.marker == "!")
    delete = sum(1 for r in rows if r.marker == "-")
    line = f"Plan: {create} to create, {change} to change, {delete} to delete."
    if waits:
        line += " Waits: " + ", ".join(waits) + "."
    return line


def plan_text(report: RunReport, colour: bool) -> str:
    rows = report.changes()
    out = [report.title]
    if rows:
        widths = [max(len(r.action) for r in rows), max(len(r.kind) for r in rows), max(len(r.target) for r in rows)]
        for r in rows:
            marker = f"{MARKER_COLOURS[r.marker]}{r.marker}{RESET}" if colour else r.marker
            cells = [r.action.ljust(widths[0]), r.kind.ljust(widths[1]), r.target.ljust(widths[2]), r.detail]
            out.append(f"{marker} " + "  ".join(cells).rstrip())
        out.append(_count_line(rows, report.waits))
    elif not report.blocking:
        out.append("No changes.")
    out.extend(f"Blocked: {message}" for message in report.blocking)
    return "\n".join(out) + "\n"


def result_text(report: RunReport) -> str:
    body = table(["STEP", "TARGET", "RESULT"], [[r.kind, r.target, r.result or ""] for r in report.rows])
    lines = [report.title, body.rstrip("\n")]
    lines.extend(f"{name}: {url}" for name, url in report.links.items())
    lines.extend(f"next: {text}" for text in report.next_steps)
    return "\n".join(lines) + "\n"


def report_text(report: RunReport, colour: bool) -> str:
    return plan_text(report, colour) if report.dry_run else result_text(report)
