"""Run one synthetic receipt at a time through this Pod's private JetStream."""

import asyncio
import hashlib
from http.server import BaseHTTPRequestHandler, HTTPServer
import json
import logging
from pathlib import Path
import sqlite3
import tempfile

import nats
from nats.js import api

import contract
import receipt

DIGEST = hashlib.sha256(contract.DOCUMENT.read_bytes()).hexdigest()
SCHEMA = contract.message(contract.load())["payload"]


async def quiet(_error):
    pass


async def deliver(port, database, payload):
    # This instance never receives a target, subject, session or NATS credentials from a caller.
    nc = await nats.connect(
        f"nats://127.0.0.1:{port}", allow_reconnect=False, connect_timeout=1, error_cb=quiet,
    )
    try:
        js = nc.jetstream(timeout=1)
        if payload is None:
            await js.account_info()
            return {"environment": "development", "digest": DIGEST}
        # One slot. A failed attempt expires on its own. Never drain an earlier request.
        await js.add_stream(
            name="TRY", subjects=[contract.SUBJECT], storage=api.StorageType.MEMORY,
            retention=api.RetentionPolicy.WORK_QUEUE, discard=api.DiscardPolicy.NEW,
            max_consumers=1, max_msgs=1, max_msg_size=1024, max_bytes=4096, max_age=15,
            duplicate_window=5, num_replicas=1,
        )
        await js.add_consumer(
            "TRY", name="RUN", durable_name="RUN", filter_subject=contract.SUBJECT,
            ack_policy=api.AckPolicy.EXPLICIT, max_deliver=1, ack_wait=5, max_ack_pending=1,
        )
        consumer = await js.pull_subscribe_bind(stream="TRY", consumer="RUN")
        sent = await js.publish(contract.SUBJECT, json.dumps(payload).encode(), stream="TRY")
        item, = await consumer.fetch(1, timeout=1)
        message = contract.decode(item.data)
        contract.validate(message, SCHEMA)
        if (sent.stream != "TRY" or sent.seq < 1 or item.metadata.sequence.stream != sent.seq
                or item.subject != contract.SUBJECT or message != payload):
            raise ValueError("unconfirmed delivery")
        try:
            status = receipt.record(database, message)
        except ValueError:
            # The same request ID was already used with a different synthetic payment.
            await item.ack_sync(timeout=1)
            return None
        await item.ack_sync(timeout=1)
        return {**message, "environment": "development", "sequence": sent.seq, "status": status}
    finally:
        await nc.close()


class Adapter(BaseHTTPRequestHandler):
    timeout = 2
    broker_port = 4222

    def log_message(self, *_args):
        pass

    def reply(self, code, result=None):
        data = json.dumps(result or {}).encode()
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Cache-Control", "no-store")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def run_one(self, payload):
        try:
            result = asyncio.run(asyncio.wait_for(deliver(self.broker_port, self.server.database, payload), 4))
        except (OSError, nats.errors.Error, ValueError, sqlite3.Error, TimeoutError):
            return self.reply(503)
        return self.reply(409 if result is None else 200, result)

    def do_GET(self):
        if self.path != "/health":
            return self.reply(404)
        return self.run_one(None)

    def do_POST(self):
        if self.path != "/try":
            return self.reply(404)
        if self.headers.get_all("X-OSP-Receipt-Digest") != [DIGEST]:
            return self.reply(409)
        size = self.headers.get("Content-Length", "")
        if (self.headers.get_all("Content-Type") != ["application/json"] or self.headers.get_all("Content-Length") != [size]
                or self.headers.get("Transfer-Encoding") is not None or self.headers.get("Content-Encoding") is not None
                or not size.isdecimal() or len(size) > 4 or not 0 < int(size) <= 1024):
            return self.reply(400)
        try:
            raw = self.rfile.read(int(size))
            if len(raw) != int(size):
                return self.reply(400)
            payload = contract.decode(raw)
            contract.validate(payload, SCHEMA)
        except (OSError, ValueError, RecursionError):
            return self.reply(400)
        return self.run_one(payload)


if __name__ == "__main__":
    logging.getLogger("asyncio").setLevel(logging.ERROR)
    with tempfile.TemporaryDirectory() as tmp, HTTPServer(("0.0.0.0", 8080), Adapter) as server:
        server.database = Path(tmp) / "results.db"
        server.serve_forever()
