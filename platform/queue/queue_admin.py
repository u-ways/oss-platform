"""Check the exact receipt stream and consumer, optionally creating them when absent."""

import argparse
import asyncio
import json
import logging
from pathlib import Path
import sys

import nats
from nats.js import api
from nats.js.errors import NotFoundError

from contract import SUBJECT
from receipt import CONSUMER, STREAM, connect

QUEUE = dict(
    name=STREAM, subjects=[SUBJECT], storage=api.StorageType.FILE, retention=api.RetentionPolicy.WORK_QUEUE,
    discard=api.DiscardPolicy.NEW, max_consumers=1, max_msgs=32, max_bytes=32768, max_msg_size=1024,
    max_age=86400, num_replicas=1, duplicate_window=120,
)
POOL = dict(
    name=CONSUMER, durable_name=CONSUMER, filter_subject=SUBJECT, ack_policy=api.AckPolicy.EXPLICIT,
    ack_wait=2, max_deliver=3, max_ack_pending=1,
)


async def check(js, provision):
    try:
        stream = await js.stream_info(STREAM)
    except NotFoundError:
        if not provision:
            raise
        stream = await js.add_stream(**QUEUE)
    cfg = stream.config
    if any(getattr(cfg, key) != value for key, value in QUEUE.items()) or any((
        cfg.no_ack, cfg.mirror, cfg.sources, cfg.republish, cfg.subject_transform, cfg.allow_msg_ttl, cfg.allow_rollup_hdrs, cfg.sealed
    )):
        raise ValueError("unexpected receipt stream")
    try:
        pool = await js.consumer_info(STREAM, CONSUMER)
    except NotFoundError:
        if not provision or stream.state.consumer_count:
            raise
        pool = await js.add_consumer(STREAM, **POOL)
    cfg = pool.config
    if any(getattr(cfg, key) != value for key, value in POOL.items()) or any((
        cfg.deliver_subject, cfg.filter_subjects, cfg.inactive_threshold, cfg.backoff, cfg.headers_only, cfg.mem_storage, pool.paused
    )):
        raise ValueError("unexpected receipt consumer")
    return {
        "stored": stream.state.messages, "pending": pool.num_pending, "unacked": pool.num_ack_pending, "redelivered": pool.num_redelivered
    }


async def run(args):
    # kubectl forwards to loopback. Authenticate the broker by its private DNS name.
    nc = await connect(args.host, args.port, args.tls, "operator", target="127.0.0.1")
    try:
        return await check(nc.jetstream(), args.command == "provision")
    finally:
        await nc.close()


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("command", choices=["provision", "status"])
    parser.add_argument("--host", required=True)
    parser.add_argument("--port", required=True, type=int)
    parser.add_argument("--tls", required=True, type=Path)
    logging.getLogger("asyncio").setLevel(logging.ERROR)
    try:
        print(json.dumps(asyncio.run(run(parser.parse_args()))))
    except (OSError, ValueError, nats.errors.Error) as error:
        sys.exit(f"receipt queue unavailable, missing or in conflict ({type(error).__name__})")
