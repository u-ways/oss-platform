"""Offline checks against the application document, with no broker or network."""

from contextlib import redirect_stdout
import io
import json
from pathlib import Path
import sqlite3
import tempfile
import unittest
from unittest.mock import AsyncMock, Mock

from nats.js.api import PubAck
from nats.js.errors import APIError

import contract
import receipt


class Contract(unittest.TestCase):
    def test_rejects_unsupported_or_ambiguous_contracts_without_resolution(self):
        with tempfile.TemporaryDirectory() as folder:
            path = Path(folder) / "asyncapi.yaml"
            for key, value in (
                ("asyncapi", "2.6.0"),
                ("operations.requestReceipt.action", "receive"),
                ("operations.requestReceipt.channel.$ref", "https://invalid.example/contract"),
                ("channels.receipts.address", "payments.*"),
                ("channels.receipts.messages.ReceiptRequested.contentType", "text/plain"),
                ("channels.receipts.messages.ReceiptRequested.payload.$ref", "file:///tmp/schema"),
                ("channels.receipts.messages.ReceiptRequested.payload.additionalProperties", True),
                ("channels.receipts.messages.ReceiptRequested.payload.properties.requestId.pattern", ".*"),
                ("channels.receipts.messages.ReceiptRequested.examples", [{"payload": {}}]),
                ("channels.receipts.messages.ReceiptRequested.examples", []),
                ("channels.receipts.messages.ReceiptRequested.examples", [{"payload": contract.request("not-synthetic")}]),
            ):
                with self.subTest(field=key, value=value):
                    document = contract.load()
                    parent = document
                    *parts, field = key.split(".")
                    for part in parts:
                        parent = parent[part]
                    parent[field] = value
                    path.write_text(json.dumps(document))
                    with self.assertRaises(ValueError):
                        contract.load(path)
            with self.assertRaises(ValueError):
                contract.decode(b'{"x":1,"x":2}')
            for raw in (b"[" * 9000, b"\xff"):
                path.write_bytes(raw)
                with self.assertRaises(ValueError):
                    contract.load(path)

    def test_rejects_extra_fields_wrong_types_and_non_synthetic_ids(self):
        msg = contract.message(contract.load())
        example = msg["examples"][0]["payload"]
        contract.validate(example, msg["payload"])
        for invalid in (
            None, [], {}, {**example, "email": "test@example.invalid"}, {**example, "requestId": False},
            {**example, "paymentId": 123}, {**example, "requestId": example["requestId"] + "\n"},
        ):
            with self.subTest(payload=invalid), self.assertRaises(ValueError):
                contract.validate(invalid, msg["payload"])


class Receipt(unittest.IsolatedAsyncioTestCase):
    def setUp(self):
        msg = contract.message(contract.load())
        self.schema = msg["payload"]
        self.payload = msg["examples"][0]["payload"]
        self.key = self.payload["requestId"]
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.db = Path(temporary.name) / "results.db"
        self.js = Mock()
        self.js.publish = AsyncMock(return_value=PubAck(stream=receipt.STREAM, seq=1))
        self.item = Mock(data=json.dumps(self.payload).encode(), ack_sync=AsyncMock(), nak=AsyncMock())
        self.item.metadata.num_delivered = 1
        self.js.pull_subscribe_bind = AsyncMock(return_value=Mock(fetch=AsyncMock(return_value=[self.item])))
        capture = redirect_stdout(io.StringIO())
        self.log = capture.__enter__()
        self.addCleanup(capture.__exit__, None, None, None)

    async def test_publisher_and_worker_use_the_same_example_and_schema(self):
        await receipt.publish(self.js, self.schema, self.key)
        (subject, data), kwargs = self.js.publish.await_args
        self.assertEqual(subject, contract.SUBJECT)
        self.assertEqual(kwargs["headers"], {"Nats-Msg-Id": self.key})
        self.assertEqual(contract.decode(data), self.payload)
        self.item.data = data
        await receipt.work(self.js, self.schema, self.db, False)
        self.item.ack_sync.assert_awaited_once()
        self.item.nak.assert_not_awaited()
        self.assertIn(f"acknowledged {self.key}", self.log.getvalue())

    async def test_requests_need_validation_and_positive_storage_acknowledgement(self):
        with self.assertRaises(ValueError):
            await receipt.publish(self.js, self.schema, "invalid")
        self.js.publish.assert_not_awaited()
        self.js.publish.return_value = PubAck(stream="OTHER", seq=1)
        with self.assertRaisesRegex(receipt.Failed, "unconfirmed"):
            await receipt.publish(self.js, self.schema, self.key)
        for error, outcome in ((TimeoutError(), "unconfirmed"), (APIError(description="private"), "rejected")):
            self.js.publish.side_effect = error
            with self.assertRaisesRegex(receipt.Failed, outcome) as caught:
                await receipt.publish(self.js, self.schema, self.key)
            self.assertNotIn("private", str(caught.exception))
        self.assertEqual(self.log.getvalue(), "")

    async def test_malformed_or_conflicting_work_never_gets_a_success_ack(self):
        receipt.record(self.db, self.payload)
        for body in (b"do-not-log", b"[]", json.dumps({**self.payload, "paymentId": "payment-aaaaaaaaaaaaaaaa"}).encode()):
            self.item.data = body
            with self.assertRaisesRegex(receipt.Failed, "invalid receipt") as caught:
                await receipt.work(self.js, self.schema, self.db, False)
            self.assertNotIn(body.decode(), str(caught.exception))
        self.assertEqual(self.item.nak.await_count, 3)
        self.item.ack_sync.assert_not_awaited()
        self.assertEqual(self.log.getvalue(), "")

    async def test_failed_result_storage_never_acknowledges(self):
        with self.assertRaises(sqlite3.Error):
            await receipt.work(self.js, self.schema, self.db.parent, False)
        self.item.ack_sync.assert_not_awaited()
        self.assertEqual(self.log.getvalue(), "")

    async def test_replay_after_uncertain_ack_reads_the_committed_result(self):
        self.item.ack_sync.side_effect = TimeoutError()
        with self.assertRaises(TimeoutError):
            await receipt.work(self.js, self.schema, self.db, False)
        self.assertNotIn("acknowledged", self.log.getvalue())
        self.item.ack_sync.side_effect = None
        await receipt.work(self.js, self.schema, self.db, False)
        self.assertIn("duplicate", self.log.getvalue())
        self.assertIn("acknowledged", self.log.getvalue())
