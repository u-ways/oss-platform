"""`osp app list`: apps known to GitHub (by topic) and to OpenChoreo (osp-managed Components), merged."""

import logging
from dataclasses import dataclass
from typing import Any

from osp import output, teams
from osp.apps import is_ready
from osp.commands import Invocation
from osp.logs import event
from osp.openchoreo import Authz
from osp.settings import APP_TOPIC, MANAGED_BY_LABEL, MANAGED_BY_VALUE, SLUG_ANNOTATION


@dataclass(frozen=True)
class Options:
    team: str | None


@dataclass
class AppRow:
    app: str
    team: str | None
    repository: str | None = None
    component_type: str | None = None
    registered: bool | None = None
    environments: tuple[str, ...] = ()

    def document(self) -> dict[str, Any]:
        return {
            "app": self.app,
            "team": self.team,
            "namespace": teams.namespace(self.team) if self.team else None,
            "project": teams.project(self.team) if self.team else None,
            "componentType": self.component_type,
            "repository": self.repository,
            "registered": self.registered,
            "environments": list(self.environments),
        }


def run(inv: Invocation, options: Options) -> int:
    known = inv.teams()
    if options.team:
        inv.team(options.team, known)
    settings = inv.settings()
    gh = inv.deps.github(settings, inv.masker)
    oc = inv.deps.openchoreo(settings, inv.masker, inv.log)
    rows: dict[str, AppRow] = {}
    for repo in gh.list_app_repos(APP_TOPIC):
        owners = [t for t in (teams.team_from_topic(x) for x in repo.topics) if t]
        rows[repo.name] = AppRow(app=repo.name, team=owners[0] if owners else None, repository=repo.url)
    team_names = [t.name for t in known]
    decisions = oc.evaluate([Authz("component:view", teams.namespace(t), teams.project(t)) for t in team_names])
    readable = {name for name, allowed in zip(team_names, decisions, strict=True) if allowed}
    for name in team_names:
        if name not in readable:
            event(
                inv.log,
                logging.WARNING,
                "app.list.unreadable",
                f"{teams.namespace(name)} was not readable; its apps show registered unknown",
            )
            continue
        ns = teams.namespace(name)
        components = oc.list_resources(ns, "components", label_selector=f"{MANAGED_BY_LABEL}={MANAGED_BY_VALUE}")
        ready: dict[str, list[str]] = {}
        for binding in oc.list_resources(ns, "releasebindings"):
            spec = binding.get("spec") or {}
            component = (spec.get("owner") or {}).get("componentName")
            if component and is_ready(binding):
                ready.setdefault(str(component), []).append(str(spec.get("environment")))
        for component in components:
            app = str(component["metadata"]["name"])
            slug = ((component["metadata"].get("annotations") or {}).get(SLUG_ANNOTATION)) or ""
            row = rows.setdefault(
                app, AppRow(app=app, team=name, repository=f"https://github.com/{slug}" if slug else None)
            )
            if row.team is None:
                row.team = name
            if row.team != name:
                continue
            row.registered = True
            row.component_type = str(((component.get("spec") or {}).get("componentType") or {}).get("name") or "")
            row.environments = tuple(sorted(ready.get(app, []), key=_environment_order))
    for row in rows.values():
        if row.registered is None and row.team in readable:
            row.registered = False
    selected = sorted((r for r in rows.values() if not options.team or r.team == options.team), key=lambda r: r.app)
    if inv.fmt == "json":
        inv.write(output.to_json([r.document() for r in selected]))
        return 0
    table_rows = [
        [
            r.app,
            r.team or "-",
            teams.namespace(r.team) if r.team else "-",
            teams.project(r.team) if r.team else "-",
            {True: "yes", False: "no", None: "unknown"}[r.registered],
            ", ".join(r.environments) or "-",
            r.repository or "-",
        ]
        for r in selected
    ]
    inv.write(output.table(["APP", "TEAM", "NAMESPACE", "PROJECT", "REGISTERED", "DEPLOYED", "REPOSITORY"], table_rows))
    return 0


def _environment_order(name: str) -> tuple[int, str]:
    order = {"development": 0, "staging": 1, "production": 2}
    return order.get(name, 3), name
