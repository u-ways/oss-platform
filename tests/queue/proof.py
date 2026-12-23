"""Run as just test-queue. Each test owns one server and disposable private files."""

import asyncio
from contextlib import closing
import json
import logging
from pathlib import Path
import socket
import sqlite3
import ssl
import subprocess
import sys
import tempfile
import time
import unittest
from urllib.parse import urlsplit

from nats.js.errors import APIError

import certificates
import contract
import queue_admin
import receipt

APP = Path(receipt.__file__)
ADMIN = Path(queue_admin.__file__)
REQUEST = "receipt-0123456789abcdef"


class Broker(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name)
        self.db = self.root / "receipts.db"
        certificates.generate(self.root, "localhost")
        for role in ("broker", "publisher", "worker", "operator"):
            private = self.root / role
            private.mkdir(mode=0o700)
            (private / "ca.crt").hardlink_to(self.root / "ca.crt")
            for suffix in ("crt", "key"):
                file = self.root / f"{role}.{suffix}"
                file.rename(private / file.name)
        config = ADMIN.with_name("nats.conf").read_text()
        self.config = self.root / "nats.conf"
        self.config.write_text(config.replace('"/tls/', '"./broker/').replace('"/data"', '"./data"'))
        self.start()
        self.assertIn("missing", self.command(ADMIN, "status", fails=True))
        self.assertEqual(self.status("provision")["stored"], 0)

    def start(self):
        # The server allocates its own port. No reserved port or connection to
        # another process, even if two developers run the proof concurrently.
        server = subprocess.Popen(
            [Path(".tools/bin/nats-server").absolute(), "-a", "127.0.0.1", "-p", "-1",
             "--ports_file_dir", self.root, "-c", self.config],
            cwd=self.root, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
        )
        self.server = server
        self.addCleanup(self.stop, server)
        ports = self.root / f"nats-server_{server.pid}.ports"
        deadline = time.monotonic() + 5
        while not ports.exists() and time.monotonic() < deadline and server.poll() is None:
            time.sleep(0.02)
        self.assertTrue(ports.exists(), "broker failed to start")
        endpoints = json.loads(ports.read_bytes())
        self.assertEqual(set(endpoints), {"nats"})
        address, = endpoints["nats"]
        self.assertRegex(address, r"^tls://127\.0\.0\.1:[0-9]+$")
        self.port = urlsplit(address).port

    @staticmethod
    def stop(server):
        if server.poll() is None:
            server.terminate()
            try:
                server.wait(timeout=5)
            except subprocess.TimeoutExpired:
                server.kill()
                server.wait()

    def command(self, script, mode, *args, fails=False):
        role = {"publish": "publisher", "work": "worker"}.get(mode, "operator")
        process = subprocess.run(
            [sys.executable, "-B", script, mode, "--host", "localhost", "--tls", self.root / role, "--port", str(self.port), *args],
            timeout=12, capture_output=True, text=True,
        )
        self.assertEqual(process.returncode, int(fails), f"unexpected {mode} exit")
        self.assertNotIn("untrusted-body", process.stdout + process.stderr)
        return (process.stdout + process.stderr).strip()

    def status(self, mode="status"):
        return json.loads(self.command(ADMIN, mode))

    def worker(self, *args, fails=False):
        return self.command(APP, "work", "--db", self.db, *args, fails=fails)

    async def connect(self, role, **options):
        return await receipt.connect("localhost", self.port, self.root / role, role, **options)

    def test_offline_worker_and_broker_restart(self):
        self.assertEqual(self.command(APP, "publish", "--id", REQUEST), f"queued {REQUEST} sequence=1")
        before = self.status()
        self.assertEqual(before, {"stored": 1, "pending": 1, "unacked": 0, "redelivered": 0})
        self.server.kill()
        self.server.wait(timeout=5)
        self.start()
        self.assertEqual(self.status("provision"), before)
        self.assertIn("already accepted", self.command(APP, "publish", "--id", REQUEST))
        self.assertEqual(self.worker(), f"processed {REQUEST} delivery=1\nacknowledged {REQUEST}")
        self.assertEqual(self.status(), dict(before, stored=0, pending=0))

    def test_interruption_after_commit_and_idempotent_redelivery(self):
        self.command(APP, "publish", "--id", REQUEST)
        self.assertEqual(self.worker("--interrupt", fails=True), f"processed {REQUEST} delivery=1\ninterrupted before acknowledgement")
        self.assertEqual(self.status()["unacked"], 1)
        self.assertEqual(self.worker(), f"duplicate {REQUEST} delivery=2\nacknowledged {REQUEST}")
        with closing(sqlite3.connect(self.db)) as db:
            self.assertEqual(db.execute("SELECT request_id FROM receipts").fetchall(), [(REQUEST,)])
        self.assertEqual(self.status()["stored"], 0)

    def test_malformed_payload_exhausts_delivery_limit(self):
        async def inject():
            nc = await self.connect("publisher")
            try:
                await nc.jetstream().publish(contract.SUBJECT, b"untrusted-body")
            finally:
                await nc.close()

        asyncio.run(inject())
        for attempt in range(1, 4):
            self.assertEqual(self.worker(fails=True), f"invalid receipt sequence=1 delivery={attempt}")
        self.assertEqual(self.worker(fails=True), "no delivery confirmed within five seconds")
        status = self.status()
        self.assertEqual((status["stored"], status["unacked"], status["pending"]), (1, 0, 0))
        self.assertFalse(self.db.exists())

    def test_capacity_rejects_new_work_and_preserves_the_oldest(self):
        self.command(APP, "publish", "--id", REQUEST)

        async def fill():
            nc = await self.connect("publisher")
            try:
                js = nc.jetstream()
                with self.assertRaises(APIError):
                    await js.publish(contract.SUBJECT, b"x" * 1025)
                for index in range(1, 32):
                    await js.publish(contract.SUBJECT, json.dumps(contract.request(f"receipt-{index:016x}")).encode())
            finally:
                await nc.close()

        asyncio.run(fill())
        self.assertIn("rejected", self.command(APP, "publish", fails=True))
        self.assertEqual(self.status()["stored"], 32)
        self.assertIn(f"acknowledged {REQUEST}", self.worker())

    def test_certificate_and_permission_denials(self):
        async def check():
            errors = asyncio.Queue()
            with self.assertRaises(ssl.SSLCertVerificationError):
                await receipt.connect("other.invalid", self.port, self.root / "worker", "worker", target="127.0.0.1", error_cb=errors.put)

            for role, blocked in (("publisher", "$JS.API.CONSUMER.MSG.NEXT.RECEIPTS.WORKER"), ("worker", contract.SUBJECT)):
                errors = asyncio.Queue()
                nc = await self.connect(role, error_cb=errors.put)
                try:
                    for subject in (
                        blocked, "$JS.API.STREAM.CREATE.RECEIPTS", "$JS.API.STREAM.DELETE.RECEIPTS",
                        f"$JS.API.CONSUMER.CREATE.RECEIPTS.WORKER.{contract.SUBJECT}", "$JS.API.CONSUMER.DELETE.RECEIPTS.WORKER",
                        "payments.unrelated", "$JS.ACK.RECEIPTS.OTHER.1.1.1.1.1",
                    ):
                        await nc.publish(subject, b"{}")
                        error = await asyncio.wait_for(errors.get(), 2)
                        self.assertIn("permissions violation", str(error).lower())
                    other = "_INBOX.worker.*" if role == "publisher" else "_INBOX.publisher.*.*"
                    for subject in (contract.SUBJECT, "_INBOX.operator.*.*", "_INBOX.>", other):
                        await nc.subscribe(subject)
                        error = await asyncio.wait_for(errors.get(), 2)
                        self.assertIn("permissions violation", str(error).lower())
                finally:
                    await nc.close()

        asyncio.run(check())
        # A client with the correct CA but no identity receives no NATS greeting.
        context = ssl.create_default_context(cafile=self.root / "ca.crt")
        try:
            with socket.create_connection(("127.0.0.1", self.port), timeout=2) as raw:
                with context.wrap_socket(raw, server_hostname="localhost") as channel:
                    self.assertEqual(channel.recv(1), b"")
        except (ssl.SSLError, ConnectionResetError):
            pass
        self.assertEqual(self.status()["stored"], 0)


if __name__ == "__main__":
    logging.getLogger("asyncio").setLevel(logging.ERROR)
    unittest.main(verbosity=2)
