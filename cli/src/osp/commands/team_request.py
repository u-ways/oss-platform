"""Live team commands share the workstation's checkout-specific, owner-only Teams API."""

import hashlib
import os
import stat
from dataclasses import dataclass
from typing import Any

import httpx

from osp import naming, output
from osp.commands import Invocation
from osp.errors import OspError, UsageError

START = "run just serve-teams in the selected checkout, then retry"
REFRESH = "check osp team list --live and retry only after verifying the team"
COLUMNS = ("name", "namespace", "phase", "reason")
RESULT = {*COLUMNS, "diff", "revision", "dryRun"}
LIVE = {"mode", "session", "target", "revision", "hash", "version", "observedAt", "controller", "teams", "operation"}


@dataclass(frozen=True)
class Create:
    name: str
    display_name: str
    codeowners: list[str]
    dry_run: bool


@dataclass(frozen=True)
class Delete:
    name: str
    confirm: str
    dry_run: bool


def _client(inv: Invocation) -> httpx.Client:
    key = hashlib.sha256(os.fsencode(inv.checkout().resolve())).hexdigest()[:16]
    path = inv.deps.home / ".local/state/oss-platform/teams" / key / "api.sock"
    try:
        directory, sock = path.parent.lstat(), path.lstat()
    except OSError:
        raise OspError("Teams API is unavailable", step="teams", hint=START) from None
    if (
        not stat.S_ISDIR(directory.st_mode)
        or not stat.S_ISSOCK(sock.st_mode)
        or any(s.st_uid != os.getuid() or s.st_mode & 0o077 for s in (directory, sock))
    ):
        raise OspError(
            "Teams API socket is not private", step="teams", hint="check ownership and restart just serve-teams"
        )
    # HTTP framing only. The transport never dials a TCP port, follows redirects or uses a proxy.
    return httpx.Client(
        transport=httpx.HTTPTransport(uds=str(path), trust_env=False),
        base_url="http://localhost",
        trust_env=False,
        timeout=120,
    )


def _request(inv: Invocation, method: str, path: str = "/api/teams", **fields: object) -> dict[str, Any]:
    try:
        with _client(inv) as client:
            response = client.request(method, path, json=fields or None)
        doc = response.json()
    except httpx.HTTPError, OSError:
        raise OspError("Cannot reach the Teams API", step="teams", hint=START if method == "GET" else REFRESH) from None
    except ValueError:
        doc = None
    if isinstance(doc, dict):
        if not response.is_success:
            raise OspError(doc.get("error", "Team request refused"), step="teams", hint=doc.get("hint", REFRESH))
        if method == "GET" and doc.keys() == LIVE:
            rows, observed, last = doc["teams"], doc["observedAt"], doc["operation"]
            if (
                doc["mode"] in ("review", "lab")
                and all(
                    isinstance(doc[key], str) and doc[key]
                    for key in ("session", "target", "revision", "hash", "version")
                )
                and isinstance(doc["controller"], dict)
                and isinstance(observed, int | float)
                and abs(inv.deps.clock.now() - observed) <= 30
                and (last is None or isinstance(last, dict))
                and isinstance(rows, list)
                and all(
                    isinstance(t, dict) and all(isinstance(t.get(k), str) for k in (*COLUMNS, "revision")) for t in rows
                )
            ):
                return doc
        elif (
            method != "GET"
            and doc.keys() == RESULT
            and doc["dryRun"] is fields.get("dryRun")
            and all(isinstance(doc[key], str) for key in RESULT - {"dryRun"})
        ):
            return doc
    raise OspError("Invalid Teams API response", step="teams", hint=REFRESH)


def _show(inv: Invocation, doc: dict[str, Any], *, listing: bool = False) -> int:
    if inv.fmt == "json":
        inv.write(output.to_json(doc))
    else:
        rows = doc["teams"] if listing else [doc]
        inv.write(output.table([k.upper() for k in COLUMNS], [[t[k] for k in COLUMNS] for t in rows]))
        if not listing and doc["diff"]:
            inv.write(doc["diff"].rstrip("\n") + "\n")
    return 0


def list_live(inv: Invocation) -> int:
    return _show(inv, _request(inv, "GET"), listing=True)


def create(inv: Invocation, options: Create) -> int:
    if issue := naming.team_name_problem(options.name):
        raise UsageError(issue)
    for handle in options.codeowners:
        if issue := naming.handle_problem(handle):
            raise UsageError(issue)
    result = _request(
        inv,
        "POST",
        name=options.name,
        displayName=options.display_name,
        codeowners=options.codeowners,
        dryRun=options.dry_run,
    )
    return _show(inv, result)


def delete(inv: Invocation, options: Delete) -> int:
    if issue := naming.team_name_problem(options.name):
        raise UsageError(issue)
    if options.confirm != options.name:
        raise UsageError("--confirm must match the exact team name")
    live = _request(inv, "GET")
    row = next((t for t in live["teams"] if t["name"] == options.name), None)
    # Bind a retry to its original revision, even if the name has since been reused.
    last = live["operation"] or {}
    if last.get("action") == "delete" and last.get("name") == options.name:
        row = last
    if not row or not row.get("revision"):
        raise OspError(f"Team {options.name!r} was not found", step="teams", hint=REFRESH)
    result = _request(
        inv,
        "DELETE",
        f"/api/teams/{options.name}",
        confirm=options.confirm,
        revision=row["revision"],
        dryRun=options.dry_run,
    )
    return _show(inv, result)
