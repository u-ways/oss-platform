"""Send one synthetic request or record one result from the durable pull consumer."""

import argparse
import asyncio
from contextlib import closing
import json
import logging
from pathlib import Path
import secrets
import sqlite3
import ssl
import sys

import nats
from nats.js.errors import APIError

import contract

STREAM = "RECEIPTS"
CONSUMER = "WORKER"


class Failed(Exception):
    """A safe diagnostic which contains no raw payload or transport error."""


async def connection_error(_error):
    print("NATS connection or permission error", file=sys.stderr)


async def connect(host: str, port: int, tls: Path, role: str, *, target=None, error_cb=connection_error):
    context = ssl.create_default_context(cafile=tls / "ca.crt")
    context.load_cert_chain(tls / f"{role}.crt", tls / f"{role}.key")
    return await nats.connect(
        f"tls://{target or host}:{port}", tls=context, tls_hostname=host, tls_handshake_first=True,
        allow_reconnect=False, inbox_prefix=f"_INBOX.{role}", error_cb=error_cb,
    )


async def publish(js, schema, request_id):
    payload = contract.request(request_id)
    contract.validate(payload, schema)
    try:
        ack = await js.publish(
            contract.SUBJECT, json.dumps(payload).encode(), stream=STREAM, headers={"Nats-Msg-Id": request_id}
        )
    except APIError as error:
        raise Failed(f"rejected {request_id} by JetStream ({error.err_code})") from None
    except (OSError, nats.errors.Error, ValueError, TypeError):
        raise Failed(f"storage unconfirmed for {request_id}") from None
    if ack.stream != STREAM or type(ack.seq) is not int or ack.seq < 1:
        raise Failed(f"storage unconfirmed for {request_id}")
    outcome = "already accepted" if ack.duplicate else "queued"
    print(f"{outcome} {request_id} sequence={ack.seq}")


def record(db, payload):
    """Commit a synthetic result before acknowledging, even across process restarts."""
    key, payment = payload["requestId"], payload["paymentId"]
    with closing(sqlite3.connect(db, timeout=1)) as connection, connection:
        connection.execute("CREATE TABLE IF NOT EXISTS receipts (request_id TEXT PRIMARY KEY, payment_id TEXT NOT NULL)")
        if connection.execute("INSERT INTO receipts VALUES (?, ?) ON CONFLICT(request_id) DO NOTHING", (key, payment)).rowcount:
            return "processed"
        if connection.execute("SELECT payment_id FROM receipts WHERE request_id = ?", (key,)).fetchone() != (payment,):
            raise ValueError("conflicting request")
        return "duplicate"


async def work(js, schema, db, interrupt):
    subscription = await js.pull_subscribe_bind(stream=STREAM, consumer=CONSUMER)
    try:
        item, = await subscription.fetch(1, timeout=5)
    except nats.errors.TimeoutError:
        raise Failed("no delivery confirmed within five seconds") from None
    delivery = item.metadata.num_delivered
    try:
        payload = contract.decode(item.data)
        contract.validate(payload, schema)
        outcome = record(db, payload)
    except (ValueError, RecursionError):
        await item.nak()
        raise Failed(f"invalid receipt sequence={item.metadata.sequence.stream} delivery={delivery}") from None
    request_id = payload["requestId"]
    print(f"{outcome} {request_id} delivery={delivery}", flush=True)
    if interrupt:
        raise Failed("interrupted before acknowledgement")
    await item.ack_sync()
    print(f"acknowledged {request_id}")


async def run(args):
    schema = contract.message(contract.load())["payload"]
    role = "publisher" if args.command == "publish" else "worker"
    nc = await connect(args.host, args.port, args.tls, role)
    try:
        if role == "publisher":
            await publish(nc.jetstream(), schema, args.id if args.id is not None else "receipt-" + secrets.token_hex(8))
        else:
            await work(nc.jetstream(), schema, args.db, args.interrupt)
    finally:
        await nc.close()


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="command", required=True)
    for name in ("publish", "work"):
        command = commands.add_parser(name)
        command.add_argument("--host", required=True)
        command.add_argument("--port", type=int, default=4222)
        command.add_argument("--tls", type=Path, default=Path("/tls"))
        if name == "publish":
            command.add_argument("--id")
        else:
            command.add_argument("--db", type=Path, default=Path("/results/receipts.db"))
            command.add_argument("--interrupt", action="store_true")
    logging.getLogger("asyncio").setLevel(logging.ERROR)
    try:
        asyncio.run(run(parser.parse_args()))
    except Failed as failure:
        sys.exit(str(failure))
    except (OSError, nats.errors.Error, ValueError, sqlite3.Error, RecursionError):
        sys.exit("receipt operation failed or unconfirmed")
