"""Run as just test-queue. Each test owns one server and disposable private files."""

import asyncio
from contextlib import closing
import http.client
from http.server import HTTPServer
import json
import logging
from pathlib import Path
import socket
import sqlite3
import ssl
import subprocess
import sys
import tempfile
import threading
import time
import unittest
from urllib.parse import urlsplit

from nats.js.errors import APIError

import certificates
import contract
import queue_admin
import receipt
import try_out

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

    def test_development_try_out_is_real_and_never_drains_other_work(self):
        self.command(APP, "publish", "--id", REQUEST)
        before = self.status()
        self.assertEqual(before["pending"], 1)
        adapter_root = self.root / "private"
        adapter_root.mkdir()
        template = ADMIN.with_name("try-out.conf").read_text()
        config = adapter_root / "private.conf"
        config.write_text(template.replace("127.0.0.1:4222", "127.0.0.1:-1").replace("/tmp/jetstream", "./state"))
        broker = subprocess.Popen(
            [Path(".tools/bin/nats-server").absolute(), "--ports_file_dir", adapter_root, "-c", config],
            cwd=adapter_root, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
        )
        self.addCleanup(self.stop, broker)
        ports = adapter_root / f"nats-server_{broker.pid}.ports"
        deadline = time.monotonic() + 5
        while not ports.exists() and time.monotonic() < deadline and broker.poll() is None:
            time.sleep(0.02)
        address, = json.loads(ports.read_bytes())["nats"]
        self.assertRegex(address, r"^nats://127\.0\.0\.1:[0-9]+$")

        class Adapter(try_out.Adapter):
            broker_port = urlsplit(address).port

        httpd = HTTPServer(("127.0.0.1", 0), Adapter)
        httpd.database = adapter_root / "results.db"
        thread = threading.Thread(target=httpd.serve_forever, args=(0.03,), daemon=True)
        thread.start()
        self.addCleanup(httpd.server_close)
        self.addCleanup(thread.join)
        self.addCleanup(httpd.shutdown)

        def call(message=None, expected=200):
            with closing(http.client.HTTPConnection(*httpd.server_address, timeout=6)) as conn:
                if message is None:
                    conn.request("GET", "/health")
                else:
                    conn.request("POST", "/try", json.dumps(message), {
                        "Content-Type": "application/json", "X-OSP-Receipt-Digest": try_out.DIGEST,
                    })
                response = conn.getresponse()
                self.assertEqual(response.status, expected)
                self.assertEqual(response.getheader("Content-Type"), "application/json")
                self.assertIsNone(response.getheader("Content-Encoding"))
                data = response.read()
                self.assertTrue(0 < len(data) <= 1024)
                self.assertEqual(int(response.getheader("Content-Length")), len(data))
                return json.loads(data)

        self.assertEqual(call(), {"environment": "development", "digest": try_out.DIGEST})
        message = contract.request(REQUEST)
        for number, status in enumerate(("processed", "duplicate"), 1):
            self.assertEqual(call(message), {**message, "status": status, "sequence": number, "environment": "development"})
        self.assertEqual(call({**message, "paymentId": "payment-ffffffffffffffff"}, 409), {})
        self.assertEqual(call({**message, "environment": "production"}, 400), {})
        self.assertEqual(self.status(), before)
        self.assertEqual(self.worker(), f"processed {REQUEST} delivery=1\nacknowledged {REQUEST}")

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
