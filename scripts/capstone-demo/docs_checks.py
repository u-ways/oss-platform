"""Offline consistency checks of the capstone documents (add-capstone-demo design D11, D12 and D13),
shared by `just check-capstone` and the `docs` verify layer, plus `render-capstone` and the
masterplan stamp that `just export-diagrams` writes.
"""

from __future__ import annotations

import hashlib
import pathlib
import re
import shutil
import xml.etree.ElementTree as ET
from collections.abc import Callable, Sequence

import caplib
import catalogue
import registry
from caplib import ROOT, CheckFailed, RowWriter

DOCS = ROOT / "docs"
DIAGRAM = DOCS / "masterplan.drawio"
STAMP = DOCS / "masterplan.drawio.sha256"
DEMO_SCRIPT = DOCS / "demo-script.md"
RETROSPECTIVE = DOCS / "retrospective.md"
OPERATOR_GUIDE = DOCS / "capstone-demo.md"
ADR_NAME = "prove-the-platform-with-verify-and-prove"
PAGE_IDS = ("page-1", "platform-planes", "build-roadmap", "capstone-proof")
DEMO_BUDGET = 600
NEXT_STEPS = {
    "GitOps": re.compile(r"gitops", re.I),
    "admission data from scanner output": re.compile(r"scanner", re.I),
    "the OpenChoreo build plane": re.compile(r"build plane", re.I),
}
QUESTIONS = ("Q1", "Q2", "Q3", "Q4", "Q5", "Q6")


def recipes() -> list[str]:
    """The root justfile's recipes, or nothing when just is missing (the checks then skip them)."""
    if not shutil.which("just"):
        return []
    result = caplib.run(["just", "--justfile", str(ROOT / "justfile"), "--summary"], timeout=60)
    return result.stdout.split() if result.ok else []


# --- catalogue and matrix ----------------------------------------------------------------------------


def catalogue_valid() -> str:
    reg = registry.load()
    cat = catalogue.load()
    problems = catalogue.validate(cat, reg, recipes())
    if problems:
        raise CheckFailed("verify/catalogue.toml: " + "; ".join(problems))
    return f"{len(cat.items)} items, rubric 50/30/20"


def registry_valid() -> str:
    reg = registry.load()
    known = set(recipes())
    missing = [f"{layer.id}: just {layer.command[1]}" for layer in reg.layers
               if layer.command[:1] == ("just",) and known and layer.command[1] not in known]
    if missing:
        raise CheckFailed("verify/layers.toml names recipes that do not exist: " + ", ".join(missing))
    return f"{len(reg.layers)} layers"


def matrix_current() -> str:
    drift = catalogue.matrix_drift(catalogue.load())
    if drift:
        raise CheckFailed(drift)
    return "docs/capstone.md matches verify/catalogue.toml"


def render_main(args: Sequence[str]) -> int:
    cat = catalogue.load()
    problems = catalogue.validate(cat, registry.load(), recipes())
    if problems:
        caplib.log("error: verify/catalogue.toml: " + "; ".join(problems))
        return 1
    document = catalogue.CAPSTONE_DOC.read_text(encoding="utf-8")
    updated = catalogue.splice(document, catalogue.render_matrix(cat))
    if updated != document:
        catalogue.CAPSTONE_DOC.write_text(updated, encoding="utf-8")
        print("updated docs/capstone.md")
    else:
        print("docs/capstone.md is current")
    return 0


# --- demo script ----------------------------------------------------------------------------------------


def demo_rows(text: str) -> list[list[str]]:
    rows = []
    for line in text.splitlines():
        if not line.startswith("| `"):
            continue
        rows.append([cell.strip() for cell in line.strip().strip("|").split("|")])
    return rows


def demo_script_consistent(path: pathlib.Path = DEMO_SCRIPT) -> str:
    import demo

    if not path.exists():
        raise CheckFailed(f"{caplib.rel(path)} is missing")
    rows = demo_rows(path.read_text(encoding="utf-8"))
    problems = []
    total = 0
    seen = []
    for cells in rows:
        if len(cells) < 5:
            problems.append(f"row {cells[0]} has {len(cells)} cells, want 5")
            continue
        step = cells[0].strip("`")
        seen.append(step)
        if step not in demo.STEPS:
            problems.append(f"step {step} is not listed by just run-demo")
        try:
            total += int(cells[1])
        except ValueError:
            problems.append(f"step {step} has no budget in seconds")
        if f"just run-demo {step}" not in cells[2]:
            problems.append(f"step {step} does not run just run-demo {step}")
        if step in demo.LIVE_STEPS and cells[4] in ("", "-", "—"):
            problems.append(f"live step {step} has no fallback")
    for step in demo.TIMED_STEPS:
        if step not in seen:
            problems.append(f"step {step} of just run-demo is not in the script")
    if total > DEMO_BUDGET:
        problems.append(f"the budgets add up to {total} s, more than {DEMO_BUDGET} s")
    if problems:
        raise CheckFailed("; ".join(problems))
    return f"{len(rows)} steps, {total} s"


# --- retrospective ----------------------------------------------------------------------------------------


def sections(text: str) -> dict[str, str]:
    found: dict[str, str] = {}
    current = None
    for line in text.splitlines():
        if line.startswith("## "):
            current = line[3:].strip()
            found[current] = ""
        elif current is not None:
            found[current] += line + "\n"
    return found


def bullet_items(body: str) -> list[str]:
    """The top-level bullets of a section, each with its indented continuation lines joined."""
    items: list[str] = []
    for line in body.splitlines():
        if line.startswith("- "):
            items.append(line)
        elif items and line.startswith("  ") and line.strip():
            items[-1] += " " + line.strip()
    return items


def retrospective_evidence(path: pathlib.Path = RETROSPECTIVE, known_checks: set[str] | None = None) -> str:
    if not path.exists():
        raise CheckFailed(f"{caplib.rel(path)} is missing")
    known = known_checks if known_checks is not None else registry.load().all_checks()
    parts = sections(path.read_text(encoding="utf-8"))
    problems = []
    for name in ("Went well", "Would change"):
        body = parts.get(name)
        if body is None:
            problems.append(f"section {name} is missing")
            continue
        bullets = bullet_items(body)
        if not bullets:
            problems.append(f"section {name} has no bullet")
        for bullet in bullets:
            linked = re.search(r"\]\([^)]+\)", bullet)
            ids = [c for c in re.findall(r"`([a-z0-9-]+\.[a-z0-9:._/-]+)`", bullet) if c in known]
            if not linked and not ids:
                problems.append(f"{name} bullet without a link to a check, file, ADR or pull request: {bullet[2:60]}…")
    steps = parts.get("Next steps", "")
    for label, pattern in NEXT_STEPS.items():
        if not pattern.search(steps):
            problems.append(f"next step missing: {label}")
    questions = parts.get("Capstone questions", "")
    for q in QUESTIONS:
        match = re.search(rf"^### {q}\b.*?\n(.*?)(?=^### |\Z)", questions, re.M | re.S)
        if not match or not match.group(1).strip():
            problems.append(f"discussion question {q} is missing or unanswered")
    if "Known limitations" not in parts:
        problems.append("section Known limitations is missing")
    if problems:
        raise CheckFailed("; ".join(problems))
    return "every claim links its evidence; three next steps and six questions answered"


# --- operator guide --------------------------------------------------------------------------------------


def operator_guide_complete(path: pathlib.Path = OPERATOR_GUIDE) -> str:
    """docs/capstone-demo.md names every capstone, golden-path, evidence and drill check (tasks 3.6, 5.4)."""
    if not path.exists():
        raise CheckFailed(f"{caplib.rel(path)} is missing")
    text = path.read_text(encoding="utf-8")
    reg = registry.load()
    missing = []
    for layer_id in ("capstone", "golden-path", "evidence", "drill", "golden-path-run"):
        layer = reg.get(layer_id)
        for check in layer.checks:
            if f"`{layer.full(check)}`" not in text:
                missing.append(layer.full(check))
    if missing:
        raise CheckFailed(f"{caplib.rel(path)} does not describe {', '.join(missing)}")
    return "every capstone, golden-path, evidence, golden-path-run and drill check is described"


def adr_present() -> str:
    adrs = sorted((DOCS / "adr").glob(f"[0-9][0-9][0-9]-{ADR_NAME}.md"))
    if not adrs:
        raise CheckFailed(f"docs/adr/NNN-{ADR_NAME}.md is missing")
    index = (DOCS / "adr" / "README.md").read_text(encoding="utf-8")
    if adrs[0].name not in index:
        raise CheckFailed(f"{adrs[0].name} is not listed in docs/adr/README.md")
    return caplib.rel(adrs[0])


# --- the masterplan --------------------------------------------------------------------------------------


def slug(name: str) -> str:
    return re.sub(r"[^a-z0-9]+", "-", name.lower()).strip("-")


def diagram_images(diagram: pathlib.Path) -> list[pathlib.Path]:
    root = ET.parse(diagram).getroot()
    base = diagram.stem
    return [diagram.parent / f"{base}-{slug(d.get('name', ''))}.png" for d in root.findall("diagram")]


def sha256(path: pathlib.Path) -> str:
    return hashlib.sha256(path.read_bytes()).hexdigest()


def stamp_text(diagram: pathlib.Path = DIAGRAM) -> str:
    files = [diagram, *diagram_images(diagram)]
    return "".join(f"{sha256(f)}  {f.name}\n" for f in files)


def stamp_main(args: Sequence[str]) -> int:
    STAMP.write_text(stamp_text(), encoding="utf-8")
    print(caplib.rel(STAMP))
    return 0


def page_labels(page: ET.Element) -> str:
    texts = []
    for cell in page.iter("mxCell"):
        texts.append(cell.get("value", ""))
    for obj in page.iter("object"):
        texts.append(obj.get("label", ""))
    for user in page.iter("UserObject"):
        texts.append(user.get("label", ""))
    text = " ".join(texts)
    text = re.sub(r"<[^>]+>", " ", text)
    return text.replace("&amp;", "&").replace("&nbsp;", " ")


def change_ids(root: pathlib.Path = ROOT) -> list[str]:
    changes = root / "openspec" / "changes"
    ids = [p.name for p in changes.iterdir() if p.is_dir() and p.name != "archive"] if changes.exists() else []
    archive = changes / "archive"
    if archive.exists():
        ids += [re.sub(r"^\d{4}-\d{2}-\d{2}-", "", p.name) for p in archive.iterdir() if p.is_dir()]
    return sorted(set(ids))


def masterplan_problems(
    diagram: pathlib.Path = DIAGRAM,
    stamp: pathlib.Path = STAMP,
    expected: dict[str, list[str]] | None = None,
) -> list[str]:
    problems: list[str] = []
    try:
        root = ET.parse(diagram).getroot()
    except (OSError, ET.ParseError) as exc:
        return [f"{caplib.rel(diagram)} is not well-formed XML: {exc}"]
    pages = root.findall("diagram")
    ids = [p.get("id", "") for p in pages]
    for page_id in PAGE_IDS:
        if page_id not in ids:
            problems.append(f"page id {page_id} is missing")
    for page in pages:
        name = page.get("id", "?")
        cells = list(page.iter("mxCell")) + [o for o in page.iter() if o.tag in ("object", "UserObject")]
        seen: dict[str, int] = {}
        for cell in cells:
            cid = cell.get("id")
            if cid:
                seen[cid] = seen.get(cid, 0) + 1
        dupes = sorted(c for c, n in seen.items() if n > 1)
        if dupes:
            problems.append(f"page {name}: duplicate cell ids {', '.join(dupes[:5])}")
        for cell in page.iter("mxCell"):
            if cell.get("edge") != "1":
                continue
            for end in ("source", "target"):
                ref = cell.get(end)
                if ref and ref not in seen:
                    edge = cell.get("id") or "?"
                    problems.append(f"page {name}: edge {edge} names missing {end} {ref}")
    images = diagram_images(diagram)
    missing = [caplib.rel(i) for i in images if not i.exists()]
    if missing:
        problems.append(f"images missing: {', '.join(missing)}; run just export-diagrams")
    else:
        digests: dict[str, str] = {}
        for image in images:
            digest = sha256(image)
            if digest in digests:
                problems.append(f"{image.name} and {digests[digest]} are identical (draw.io rendered one page twice)")
            digests[digest] = image.name
    extra = sorted(set(diagram.parent.glob(f"{diagram.stem}-*.png")) - set(images))
    if extra:
        problems.append(f"images without a page: {', '.join(p.name for p in extra)}")
    if not missing:
        if not stamp.exists() or stamp.read_text(encoding="utf-8") != stamp_text(diagram):
            problems.append(f"{caplib.rel(stamp)} does not match the diagram and its images; run just export-diagrams")
    by_id = {p.get("id", ""): p for p in pages}
    for page_id, labels in (expected if expected is not None else expected_labels()).items():
        if page_id not in by_id:
            continue
        page = by_id[page_id]
        text = page_labels(page)
        absent = [label for label in labels if label not in text]
        if absent:
            problems.append(f"page {page_id} lacks {', '.join(absent)}")
    return problems


def expected_labels() -> dict[str, list[str]]:
    settings = caplib.load_settings()
    versions = caplib.read_versions()
    reg = registry.load()
    return {
        "page-1": [settings.app, f"team {settings.team}"],
        "platform-planes": [versions[k] for k in settings.masterplan_version_keys if k in versions],
        "build-roadmap": change_ids(),
        "capstone-proof": reg.ids,
    }


def masterplan_current() -> str:
    problems = masterplan_problems()
    if problems:
        raise CheckFailed("; ".join(problems))
    return f"{len(PAGE_IDS)} pages, stamp matches"


# --- entry points ----------------------------------------------------------------------------------------


def layer_checks() -> list[tuple[str, Callable[[], str]]]:
    return [
        ("matrix-current", lambda: (catalogue_valid(), matrix_current())[1]),
        ("demo-script-consistent", demo_script_consistent),
        ("retrospective-evidence", retrospective_evidence),
        ("masterplan-current", masterplan_current),
        ("adr-present", adr_present),
    ]


def check_main(args: Sequence[str]) -> int:
    """`just check-capstone`'s document checks: one PASS or FAIL line each."""
    from checks import run_checks

    checks = [
        ("registry", registry_valid),
        ("catalogue", catalogue_valid),
        ("matrix", matrix_current),
        ("operator-guide", operator_guide_complete),
        ("demo-script", demo_script_consistent),
        ("retrospective", retrospective_evidence),
        ("masterplan", masterplan_current),
        ("adr", adr_present),
    ]
    wanted = list(args)
    if wanted:
        unknown = [w for w in wanted if w not in dict(checks)]
        if unknown:
            raise caplib.UsageError(f"unknown check(s) {', '.join(unknown)}; one of {', '.join(n for n, _ in checks)}")
        checks = [c for c in checks if c[0] in wanted]
    return run_checks(RowWriter(path=""), checks)
