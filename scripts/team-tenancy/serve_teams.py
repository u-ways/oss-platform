"""Short-lived, workstation-only HTTP front end for the shared Teams operations."""

from __future__ import annotations

import argparse
import fcntl
import hashlib
import json
import os
import secrets
import socketserver
import sys
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from typing import Any

import ttlib
from team_changes import Doc, Problem, Teams

ADDRESS = ("127.0.0.1", 8765)
VIEW = Path(__file__).with_name("view")
ASSETS = {"/": ("index.html", "text/html"), "/teams.js": ("teams.js", "text/javascript"), "/teams.css": ("teams.css", "text/css")}
API = "/api/teams"
PAIR_HINT = "Restart just serve-teams in a terminal for a fresh pairing code."


class Pairing:
    """A code shown once on a terminal exchanges for one short-lived, non-cookie session."""

    def __init__(self) -> None:
        self.code = secrets.token_urlsafe(12)
        self.until = time.monotonic() + 300
        self.token = ""
        self.lock = threading.Lock()

    def pair(self, data: Doc) -> Doc:
        code = data.get("code")
        with self.lock:
            if (
                set(data) != {"code"} or not isinstance(code, str) or not code.isascii()
                or not self.code or time.monotonic() >= self.until or not secrets.compare_digest(self.code, code)
            ):
                raise Problem("Invalid, used or expired pairing code.", PAIR_HINT, 401)
            self.code = ""
            self.token = secrets.token_urlsafe(32)
            self.until = time.monotonic() + 1800
            return {"token": self.token}

    def authorise(self, token: str) -> None:
        with self.lock:
            if not token.isascii() or not self.token or time.monotonic() >= self.until or not secrets.compare_digest(self.token, token):
                raise Problem("Pair with the workstation to continue.", PAIR_HINT, 401)


def _unique(pairs: list[tuple[str, Any]]) -> Doc:
    obj = dict(pairs)
    if len(obj) != len(pairs):
        raise ValueError("duplicate key")
    return obj


def handler(teams: Teams, pairing: Pairing | None) -> type[BaseHTTPRequestHandler]:
    """The transport determines the caller. A TCP client cannot select CLI authority."""
    client = "portal" if pairing else "cli"

    class Handler(BaseHTTPRequestHandler):
        timeout = 10

        def log_message(self, format: str, *args: Any) -> None:  # noqa: A002
            # Never log a request line, body, pairing code or credentials.
            return

        def _send(self, status: int, body: bytes, mime: str) -> None:
            self.send_response(status)
            self.send_header("Content-Type", mime + "; charset=utf-8")
            self.send_header("Content-Length", str(len(body)))
            self.send_header("Cache-Control", "no-store")
            self.send_header("Content-Security-Policy", "default-src 'self'; frame-ancestors 'none'; base-uri 'none'; form-action 'none'")
            self.send_header("Referrer-Policy", "no-referrer")
            self.send_header("X-Content-Type-Options", "nosniff")
            self.end_headers()
            self.wfile.write(body)

        def _body(self) -> Doc:
            if (self.headers.get_all("Content-Type") != ["application/json"] or self.headers.get("Transfer-Encoding")
                    or len(self.headers.get_all("Content-Length", [])) != 1):
                raise Problem("Expected one JSON body.", "Send Content-Type application/json and its length.", 415)
            try:
                length = int(self.headers["Content-Length"])
                if not 0 < length <= 4096:
                    raise ValueError
                data = json.loads(self.rfile.read(length).decode("utf-8"), object_pairs_hook=_unique)
                if not isinstance(data, dict):
                    raise ValueError
                return data
            except (ValueError, RecursionError):
                raise Problem("Invalid JSON.", "Send one small JSON object with unique keys.", 400) from None

        def _api(self, host: str) -> Doc:
            origins = self.headers.get_all("Origin", [])
            expected = [f"http://{host}"] if pairing and (origins or self.command != "GET") else []
            if origins != expected:
                raise Problem("Invalid request origin.", "Use the paired Teams view on this workstation.", 403)
            if pairing:
                if self.path == "/api/pair" and self.command == "POST":
                    return pairing.pair(self._body())
                tokens = self.headers.get_all("X-Teams-Session", [])
                pairing.authorise(tokens[0] if len(tokens) == 1 else "")
            if self.path == API and self.command == "GET":
                return teams.listing()
            if self.path == API and self.command == "POST":
                return teams.change(None, self._body(), client)
            if self.path.startswith(API + "/") and self.command == "DELETE":
                return teams.change(self.path[len(API) + 1:], self._body(), client)
            raise Problem("No such endpoint.", "Use /api/teams.", 404)

        def do_GET(self) -> None:  # noqa: N802
            status = 200
            try:
                host = f"127.0.0.1:{self.server.server_port}" if isinstance(self.server, ThreadingHTTPServer) else "localhost"
                if self.headers.get_all("Host") != [host] or "Authorization" in self.headers:
                    raise Problem("Untrusted Host or credentials.", "Use the local Teams view without external credentials.", 403)
                if pairing and self.command == "GET" and self.path in ASSETS:
                    name, mime = ASSETS[self.path]
                    self._send(200, (VIEW / name).read_bytes(), mime)
                    return
                result = self._api(host)
            except Problem as err:
                status, result = err.status, {"error": str(err), "hint": err.hint}
            except Exception:
                # Delegate errors may contain provider responses. The client must re-observe, never assume failure.
                status, result = 503, {"error": "Unable to confirm team state.", "hint": "Inspect git status and run just verify-teams."}
            self._send(status, json.dumps(result).encode(), "application/json")

        do_POST = do_DELETE = do_GET

    return Handler


def private_directory(root: Path) -> Path:
    key = hashlib.sha256(os.fsencode(root.resolve())).hexdigest()[:16]
    private = Path.home() / ".local/state/oss-platform/teams" / key
    if private.resolve() != private or private.is_relative_to(root):
        raise Problem("The team state directory must be outside the worktree with no symlinks.")
    private.mkdir(parents=True, mode=0o700, exist_ok=True)
    info = private.stat()
    if info.st_uid != os.getuid() or info.st_mode & 0o077:
        raise Problem("The team state directory must be owner-only.", f"Check permissions on {private}.")
    return private


def serve(root: Path, lab: str) -> None:
    private = private_directory(root)
    fd = os.open(private, os.O_DIRECTORY | os.O_NOFOLLOW)
    try:
        fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
        teams = Teams(root, private, lab)
        pairing = Pairing()
        path = private / "api.sock"
        if path.is_socket() and not path.is_symlink():
            path.unlink()
        with ThreadingHTTPServer(ADDRESS, handler(teams, pairing)) as web:
            web.daemon_threads = False
            with socketserver.ThreadingUnixStreamServer(str(path), handler(teams, None)) as cli:
                path.chmod(0o600)
                print(f"Teams ({teams.mode}) at http://{ADDRESS[0]}:{ADDRESS[1]}/ — Ctrl+C to stop.", file=sys.stderr)
                if sys.stderr.isatty():
                    print(f"Pair once within five minutes: {pairing.code}", file=sys.stderr)
                else:
                    print("Browser pairing requires an interactive terminal.", file=sys.stderr)
                threading.Thread(target=cli.serve_forever, daemon=True).start()
                try:
                    web.serve_forever()
                finally:
                    cli.shutdown()
                    path.unlink(missing_ok=True)
    finally:
        os.close(fd)


def main() -> int:
    parser = argparse.ArgumentParser(prog="just serve-teams", description=__doc__)
    parser.add_argument("--lab", default="", metavar="CLUSTER_UID", help="enable only the reviewed Demo Orbit rehearsal on this target")
    options = parser.parse_args()
    try:
        serve(ttlib.ROOT, options.lab)
    except KeyboardInterrupt:
        return 0
    except Problem as err:
        print(f"{err} {err.hint}", file=sys.stderr)
        return 1
    except (OSError, ValueError, KeyError):
        print("Cannot open the local Teams service. Check the port, private state and running sessions.", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
