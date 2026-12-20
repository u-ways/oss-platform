"""`osp validate`: offline checks of the team fields osp reads and of an app repository's descriptors."""

from collections.abc import Mapping
from dataclasses import dataclass
from pathlib import Path

from osp import descriptors, output, teams
from osp.commands import Invocation
from osp.descriptors import DescriptorError
from osp.errors import OspError
from osp.settings import CATALOG_FILE, CODEOWNERS_FILE, WORKLOAD_FILE
from osp.teams import Diagnostic, Team


@dataclass(frozen=True)
class Options:
    app_dir: str | None


def check_catalog(path: Path, known: list[Team]) -> tuple[list[Diagnostic], Team | None]:
    text = path.read_text(encoding="utf-8")
    found: list[Diagnostic] = []
    try:
        doc = descriptors.load(text, CATALOG_FILE)
    except DescriptorError as exc:
        return [Diagnostic("ERROR", CATALOG_FILE, 1, exc.message)], None
    spec = doc.get("spec") if isinstance(doc, Mapping) else None
    owner = spec.get("owner") if isinstance(spec, Mapping) else None
    line = descriptors.line_of(spec, "owner") if owner is not None else 1
    prefix = "group:default/"
    if not isinstance(owner, str) or not owner.startswith(prefix):
        found.append(Diagnostic("ERROR", CATALOG_FILE, line, f"spec.owner must be {prefix}<team>, not {owner!r}"))
        return found, None
    name = owner.removeprefix(prefix)
    team = next((t for t in known if t.name == name), None)
    if team is None:
        names = ", ".join(t.name for t in known)
        found.append(
            Diagnostic("ERROR", CATALOG_FILE, line, f"spec.owner names the unknown team {name!r} (known: {names})")
        )
    return found, team


def check_codeowners(path: Path, team: Team | None) -> list[Diagnostic]:
    text = path.read_text(encoding="utf-8")
    found = [
        Diagnostic("ERROR", CODEOWNERS_FILE, line, message) for line, message in descriptors.default_rule_problems(text)
    ]
    current = descriptors.default_owners(text)
    if team is not None and current is not None and not found:
        owners, line = current
        wanted = teams.codeowner_handles(team)
        if [o.lower() for o in descriptors.dedupe(owners)] != [w.lower() for w in wanted]:
            found.append(
                Diagnostic(
                    "WARNING",
                    CODEOWNERS_FILE,
                    line,
                    f"the default rule lists {' '.join(owners) or 'nobody'}, "
                    f"but team {team.name} has {' '.join(wanted)}",
                )
            )
    return found


def check_workload(path: Path) -> list[Diagnostic]:
    def read_file(name: str) -> str | None:
        schema = (path.parent / name).resolve()
        if not schema.is_relative_to(path.parent.resolve()) or not schema.is_file():
            return None
        return schema.read_text(encoding="utf-8")

    try:
        parts = descriptors.convert_workload(path.read_text(encoding="utf-8"), "app", "issuer", "jwks", read_file)
    except DescriptorError as exc:
        return [Diagnostic("ERROR", WORKLOAD_FILE, exc.line, exc.message)]
    found = [Diagnostic("WARNING", WORKLOAD_FILE, 1, warning) for warning in parts.warnings]
    http = [name for name, endpoint in parts.endpoints.items() if endpoint.get("type") == "HTTP"]
    if len(http) != 1:
        found.append(
            Diagnostic(
                "WARNING", WORKLOAD_FILE, 1, f"the golden path expects exactly one HTTP endpoint, found {len(http)}"
            )
        )
    return found


def run(inv: Invocation, options: Options) -> int:
    known, diagnostics = teams.load_teams(inv.checkout())
    team_count = len(list((inv.checkout() / "teams").glob("*.yaml")))
    app_dir = Path(options.app_dir) if options.app_dir else inv.deps.cwd
    if not app_dir.is_absolute():
        app_dir = inv.deps.cwd / app_dir
    apps = 0
    catalog = app_dir / CATALOG_FILE
    if options.app_dir or catalog.is_file():
        team = None
        if catalog.is_file():
            apps += 1
            found, team = check_catalog(catalog, known)
            diagnostics += found
        else:
            diagnostics.append(Diagnostic("ERROR", CATALOG_FILE, 1, f"no {CATALOG_FILE} in {app_dir}"))
        if (app_dir / CODEOWNERS_FILE).is_file():
            apps += 1
            diagnostics += check_codeowners(app_dir / CODEOWNERS_FILE, team)
        if (app_dir / WORKLOAD_FILE).is_file():
            apps += 1
            diagnostics += check_workload(app_dir / WORKLOAD_FILE)
    errors = sum(1 for d in diagnostics if d.severity == "ERROR")
    warnings = len(diagnostics) - errors
    if inv.fmt == "json":
        inv.write(
            output.to_json(
                {
                    "diagnostics": [d.document() for d in diagnostics],
                    "teams": team_count,
                    "apps": apps,
                    "errors": errors,
                    "warnings": warnings,
                }
            )
        )
    else:
        lines = [d.text() for d in diagnostics]
        if diagnostics:
            lines.append(
                f"{errors} error(s) and {warnings} warning(s) in {team_count} team(s) and {apps} app descriptor(s)."
            )
        else:
            lines.append(f"No errors or warnings in {team_count} team(s) and {apps} app descriptor(s).")
        inv.write("\n".join(lines) + "\n")
    if errors:
        raise OspError(f"{errors} validation error(s)", step="validate", hint="fix the ERROR lines above")
    return 0
