"""The printed table, the RESULT line and the run report of `just verify` and `just prove-capstone`
(add-capstone-demo design D1 and D14).

Output ends with the rubric block, then exactly one `RESULT:` line, then `report: <path>`. The
report directory `.evidence/capstone/<UTC timestamp>-<kind>/` holds report.json (one record per
check) and report.md (the same text that was printed); `.evidence/capstone/latest` links to it.
"""

from __future__ import annotations

import json
import os
import pathlib
from collections.abc import Sequence
from typing import Any

import caplib
from caplib import Row, redact
from catalogue import RubricLine, render_rubric


def counts(rows: Sequence[Row]) -> dict[str, int]:
    """Row counts for the RESULT line; WARN never fails a run and counts as a pass."""
    result = {"pass": 0, "fail": 0, "skip": 0, "manual": 0}
    for row in rows:
        key = "pass" if row.status == "warn" else row.status
        result[key] += 1
    return result


def result_line(rows: Sequence[Row], layers: int, seconds: float) -> str:
    c = counts(rows)
    verdict = "FAIL" if c["fail"] else "PASS"
    return (
        f"RESULT: {verdict}  {layers} layers, {len(rows)} checks: {c['pass']} pass, {c['fail']} fail, "
        f"{c['skip']} skip, {c['manual']} manual ({caplib.duration(seconds)})"
    )


def table(rows: Sequence[Row]) -> str:
    width = max([len(row.check) for row in rows] + [20])
    lines = [f"{'STATUS':<7} {'CHECK':<{width}}  {'TIME':>7}  DETAIL"]
    layer = None
    for row in rows:
        if row.layer != layer:
            layer = row.layer
        detail = redact(row.detail).replace("\n", " ")
        if not row.declared:
            detail = ("(undeclared) " + detail).strip()
        lines.append(f"{row.status.upper():<7} {row.check:<{width}}  {caplib.duration(row.seconds):>7}  {detail}".rstrip())
    return "\n".join(lines)


def render(
    rows: Sequence[Row],
    rubric: Sequence[RubricLine],
    layers: int,
    seconds: float,
    footer: Sequence[str] = (),
) -> str:
    parts = [table(rows), ""]
    parts.extend(footer)
    if footer:
        parts.append("")
    if rubric:
        parts.append(render_rubric(rubric))
    parts.append(result_line(rows, layers, seconds))
    return "\n".join(parts)


def write(
    kind: str,
    text: str,
    rows: Sequence[Row],
    rubric: Sequence[RubricLine],
    meta: dict[str, Any],
    base: pathlib.Path | None = None,
) -> pathlib.Path:
    """Write report.json and report.md, point `latest` at them and return the directory."""
    base = base or caplib.EVIDENCE_DIR
    directory = base / f"{caplib.stamp()}-{kind}"
    suffix = 1
    while directory.exists():
        suffix += 1
        directory = base / f"{caplib.stamp()}-{kind}-{suffix}"
    directory.mkdir(parents=True)
    document = {
        "v": 1,
        "kind": kind,
        **meta,
        "result": "FAIL" if any(r.status == "fail" for r in rows) else "PASS",
        "counts": counts(rows),
        "rows": [dict(r.to_json(), detail=redact(r.detail)) for r in rows],
        "rubric": [line.to_json() for line in rubric],
    }
    (directory / "report.json").write_text(json.dumps(document, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")
    (directory / "report.md").write_text(
        f"# Capstone {kind} report\n\n```text\n{redact(text, limit=0)}\n```\n", encoding="utf-8"
    )
    latest = base / "latest"
    try:
        if latest.is_symlink() or latest.exists():
            latest.unlink()
        os.symlink(directory.name, latest)
    except OSError:
        pass
    return directory
