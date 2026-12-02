"""Shared helpers of the team layer's live scripts (design D16 of add-team-tenancy): verify_teams.py,
test_team_tenancy.py and idp_admin.py. Standard library only, run with the server's python3.

kubectl uses the foundation's kubeconfig (the shell entry points source scripts/lib/kube.sh). The
platform credentials are read through scripts/openchoreo/credentials.py get and held in memory;
ThunderID and the OpenChoreo API are reached through the gateway URLs on port 8180.
"""

from __future__ import annotations

import json
import os
import pathlib
import subprocess
import sys
import time
import urllib.error
import urllib.parse
import urllib.request
from collections.abc import Callable, Iterator
from contextlib import contextmanager
from typing import Any

ROOT = pathlib.Path(__file__).resolve().parents[2]
CONTROLLER = ROOT / "platform" / "team-tenancy" / "controller"
if str(CONTROLLER) not in sys.path:
    sys.path.insert(0, str(CONTROLLER))

from teams_controller.config import IdpConfig  # noqa: E402
from teams_controller.idp import Idp  # noqa: E402

NS = "oss-platform-teams"
SA = f"system:serviceaccount:{NS}:teams-controller"
THUNDER = os.environ.get("TT_THUNDER_URL", "http://thunder.openchoreo.localhost:8180")
API = os.environ.get("TT_API_URL", "http://api.openchoreo.localhost:8180")
R_BINDINGS = "projectreleasebindings.openchoreo.dev"


class Fail(Exception):
    pass


class Skip(Exception):
    pass


class Manual(Exception):
    pass


def kubectl(*args: str, stdin: str | None = None, check: bool = True, timeout: float = 60) -> subprocess.CompletedProcess[str]:
    result = subprocess.run(["kubectl", *args], input=stdin, capture_output=True, text=True, timeout=timeout, check=False)
    if check and result.returncode != 0:
        first = (result.stderr or result.stdout).strip().splitlines()
        raise Fail(f"kubectl {' '.join(args[:4])}: {first[0] if first else 'failed'}")
    return result


def kjson(*args: str) -> Any:
    return json.loads(kubectl(*args, "-o", "json").stdout)


def kget(resource: str, name: str, namespace: str | None = None) -> dict[str, Any] | None:
    args = ["get", resource, name, "-o", "json", "--ignore-not-found"]
    if namespace:
        args += ["-n", namespace]
    out = kubectl(*args).stdout.strip()
    return json.loads(out) if out else None


def klist(resource: str, namespace: str | None = None, selector: str | None = None, all_namespaces: bool = False) -> list[dict[str, Any]]:
    args = ["get", resource]
    if namespace:
        args += ["-n", namespace]
    elif all_namespaces:
        args.append("-A")
    if selector:
        args += ["-l", selector]
    items: list[dict[str, Any]] = kjson(*args).get("items", [])
    return items


def credential(key: str) -> str:
    result = subprocess.run(
        [sys.executable, str(ROOT / "scripts" / "openchoreo" / "credentials.py"), "get", key], capture_output=True, text=True, check=False
    )
    if result.returncode != 0:
        raise Fail(f"cannot read the platform credential {key}: {result.stderr.strip()}")
    return result.stdout


def idp_client() -> Idp:
    secret = credential("thunder-system-app-client-secret")
    cfg = IdpConfig(base_url=THUNDER, client_secret_file="", token_resource=f"{THUNDER}/mcp", timeout_seconds=10)
    return Idp(cfg, secret=lambda: secret)


def automation_token() -> str:
    form = urllib.parse.urlencode(
        {
            "grant_type": "client_credentials",
            "client_id": "oss-platform-automation",
            "client_secret": credential("automation-client-secret"),
        }
    ).encode()
    req = urllib.request.Request(f"{THUNDER}/oauth2/token", data=form, method="POST")
    with urllib.request.urlopen(req, timeout=10) as resp:
        return str(json.load(resp)["access_token"])


def authz(token: str, group: str, namespace: str, project: str, action: str = "component:create") -> tuple[bool, str]:
    """One OpenChoreo authorisation decision for a subject whose groups claim is `group`."""
    body = [
        {
            "action": action,
            "resource": {"type": "component", "hierarchy": {"namespace": namespace, "project": project}},
            "subject_context": {"type": "user", "entitlement_claim": "groups", "entitlement_values": [group]},
        }
    ]
    req = urllib.request.Request(
        f"{API}/api/v1/authz/evaluates",
        data=json.dumps(body).encode(),
        method="POST",
        headers={"Authorization": f"Bearer {token}", "Content-Type": "application/json"},
    )
    try:
        with urllib.request.urlopen(req, timeout=10) as resp:
            (decision,) = json.load(resp)
    except urllib.error.HTTPError as err:
        err.close()
        raise Fail(f"POST /api/v1/authz/evaluates answered HTTP {err.code}") from None
    return bool(decision.get("decision")), str((decision.get("context") or {}).get("reason", ""))


def api_get(path: str, token: str) -> Any:
    """GET a path of the OpenChoreo API with a bearer token."""
    req = urllib.request.Request(f"{API}{path}", headers={"Authorization": f"Bearer {token}"})
    try:
        with urllib.request.urlopen(req, timeout=10) as resp:
            return json.load(resp)
    except urllib.error.HTTPError as err:
        err.close()
        raise Fail(f"GET {path} answered HTTP {err.code}") from None


def render_teams(teams_dir: str | None = None) -> tuple[str, str]:
    """The snapshot hash and text of a team folder, through render-source.sh."""
    args = [str(ROOT / "scripts" / "team-tenancy" / "render-source.sh")]
    if teams_dir:
        args.append(teams_dir)
    result = subprocess.run(args, capture_output=True, text=True, check=False)
    if result.returncode != 0:
        raise Fail(f"render-source failed: {result.stderr.strip()}")
    digest, text = result.stdout.splitlines()[:2]
    return digest, text


def published() -> dict[str, Any] | None:
    return kget("configmap", "teams-source", NS)


def status() -> dict[str, Any]:
    cm = kget("configmap", "teams-status", NS)
    if not cm:
        raise Fail("no teams-status ConfigMap: the controller has not finished a pass")
    doc: dict[str, Any] = json.loads(cm["data"]["status.json"])
    return doc


def wait_for(what: str, probe: Callable[[], Any], timeout: float, interval: float = 1.0) -> tuple[Any, float]:
    """Poll until probe() returns a truthy value; return it and the seconds it took, or Fail."""
    start = time.monotonic()
    last: Any = None
    while True:
        last = probe()
        if last:
            return last, time.monotonic() - start
        if time.monotonic() - start >= timeout:
            raise Fail(f"{what} not within {timeout:g}s")
        time.sleep(interval)


class Report:
    """PASS/FAIL/SKIP lines in the format of scripts/lib/report.sh, and v1 rows to VERIFY_ROWS."""

    def __init__(self) -> None:
        self.passed = self.failed = self.skipped = self.manual = 0
        self.rows = os.environ.get("VERIFY_ROWS", "")

    def row(self, check: str, status: str, seconds: float, detail: str) -> None:
        if not self.rows:
            return
        with open(self.rows, "a", encoding="utf-8") as f:
            f.write(json.dumps({"v": 1, "check": check, "status": status, "seconds": int(seconds), "detail": detail}) + "\n")

    def run(self, check: str, fn: Callable[[], str | None]) -> bool:
        start = time.monotonic()
        try:
            detail = fn() or ""
        except Skip as err:
            print(f"SKIP {check}: {err}", flush=True)
            self.skipped += 1
            self.row(check, "skip", time.monotonic() - start, str(err))
            return True
        except Manual as err:
            print(f"MANUAL {check}: {err}", flush=True)
            self.manual += 1
            self.row(check, "manual", time.monotonic() - start, str(err))
            return True
        except Exception as err:  # noqa: BLE001 (every check reports, whatever broke)
            reason = str(err) or type(err).__name__
            print(f"FAIL {check}: {reason}", flush=True)
            self.failed += 1
            self.row(check, "fail", time.monotonic() - start, reason)
            return False
        print(f"PASS {check}" + (f" ({detail})" if detail else ""), flush=True)
        self.passed += 1
        self.row(check, "pass", time.monotonic() - start, "")
        return True

    def summary(self) -> int:
        text = f"{self.passed} passed, {self.failed} failed"
        if self.skipped:
            text += f", {self.skipped} skipped"
        if self.manual:
            text += f", {self.manual} manual"
        print(text, flush=True)
        return 0 if self.failed == 0 else 1


@contextmanager
def scratch_file(text: str) -> Iterator[str]:
    """A 0600 temporary file holding `text`, removed afterwards."""
    import tempfile

    fd, path = tempfile.mkstemp(prefix="tt-")
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as f:
            f.write(text)
        yield path
    finally:
        os.unlink(path)
