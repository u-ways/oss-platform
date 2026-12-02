"""`osp doctor`: read-only checks of tools, logins, tunnel, API and team access, each with a fix hint (design D13)."""

from collections.abc import Callable
from dataclasses import dataclass
from typing import Any
from urllib.parse import urlsplit

from osp import output, teams
from osp.commands import Invocation
from osp.errors import OspError
from osp.openchoreo import Authz, OpenChoreo
from osp.settings import (
    DESK_TOOLS_RECIPE,
    DOCTOR_BUDGET,
    DOCTOR_SSH_BUDGET,
    LOGIN_RECIPE,
    MIN_GH_VERSION,
    TEAMS_APPLY_RECIPE,
    TEAMS_STATUS_RECIPE,
    TUNNEL_RECIPE,
    Settings,
)


@dataclass(frozen=True)
class Options:
    pass


@dataclass
class CheckRow:
    name: str
    status: str  # ok, warn or fail
    detail: str
    hint: str = ""

    def document(self) -> dict[str, Any]:
        return {"name": self.name, "status": self.status, "detail": self.detail, "hint": self.hint}


def parse_version(text: str) -> tuple[int, ...] | None:
    for word in text.replace("v", " ").split():
        parts = word.split(".")
        if len(parts) >= 3 and all(p.isdigit() for p in parts[:3]):
            return tuple(int(p) for p in parts[:3])
    return None


class Doctor:
    def __init__(self, inv: Invocation) -> None:
        self.inv = inv
        self.rows: list[CheckRow] = []
        self.subject = ""

    def add(self, name: str, status: str, detail: str, hint: str = "") -> bool:
        self.rows.append(CheckRow(name, status, detail, hint if status != "ok" else ""))
        return status != "fail"

    def guarded(self, name: str, check: Callable[[], tuple[str, str, str]]) -> bool:
        try:
            status, detail, hint = check()
        except OspError as exc:
            return self.add(name, "fail", exc.message, exc.hint or "")
        return self.add(name, status, detail, hint)

    def run(self) -> list[CheckRow]:
        inv = self.inv
        runner = inv.deps.runner
        settings = inv.settings(need_checkout=False)
        gh_version = runner(["gh", "--version"], timeout=DOCTOR_BUDGET)
        found = parse_version(gh_version.stdout) if gh_version.returncode == 0 else None
        wanted = ".".join(map(str, MIN_GH_VERSION))
        if found and found >= MIN_GH_VERSION:
            self.add("gh", "ok", f"gh {'.'.join(map(str, found))}")
        else:
            self.add("gh", "fail", f"gh {wanted} or later is required", "install gh from https://cli.github.com")
        gh = inv.deps.github(settings, inv.masker)
        self.guarded("GitHub login", lambda: self._login(gh.login(), settings))
        self.guarded("template", lambda: self._template(gh.get_repo(settings.template_repo), settings))
        self.guarded("platform checkout", self._checkout)
        self._occ(settings)
        ssh = runner(
            ["ssh", "-o", "BatchMode=yes", "-o", "ConnectTimeout=5", settings.server, "true"], timeout=DOCTOR_SSH_BUDGET
        )
        if ssh.returncode == 0:
            self.add("server", "ok", f"ssh {settings.server} works")
        else:
            self.add("server", "warn", f"ssh {settings.server} failed", "check the tailnet and your ssh configuration")
        oc = inv.deps.openchoreo(settings, inv.masker, inv.log)
        if self._api(oc, settings):
            self._teams(oc)
        return self.rows

    def _login(self, login: str, settings: Settings) -> tuple[str, str, str]:
        if login.lower() == settings.github_owner.lower():
            return "ok", login, ""
        return (
            "fail",
            f"the token belongs to {login}, not {settings.github_owner}",
            (f"unset GH_TOKEN, or run `gh auth login` for {settings.github_owner}"),
        )

    def _template(self, repo: Any, settings: Settings) -> tuple[str, str, str]:
        if repo is not None and repo.is_template:
            return "ok", f"{settings.template_repo} is a template", ""
        return "fail", f"{settings.template_repo} is missing or not a template", "check OSP_TEMPLATE_REPO"

    def _checkout(self) -> tuple[str, str, str]:
        checkout = self.inv.checkout()
        known, diagnostics = teams.load_teams(checkout)
        errors = [d for d in diagnostics if d.severity == "ERROR"]
        if errors:
            return "fail", errors[0].text(), "run `osp validate`"
        return "ok", f"{checkout} ({len(known)} teams)", ""

    def _occ(self, settings: Settings) -> None:
        done = self.inv.deps.runner(["occ", "version"], timeout=DOCTOR_BUDGET)
        if done.returncode == 127:
            status = "warn" if settings.openchoreo_token else "fail"
            self.add("occ", status, "occ is not installed", f"run `{DESK_TOOLS_RECIPE}`")
            return
        text = (done.stdout + " " + done.stderr).strip()
        if settings.openchoreo_version in text:
            self.add("occ", "ok", f"occ {settings.openchoreo_version}")
        else:
            first = text.splitlines()[0] if text else "no version"
            self.add("occ", "warn", f"{first} (expected {settings.openchoreo_version})", f"run `{DESK_TOOLS_RECIPE}`")

    def _api(self, oc: OpenChoreo, settings: Settings) -> bool:
        parts = urlsplit(oc.url)
        host = parts.hostname or "localhost"
        port = parts.port or (443 if parts.scheme == "https" else 80)
        if port in settings.reserved_ports:
            return self.add(
                "API URL",
                "fail",
                f"{oc.url} uses the reserved workstation port {port}; the registry's port is {settings.registry_port}",
                "unset OSP_OPENCHOREO_URL, or point occ at the registry's port",
            )
        self.add("API URL", "ok", oc.url)
        if not self._tunnel(host, port):
            return False
        if not self.guarded("API identity", lambda: self._identity(oc)):
            return False
        health, ready = oc.probe("/health"), oc.probe("/ready")
        if (health, ready) != (200, 200):
            return self.add("API", "fail", f"/health {health}, /ready {ready}", "check the control plane on the server")
        self.add("API", "ok", "/health and /ready answer 200")
        version = oc.version()
        expected = ".".join(settings.openchoreo_version.split(".")[:2]) + "."
        if version.startswith(expected):
            self.add("API version", "ok", version)
        else:
            self.add(
                "API version",
                "warn",
                f"{version or 'unknown'} (expected {expected}x)",
                "osp is tested against that minor",
            )
        return self.guarded("authentication", lambda: self._authentication(oc))

    def _tunnel(self, host: str, port: int) -> bool:
        try:
            addresses = self.inv.deps.resolve(host, port)
        except OSError as exc:
            return self.add("tunnel", "fail", f"{host} does not resolve: {exc}", f"run `{TUNNEL_RECIPE}`")
        for address in addresses:
            try:
                self.inv.deps.connect(address, DOCTOR_BUDGET)
            except OSError:
                continue
            shown = f"[{address[0]}]:{address[1]}" if ":" in address[0] else f"{address[0]}:{address[1]}"
            return self.add("tunnel", "ok", f"{shown} accepts connections")
        return self.add("tunnel", "fail", f"nothing listens on {host}:{port}", f"run `{TUNNEL_RECIPE}`")

    def _identity(self, oc: OpenChoreo) -> tuple[str, str, str]:
        oc.verify()
        return "ok", "OpenChoreo protected-resource metadata", ""

    def _authentication(self, oc: OpenChoreo) -> tuple[str, str, str]:
        subject, expiry = oc.identity()
        oc.namespaces(1)
        self.subject = subject
        return "ok", f"subject {subject}, expires {expiry}", ""

    def _teams(self, oc: OpenChoreo) -> None:
        try:
            known = teams.require_teams(self.inv.checkout())
        except OspError:
            return
        requests = []
        for team in known:
            ns, project = teams.namespace(team.name), teams.project(team.name)
            requests += [Authz("component:create", ns, project), Authz("component:view", ns, project)]
        decisions = oc.evaluate(requests)
        publish = (
            f"publish the teams with `{TEAMS_APPLY_RECIPE}`, check `{TEAMS_STATUS_RECIPE}`, "
            f"then run `{LOGIN_RECIPE}` again so the token carries the new group"
        )
        rows = []
        for index, team in enumerate(known):
            write, read = decisions[2 * index], decisions[2 * index + 1]
            access = "write" if write else "read" if read else "none"
            ns = teams.namespace(team.name)
            try:
                missing = access != "none" and oc.get(ns, "projects", teams.project(team.name)) is None
            except OspError:
                missing = False
            if missing:
                rows.append(
                    CheckRow(
                        f"team {team.name}", "warn", f"{ns} or its project is missing", f"run `{TEAMS_APPLY_RECIPE}`"
                    )
                )
                continue
            member = self.subject.lower() in {m.lower() for m in team.members}
            if access == "none" and member:
                # Listed in the team file but without access: the team (or the membership) is not published yet,
                # or the token predates it.
                rows.append(
                    CheckRow(f"team {team.name}", "warn", f"access none in {ns}, but teams/ lists you", publish)
                )
                continue
            rows.append(CheckRow(f"team {team.name}", "ok", f"access {access} in {ns}"))
        if rows and not any(r.detail.startswith("access write") for r in rows):
            for row in rows:
                if row.status == "ok":
                    row.status, row.hint = (
                        "warn",
                        f"no team grants write access; add yourself to a team's members in teams/, then {publish}",
                    )
        self.rows.extend(rows)


def run(inv: Invocation, options: Options) -> int:
    rows = Doctor(inv).run()
    ok = not any(r.status == "fail" for r in rows)
    if inv.fmt == "json":
        inv.write(output.to_json({"checks": [r.document() for r in rows], "ok": ok}))
    else:
        inv.write(
            output.table(["CHECK", "STATUS", "DETAIL", "HINT"], [[r.name, r.status, r.detail, r.hint] for r in rows])
        )
    if not ok:
        failed = [r.name for r in rows if r.status == "fail"]
        raise OspError(
            f"doctor found {len(failed)} failing check(s): {', '.join(failed)}", step="doctor", hint=rows_hint(rows)
        )
    return 0


def rows_hint(rows: list[CheckRow]) -> str:
    return next((r.hint for r in rows if r.status == "fail" and r.hint), "see the hints above")
