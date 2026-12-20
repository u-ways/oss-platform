"""Exercise both transports against one real API and the disposable controller fixture."""

from __future__ import annotations

import http.client
import io
import json
import socket
import socketserver
import threading
import time
import unittest
from contextlib import redirect_stderr
from pathlib import Path
from unittest import mock

import tthelp
import serve_teams as web
import team_changes
from lifecycle_fixture import CREATE, Fixture


@unittest.skipUnless(tthelp.yq(), "requires the pinned yq")
class Api(unittest.TestCase):
    def setUp(self):
        self.lab = self.enterContext(Fixture())
        self.pairing = web.Pairing()
        self.server = self.enterContext(web.ThreadingHTTPServer(("127.0.0.1", 0), web.handler(self.lab.api, self.pairing)))
        self.host = f"127.0.0.1:{self.server.server_port}"
        self.origin = f"http://{self.host}"
        self.token = ""
        self.start(self.server)

    def start(self, server):
        thread = threading.Thread(target=server.serve_forever, args=(0.02,), daemon=True)
        thread.start()
        self.addCleanup(thread.join)
        self.addCleanup(server.shutdown)

    def request(self, status, method="GET", path=web.API, data=None, *, cli=False, **headers):
        client = http.client.HTTPConnection("localhost" if cli else self.host, timeout=30)
        if cli:
            client.sock = socket.socket(socket.AF_UNIX)
            client.sock.connect(str(self.lab.private / "api.sock"))
        else:
            if self.token:
                headers.setdefault("X-Teams-Session", self.token)
            if method != "GET":
                headers.setdefault("Origin", self.origin)
        if data is not None:
            headers.setdefault("Content-Type", "application/json")
        if isinstance(data, dict):
            data = json.dumps(data)
        try:
            client.request(method, path, data, headers)
            response = client.getresponse()
            body = response.read()
            self.assertEqual(response.status, status)
            self.assertEqual(response.getheader("Cache-Control"), "no-store")
            self.assertIsNone(response.getheader("Access-Control-Allow-Origin"))
            if path in web.ASSETS and status == 200:
                self.assertIn("frame-ancestors 'none'", response.getheader("Content-Security-Policy"))
                return body
            doc = json.loads(body)
            if status != 200:
                self.assertEqual(set(doc), {"error", "hint"})
            return doc
        finally:
            client.close()

    def pair(self):
        code = {"code": self.pairing.code}
        self.token = self.request(200, "POST", "/api/pair", code)["token"]
        self.request(401, "POST", "/api/pair", code)

    def test_session_and_origin_required(self):
        self.assertIn(b"Teams", self.request(200, path="/"))
        self.request(403, path="/", Host="untrusted.test")
        self.request(401)
        self.request(401, "POST", data=CREATE)
        self.request(401, "POST", "/api/pair", {"code": "wrong"})
        self.request(403, "POST", "/api/pair", {"code": self.pairing.code}, Origin="null")
        self.pair()
        self.request(403, Origin="https://external.test")
        self.request(403, "POST", data=CREATE, Host="untrusted.test")
        self.request(403, "POST", data=CREATE, Origin="https://external.test")
        self.request(403, "POST", data=CREATE, Origin="")
        self.request(403, "DELETE", web.API + "/demo-orbit", {}, Origin="null")
        self.request(403, Authorization="Bearer external")
        self.request(415, "POST", data=CREATE, **{"Content-Type": "text/plain"})
        for data in ("[1]", '{"name":"test","name":"other"}', "x" * 4097, {**CREATE, "client": "cli"}):
            self.request(400, "POST", data=data)
        self.request(404, path=web.API + "?code=unknown")
        self.request(422, "DELETE", web.API + "/../fake", {"confirm": "fake", "revision": "a"})
        self.pairing.until = time.monotonic() - 1
        self.request(401)
        self.request(401, "POST", data=CREATE)
        self.assertFalse(self.lab.file.exists() or self.lab.publications or self.lab.api.journal.exists())

    def test_expired_code_and_no_request_logging(self):
        with redirect_stderr(io.StringIO()) as log:
            self.pairing.until = time.monotonic() - 1
            self.request(401, "POST", "/api/pair", {"code": self.pairing.code})
        self.assertEqual(log.getvalue(), "")

    def test_both_transports_share_a_lifecycle(self):
        path = self.lab.private / "api.sock"
        cli = self.enterContext(socketserver.ThreadingUnixStreamServer(str(path), web.handler(self.lab.api, None)))
        path.chmod(0o600)
        self.start(cli)
        self.request(403, cli=True, Origin=self.origin)
        self.pair()
        initial = self.request(200)
        self.assertEqual(initial["teams"], self.request(200, cli=True)["teams"])
        self.request(200, "POST", data={**CREATE, "dryRun": True})
        self.assertFalse(self.lab.api.journal.exists() or self.lab.file.exists() or self.lab.publications)
        self.request(200, "POST", data=CREATE)
        self.assertEqual(self.request(200, cli=True)["operation"]["client"], "portal")
        self.lab.pass_once(cells=True)
        ready = self.request(200)
        self.assertEqual(ready["teams"], self.request(200, cli=True)["teams"])
        uri = web.API + "/demo-orbit"
        row = next(row for row in ready["teams"] if row["name"] == "demo-orbit")
        intent = {"confirm": row["name"], "revision": row["revision"]}
        self.request(422, "DELETE", uri, {**intent, "confirm": "different"})
        self.request(409, "DELETE", uri, {**intent, "revision": "stale"})
        self.assertTrue(self.lab.file.exists())
        self.assertEqual(self.request(200, "DELETE", uri, intent, cli=True)["phase"], "Deleting")
        self.assertEqual(self.request(200)["operation"]["client"], "cli")
        self.lab.pass_once()
        self.lab.drop_cells()
        self.lab.pass_once()
        self.assertEqual(self.request(200, "DELETE", uri, intent)["phase"], "Deleted")
        self.assertEqual(self.request(200)["hash"], initial["hash"])
        self.assertEqual(len(self.lab.publications), 2)
        self.assertFalse(self.lab.file.exists())

    def test_live_failure_and_stale_or_held_status(self):
        self.pair()
        actual = self.lab.delegate("inspect-team-state")
        actual["teams"]["payments"].update(phase="Held", reason="Check just show-team-status.")
        with mock.patch.object(team_changes, "delegate", return_value=actual):
            row = next(t for t in self.request(200)["teams"] if t["name"] == "payments")
            self.assertEqual(row["phase"], "Held")
            self.assertIn("just show-team-status", row["reason"])
            actual["observedAt"] -= 60
            self.assertIn("stale", self.request(503)["error"])
        with mock.patch.object(team_changes, "delegate", side_effect=RuntimeError("provider details")):
            self.assertNotIn("provider details", str(self.request(503)))
            self.request(503, "POST", data=CREATE)
        self.assertFalse(self.lab.file.exists() or self.lab.publications)

    def test_private_state_cannot_be_shared_or_redirected(self):
        with mock.patch.object(Path, "home", return_value=self.lab.home):
            private = self.lab.private
            private.chmod(0o755)
            with self.assertRaises(web.Problem):
                web.private_directory(self.lab.root)
            private.rmdir()
            private.symlink_to(self.lab.root)
            with self.assertRaises(web.Problem):
                web.private_directory(self.lab.root)
