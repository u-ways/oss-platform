"""Offline tests for broker ownership, exact configuration and private certificate generation."""

from pathlib import Path
import tempfile
import unittest
from unittest.mock import AsyncMock, Mock

from nats.js import api
from nats.js.errors import NotFoundError

import certificates
import queue_admin as admin


class Queue(unittest.IsolatedAsyncioTestCase):
    def setUp(self):
        self.stream = Mock(config=api.StreamConfig(**admin.QUEUE), state=Mock(messages=1, consumer_count=1))
        self.pool = Mock(config=api.ConsumerConfig(**admin.POOL), paused=False, num_pending=1, num_ack_pending=0, num_redelivered=0)
        self.js = AsyncMock()
        self.js.stream_info.return_value = self.stream
        self.js.consumer_info.return_value = self.pool

    async def test_reapply_and_status_do_not_write(self):
        for provision in (True, False):
            self.assertEqual((await admin.check(self.js, provision))["stored"], 1)
        self.js.add_stream.assert_not_awaited()
        self.js.add_consumer.assert_not_awaited()

    async def test_missing_consumer_created_only_for_empty_slot_on_provision(self):
        self.js.consumer_info.side_effect = NotFoundError()
        self.js.add_consumer.return_value = self.pool
        with self.assertRaises(NotFoundError):
            await admin.check(self.js, True)
        self.stream.state.consumer_count = 0
        with self.assertRaises(NotFoundError):
            await admin.check(self.js, False)
        self.js.add_consumer.assert_not_awaited()
        await admin.check(self.js, True)
        self.js.add_consumer.assert_awaited_once_with(admin.STREAM, **admin.POOL)

    async def test_drift_stops_provision_and_readback(self):
        for config, key, changed in (
            (self.stream.config, "discard", api.DiscardPolicy.OLD), (self.stream.config, "subjects", ["unrelated"]),
            (self.pool.config, "ack_policy", api.AckPolicy.NONE), (self.pool.config, "deliver_subject", "push"),
            (self.pool.config, "max_deliver", -1),
        ):
            original = getattr(config, key)
            setattr(config, key, changed)
            for provision in (True, False):
                with self.subTest(field=key, provision=provision), self.assertRaises(ValueError):
                    await admin.check(self.js, provision)
            setattr(config, key, original)
        self.js.add_stream.assert_not_awaited()
        self.js.add_consumer.assert_not_awaited()


class Certificates(unittest.TestCase):
    def test_ephemeral_signer_and_per_role_private_keys(self):
        with tempfile.TemporaryDirectory() as temporary:
            directory = Path(temporary)
            with self.assertRaises(ValueError):
                certificates.generate(directory, "invalid\nsubjectAltName=DNS:other")
            certificates.generate(directory, "receipt-queue.example.svc.cluster.local")
            roles = ["broker", "worker", "publisher", "operator"]
            expected = {"ca.crt"} | {f"{r}.{ext}" for r in roles for ext in ("crt", "key")}
            self.assertEqual({path.name for path in directory.iterdir()}, expected)
            keys = list(directory.glob("*.key"))
            self.assertTrue(all(key.stat().st_mode & 0o077 == 0 for key in keys))
            self.assertEqual(len({key.read_bytes() for key in keys}), len(roles))
            with self.assertRaises(ValueError):
                certificates.generate(directory, "receipt-queue.example.svc.cluster.local")
