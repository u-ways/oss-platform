"""Shared helpers of the capstone proof (add-capstone-demo design D4): paths, settings, rows,
redaction, processes and time. Standard library only; run with the system python3 (3.12 or newer).

Every module of scripts/capstone-demo/ imports this one. Nothing here talks to a cluster.
"""

from __future__ import annotations

import dataclasses
import datetime
import json
import os
import pathlib
import re
import subprocess
import sys
import tomllib
from collections.abc import Iterable, Mapping, Sequence
from typing import Any

ROOT = pathlib.Path(__file__).resolve().parents[2]
VERIFY_DIR = ROOT / "verify"
EVIDENCE_DIR = ROOT / ".evidence" / "capstone"
COMMITTED_EVIDENCE = ROOT / "docs" / "evidence" / "capstone-proof.json"

STATUSES = ("pass", "fail", "warn", "skip", "manual")
BEGIN_MARK = "--- capstone-rows begin ---"
END_MARK = "--- capstone-rows end ---"
DETAIL_LIMIT = 400


class UsageError(Exception):
    """A usage or configuration problem: the command exits 2."""


class CheckFailed(Exception):
    """A check that did not hold; the message is the row's detail."""


class CheckSkipped(Exception):
    """A check that cannot run yet; the message is the row's detail."""


class CheckManual(Exception):
    """A check a person must judge; the message is the row's detail."""


# --- settings ----------------------------------------------------------------------------------


def load_toml(path: pathlib.Path) -> dict[str, Any]:
    try:
        with path.open("rb") as handle:
            return tomllib.load(handle)
    except OSError as exc:
        raise UsageError(f"{rel(path)}: cannot read: {exc.strerror}") from exc
    except tomllib.TOMLDecodeError as exc:
        raise UsageError(f"{rel(path)}: invalid TOML: {exc}") from exc


@dataclasses.dataclass(frozen=True)
class Settings:
    """verify/capstone.toml: what the demo app is expected to be, never what it is."""

    app: str
    team: str
    owner: str
    component_type: str
    port: int
    sample_route: str
    platform_namespaces: tuple[str, ...]
    evidence_max_age_days: int
    masterplan_version_keys: tuple[str, ...]
    oidc_jwks_url: str
    oidc_audience: str
    timeouts: Mapping[str, int]
    raw: Mapping[str, Any]

    @property
    def namespace(self) -> str:
        return f"team-{self.team}"

    @property
    def project(self) -> str:
        return self.team

    @property
    def repository(self) -> str:
        return f"{self.owner}/{self.app}"

    @property
    def image_repository(self) -> str:
        return f"ghcr.io/{self.owner}/{self.app}"

    def timeout(self, name: str, default: int) -> int:
        return int(self.timeouts.get(name, default))


def load_settings(path: pathlib.Path | None = None) -> Settings:
    path = path or VERIFY_DIR / "capstone.toml"
    data = load_toml(path)
    app = data.get("app", {})
    platform = data.get("platform", {})
    identity = data.get("identity", {})
    masterplan = data.get("masterplan", {})
    problems = []
    for key in ("name", "team", "owner", "component_type", "port", "sample_route"):
        if key not in app:
            problems.append(f"[app] {key}")
    if "namespaces" not in platform:
        problems.append("[platform] namespaces")
    if problems:
        raise UsageError(f"{rel(path)}: missing {', '.join(problems)}")
    if not re.fullmatch(r"[a-z0-9]([-a-z0-9]*[a-z0-9])?", str(app["name"])):
        raise UsageError(f"{rel(path)}: app name {app['name']!r} is not a DNS label")
    return Settings(
        app=str(app["name"]),
        team=str(app["team"]),
        owner=str(app["owner"]),
        component_type=str(app["component_type"]),
        port=int(app["port"]),
        sample_route=str(app["sample_route"]),
        platform_namespaces=tuple(str(n) for n in platform["namespaces"]),
        evidence_max_age_days=int(data.get("evidence", {}).get("max_age_days", 14)),
        masterplan_version_keys=tuple(str(k) for k in masterplan.get("version_keys", [])),
        oidc_jwks_url=str(identity.get("oidc_jwks_url", "")),
        oidc_audience=str(identity.get("oidc_audience", "")),
        timeouts={str(k): int(v) for k, v in data.get("timeouts", {}).items()},
        raw=data,
    )


def read_versions(path: pathlib.Path | None = None) -> dict[str, str]:
    """KEY=value lines of versions.env (comments and blank lines skipped, quotes removed)."""
    path = path or ROOT / "versions.env"
    values: dict[str, str] = {}
    for line in path.read_text(encoding="utf-8").splitlines():
        line = line.strip()
        if not line or line.startswith("#") or "=" not in line:
            continue
        key, _, value = line.partition("=")
        value = value.split(" #", 1)[0].strip().strip('"').strip("'")
        values[key.strip()] = value
    return values


def rel(path: pathlib.Path) -> str:
    try:
        return str(path.resolve().relative_to(ROOT))
    except ValueError:
        return str(path)


# --- rows -------------------------------------------------------------------------------------


@dataclasses.dataclass
class Row:
    """One check result: `check` is the full id, `<layer>.<name>`."""

    layer: str
    check: str
    status: str
    seconds: float = 0.0
    detail: str = ""
    declared: bool = True

    def to_json(self) -> dict[str, Any]:
        return {
            "layer": self.layer,
            "check": self.check,
            "status": self.status,
            "seconds": round(self.seconds, 1),
            "detail": self.detail,
            "declared": self.declared,
        }

    @classmethod
    def from_json(cls, data: Mapping[str, Any]) -> Row:
        status = str(data.get("status", ""))
        if status not in STATUSES:
            raise ValueError(f"unknown status {status!r}")
        return cls(
            layer=str(data["layer"]),
            check=str(data["check"]),
            status=status,
            seconds=float(data.get("seconds", 0) or 0),
            detail=str(data.get("detail", "")),
            declared=bool(data.get("declared", True)),
        )


class RowWriter:
    """Writes the v1 rows of scripts/lib/report.sh for the checks implemented here, and prints the
    same PASS/FAIL/WARN/SKIP/MANUAL lines, so a Python layer reports exactly like a shell one."""

    def __init__(self, path: str | None = None, out: Any = None) -> None:
        self.path = path if path is not None else os.environ.get("VERIFY_ROWS", "")
        self.out = out or sys.stdout
        self.counts = {status: 0 for status in STATUSES}

    def record(self, check: str, status: str, seconds: float = 0.0, detail: str = "") -> None:
        detail = redact(detail)
        self.counts[status] += 1
        line = f"{status.upper()} {check}"
        if detail and status != "pass":
            line += f": {first_line(detail)}"
        elif detail:
            line += f" ({first_line(detail)})"
        print(line, file=self.out, flush=True)
        if self.path:
            row = {"v": 1, "check": check, "status": status, "seconds": int(seconds), "detail": detail}
            with open(self.path, "a", encoding="utf-8") as handle:
                handle.write(json.dumps(row, ensure_ascii=False) + "\n")

    def summary(self) -> int:
        c = self.counts
        text = f"{c['pass']} passed, {c['fail']} failed"
        for status, word in (("warn", "warned"), ("skip", "skipped"), ("manual", "manual")):
            if c[status]:
                text += f", {c[status]} {word}"
        print(text, file=self.out, flush=True)
        return 1 if c["fail"] else 0


def parse_rows_file(path: pathlib.Path) -> tuple[list[dict[str, Any]], list[str]]:
    """The v1 rows of a VERIFY_ROWS file and the problems found; an absent file is no rows."""
    rows: list[dict[str, Any]] = []
    problems: list[str] = []
    try:
        text = path.read_text(encoding="utf-8")
    except FileNotFoundError:
        return rows, problems
    for number, line in enumerate(text.splitlines(), 1):
        if not line.strip():
            continue
        try:
            data = json.loads(line)
        except json.JSONDecodeError:
            problems.append(f"line {number} is not JSON")
            continue
        if not isinstance(data, dict) or data.get("v") != 1:
            problems.append(f'line {number} lacks "v":1')
            continue
        check, status = data.get("check"), data.get("status")
        if not isinstance(check, str) or not check or status not in STATUSES[:4] + ("manual",):
            problems.append(f"line {number} has no check id or an unknown status")
            continue
        seconds = data.get("seconds", 0)
        if not isinstance(seconds, int | float) or isinstance(seconds, bool):
            problems.append(f"line {number} has a non-numeric seconds")
            continue
        rows.append({"check": check, "status": status, "seconds": float(seconds), "detail": str(data.get("detail") or "")})
    return rows, problems


def first_line(text: str) -> str:
    for line in text.splitlines():
        if line.strip():
            return line.strip()
    return text.strip()


# --- redaction --------------------------------------------------------------------------------

_SECRETS: set[str] = set()
_TOKEN_PATTERNS = [
    re.compile(r"(?i)\bbearer\s+[A-Za-z0-9._~+/=-]+"),
    re.compile(r"\bgh[pousr]_[A-Za-z0-9]{10,}"),
    re.compile(r"\bgithub_pat_[A-Za-z0-9_]{10,}"),
    re.compile(r"\beyJ[A-Za-z0-9_-]{5,}\.[A-Za-z0-9_-]{5,}\.[A-Za-z0-9_-]*"),
]


def add_secret(value: str) -> None:
    """Register a value read from a Secret (or a token) so every later detail hides it."""
    if value and len(value) >= 4:
        _SECRETS.add(value)


def clear_secrets() -> None:
    _SECRETS.clear()


def server_host() -> str:
    server = os.environ.get("OSS_PLATFORM_SERVER", "u-server")
    host = server.split("@", 1)[-1].split(".", 1)[0]
    return "" if host in ("", "local") else host


def redact(text: str, limit: int = DETAIL_LIMIT) -> str:
    """Hide tokens, Secret values, the home directory, the user name and the server host, and cut
    the text to `limit` characters (design D14)."""
    if not text:
        return text
    for secret in sorted(_SECRETS, key=len, reverse=True):
        text = text.replace(secret, "[REDACTED]")
    for pattern in _TOKEN_PATTERNS:
        text = pattern.sub(lambda m: "Bearer [REDACTED]" if m.group(0).lower().startswith("bearer") else "[REDACTED]", text)
    home = os.path.expanduser("~")
    if home and home != "/":
        text = text.replace(home, "~")
    user = os.environ.get("USER") or os.environ.get("LOGNAME") or ""
    if len(user) >= 3:
        text = re.sub(rf"(?<![A-Za-z0-9]){re.escape(user)}(?![A-Za-z0-9])", "<user>", text)
    host = server_host()
    if len(host) >= 3:
        text = re.sub(rf"(?<![A-Za-z0-9-]){re.escape(host)}(?![A-Za-z0-9-])", "<server>", text)
    if limit and len(text) > limit:
        text = text[: limit - 1] + "…"
    return text


def leaks(text: str) -> list[str]:
    """What redaction should have removed and is still in the text (record-evidence's self-check)."""
    found = []
    home = os.path.expanduser("~")
    if home and home != "/" and home in text:
        found.append("a home directory path")
    user = os.environ.get("USER") or os.environ.get("LOGNAME") or ""
    if len(user) >= 3 and re.search(rf"(?<![A-Za-z0-9]){re.escape(user)}(?![A-Za-z0-9])", text):
        found.append("the user name")
    host = server_host()
    if len(host) >= 3 and re.search(rf"(?<![A-Za-z0-9-]){re.escape(host)}(?![A-Za-z0-9-])", text):
        found.append("the server host")
    for pattern in _TOKEN_PATTERNS:
        for match in pattern.finditer(text):
            if "[REDACTED]" not in match.group(0):
                found.append("a token")
                break
    for secret in _SECRETS:
        if secret in text:
            found.append("a Secret value")
            break
    return found


# --- processes ----------------------------------------------------------------------------------


@dataclasses.dataclass
class Result:
    argv: list[str]
    returncode: int
    stdout: str
    stderr: str

    @property
    def ok(self) -> bool:
        return self.returncode == 0

    def why(self) -> str:
        text = first_line(self.stderr) or first_line(self.stdout) or f"exit status {self.returncode}"
        return f"{' '.join(self.argv[:4])}: {text}"


def run(
    argv: Sequence[str],
    *,
    input: str | None = None,
    timeout: float | None = 300,
    env: Mapping[str, str] | None = None,
    cwd: pathlib.Path | None = None,
) -> Result:
    """Run a command, capturing its output; a missing command or a timeout is a failed Result."""
    try:
        done = subprocess.run(
            list(argv),
            input=input,
            capture_output=True,
            text=True,
            timeout=timeout,
            env=dict(env) if env is not None else None,
            cwd=str(cwd or ROOT),
            check=False,
        )
    except FileNotFoundError:
        return Result(list(argv), 127, "", f"{argv[0]}: command not found")
    except subprocess.TimeoutExpired as exc:
        out = exc.stdout.decode() if isinstance(exc.stdout, bytes) else (exc.stdout or "")
        return Result(list(argv), 124, out, f"timed out after {timeout:.0f}s")
    return Result(list(argv), done.returncode, done.stdout, done.stderr)


_GH_TOKENS: dict[str, str] = {}


def gh_env(owner: str = "u-ways", runner: Any = None) -> dict[str, str]:
    """The environment for a gh call as the app owner's own login: GH_TOKEN from the environment,
    else `gh auth token --user <owner>` (gh keeps several accounts; the active one may differ)."""
    if os.environ.get("GH_TOKEN"):
        return dict(os.environ)
    if owner not in _GH_TOKENS:
        result = (runner or run)(["gh", "auth", "token", "--user", owner], timeout=30)
        if not result.ok or not result.stdout.strip():
            raise UsageError(f"no gh login for {owner}: run gh auth login and add the account")
        _GH_TOKENS[owner] = result.stdout.strip()
        add_secret(_GH_TOKENS[owner])
    return dict(os.environ, GH_TOKEN=_GH_TOKENS[owner])


def run_here() -> bool:
    """True when server recipes run on this machine, decided by scripts/lib/delegate.sh's run_here."""
    script = 'source scripts/lib/common.sh && source scripts/lib/delegate.sh && run_here'
    return subprocess.run(["bash", "-c", script], cwd=str(ROOT), check=False).returncode == 0


def extract_marked(text: str) -> Any:
    """The JSON document between BEGIN_MARK and END_MARK lines, or None."""
    lines = text.splitlines()
    try:
        start = lines.index(BEGIN_MARK)
        end = lines.index(END_MARK, start + 1)
    except ValueError:
        return None
    try:
        return json.loads("\n".join(lines[start + 1 : end]))
    except json.JSONDecodeError:
        return None


def print_marked(document: Any, out: Any = None) -> None:
    out = out or sys.stdout
    print(BEGIN_MARK, file=out)
    print(json.dumps(document, ensure_ascii=False), file=out)
    print(END_MARK, file=out, flush=True)


# --- time -----------------------------------------------------------------------------------------


def utcnow() -> datetime.datetime:
    return datetime.datetime.now(datetime.UTC).replace(microsecond=0)


def stamp(moment: datetime.datetime | None = None) -> str:
    return (moment or utcnow()).strftime("%Y%m%dT%H%M%SZ")


def iso(moment: datetime.datetime | None = None) -> str:
    return (moment or utcnow()).strftime("%Y-%m-%dT%H:%M:%SZ")


def parse_iso(text: str) -> datetime.datetime | None:
    try:
        moment = datetime.datetime.fromisoformat(text.replace("Z", "+00:00"))
    except ValueError:
        return None
    return moment if moment.tzinfo else moment.replace(tzinfo=datetime.UTC)


def duration(seconds: float) -> str:
    seconds = int(round(seconds))
    if seconds < 60:
        return f"{seconds}s"
    minutes, seconds = divmod(seconds, 60)
    if minutes < 60:
        return f"{minutes}m{seconds:02d}s"
    hours, minutes = divmod(minutes, 60)
    return f"{hours}h{minutes:02d}m{seconds:02d}s"


def git_commit() -> str:
    result = run(["git", "rev-parse", "--short=7", "HEAD"], timeout=10)
    return result.stdout.strip() if result.ok else "unknown"


def unique(items: Iterable[str]) -> list[str]:
    seen: dict[str, None] = {}
    for item in items:
        seen.setdefault(item, None)
    return list(seen)


def log(*parts: object) -> None:
    print(*parts, file=sys.stderr, flush=True)
