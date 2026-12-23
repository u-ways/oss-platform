"""Prove a private Try Out route without talking to the lab."""

from contextlib import redirect_stdout
from copy import deepcopy
import http.client
from http.server import HTTPServer
import io
import json
import threading
import unittest
from unittest.mock import AsyncMock, patch

import cluster
import contract
from lifecycle import Queue, Refused
import manifests as m
from runner import Runner
from test_lifecycle import FakeCluster
from test_manifests import CELLS, POLICIES
import try_out

POLICY = POLICIES, CELLS.payments, m.RUNNER
ALIAS = "services", m.CONTROL, m.RUNNER
DEPLOYMENT = "deployments.apps", CELLS.payments, m.RUNNER
REQUEST = contract.request("receipt-0123456789abcdef")


class RunnerCluster(FakeCluster):
    def __init__(self):
        super().__init__()
        self.objects["namespaces", "", m.CONTROL] = {
            "metadata": {"name": m.CONTROL, "labels": {m.NS_NAME: m.CONTROL, m.MANAGED: "oss-platform"}},
        }
        self.objects["deployments.apps", m.CONTROL, "backstage"] = {
            "metadata": {}, "spec": {"template": {"metadata": {"labels": m.BACKSTAGE}}},
        }
        self.health = {"environment": "development", "digest": try_out.DIGEST}

    def runner_health(self):
        return self.health

    def create(self, doc):
        obj = super().create(doc)
        if cluster.key(obj) == DEPLOYMENT:
            self.objects["replicasets.apps", CELLS.payments, "rs"] = {
                "metadata": {"uid": "rs", "ownerReferences": [{"uid": m.RUNNER, "controller": True}]},
            }
            self.objects["pods", CELLS.payments, "runner"] = {
                "metadata": {"name": "runner", "labels": m.labels("runner"),
                             "ownerReferences": [{"kind": "ReplicaSet", "uid": "rs", "name": "rs", "controller": True}]},
                "status": {"conditions": [{"type": "Ready", "status": "True"}]},
            }
        return obj

    def delete(self, obj):
        if cluster.key(obj) == DEPLOYMENT:
            del self.objects["replicasets.apps", CELLS.payments, "rs"]
            del self.objects["pods", CELLS.payments, "runner"]
        super().delete(obj)


class Install(unittest.TestCase):
    def setUp(self):
        capture = redirect_stdout(io.StringIO())
        capture.__enter__()
        self.addCleanup(capture.__exit__, None, None, None)
        self.cluster = RunnerCluster()
        self.objects = self.cluster.objects
        Queue(self.cluster).install(True)
        self.cluster.writes.clear()

    def test_private_route_never_mounts_shared_access(self):
        Runner(self.cluster).install(True)
        self.assertEqual(len(self.cluster.writes), 5)
        self.assertEqual(self.objects[ALIAS]["spec"]["externalName"], f"{m.RUNNER}.{CELLS.payments}.svc.cluster.local")
        pod = self.objects[DEPLOYMENT]["spec"]["template"]["spec"]
        self.assertFalse(pod["automountServiceAccountToken"])
        self.assertFalse(any("secret" in volume or "persistentVolumeClaim" in volume for volume in pod["volumes"]))
        self.assertEqual([p["containerPort"] for c in pod["containers"] for p in c.get("ports", [])], [8080])
        self.assertNotIn(CELLS.platform, json.dumps(pod))
        self.assertIn('listen: "127.0.0.1:4222"', self.objects["configmaps", CELLS.payments, m.RUNNER]["data"]["try-out.conf"])
        rule = self.objects[POLICY]["spec"]
        self.assertEqual(rule["policyTypes"], ["Ingress", "Egress"])
        self.assertNotIn("egress", rule)
        peer, = rule["ingress"][0]["from"]
        self.assertEqual(peer["namespaceSelector"]["matchLabels"][m.NS_NAME], m.CONTROL)
        self.assertEqual(peer["podSelector"]["matchLabels"]["app.kubernetes.io/component"], "backstage")

    def test_dry_run_reapply_and_scoped_withdrawal(self):
        original = deepcopy(self.objects)
        Runner(self.cluster).install(False)
        self.assertFalse(self.cluster.writes)
        Runner(self.cluster).install(True)
        self.cluster.writes.clear()
        self.cluster.counts.update(stored=1, pending=1)
        Runner(self.cluster).install(True)
        Runner(self.cluster).verify()
        Queue(self.cluster).verify(True)
        Runner(self.cluster).remove(False)
        with self.assertRaisesRegex(Refused, "withdraw the receipt runner"):
            Queue(self.cluster).remove(True, False)
        self.assertFalse(self.cluster.writes)
        Runner(self.cluster).remove(True)
        self.assertEqual(self.cluster.writes[0], ("delete", ALIAS))
        self.assertEqual(self.cluster.writes[-1], ("delete", POLICY))
        self.assertEqual(self.objects, original)
        self.assertEqual(self.cluster.counts["stored"], 1)
        self.assertFalse(self.cluster.deliveries)

    def test_refuse_foreign_access_or_target_before_writes(self):
        for addr, value in (
            (ALIAS, {"metadata": {"name": m.RUNNER}}),
            (("networkpolicies.networking.k8s.io", CELLS.payments, "extra"), {
                "metadata": {"name": "extra", "namespace": CELLS.payments},
                "spec": {"podSelector": {}, "policyTypes": ["Ingress"], "ingress": [{}]},
            }),
            (("networkpolicies.networking.k8s.io", CELLS.payments, "overlap"), {
                "metadata": {"name": "overlap", "namespace": CELLS.payments},
                "spec": {"podSelector": {"matchExpressions": [{"key": "pod-template-hash", "operator": "Exists"}]},
                         "policyTypes": ["Egress"], "egress": [{}]},
            }),
            (("pods", CELLS.payments, "foreign"), {"metadata": {"name": "foreign", "labels": m.labels("runner")}}),
        ):
            self.objects[addr] = value
            with self.assertRaises(Refused):
                Runner(self.cluster).install(True)
            del self.objects[addr]
        self.cluster.digest = "unreviewed"
        with self.assertRaisesRegex(Refused, "receipt API unavailable"):
            Runner(self.cluster).install(True)
        self.assertFalse(self.cluster.writes)

    def test_unsafe_admission_stops_before_exposing_a_pod(self):
        create = self.cluster.create

        def admit(doc):
            current = create(doc)
            if cluster.key(doc) == POLICY:
                current["spec"]["egress"] = [{}]
            return current

        with patch.object(self.cluster, "create", side_effect=admit), self.assertRaisesRegex(Refused, "network policy"):
            Runner(self.cluster).install(True)
        self.assertEqual(self.cluster.writes, [("create", POLICY)])

    def test_only_the_reviewed_pair_can_be_verified(self):
        Runner(self.cluster).install(True)
        self.cluster.health["environment"] = "staging"
        with self.assertRaisesRegex(Refused, "unhealthy"):
            Runner(self.cluster).verify()
        self.objects[ALIAS]["spec"]["externalName"] = "other"
        with self.assertRaisesRegex(Refused, "conflicting"):
            Runner(self.cluster).verify()


class Adapter(unittest.TestCase):
    def setUp(self):
        self.server = HTTPServer(("127.0.0.1", 0), try_out.Adapter)
        self.server.database = ":memory:"
        thread = threading.Thread(target=self.server.serve_forever, args=(0.02,), daemon=True)
        thread.start()
        self.addCleanup(self.server.server_close)
        self.addCleanup(thread.join)
        self.addCleanup(self.server.shutdown)

    def post(self, raw, *, path="/try", digest=try_out.DIGEST):
        conn = http.client.HTTPConnection(*self.server.server_address, timeout=2)
        try:
            conn.request("POST", path, raw, {"Content-Type": "application/json", "X-OSP-Receipt-Digest": digest})
            response = conn.getresponse()
            return response.status, response.read()
        finally:
            conn.close()

    def test_reject_ambiguity_before_delivery(self):
        with patch("try_out.deliver") as send:
            for payload in ({**REQUEST, "environment": "development"}, {**REQUEST, "subject": "other"},
                            {**REQUEST, "paymentId": "live"}, {}, []):
                self.assertEqual(self.post(json.dumps(payload)), (400, b"{}"))
            self.assertEqual(self.post(json.dumps(REQUEST).replace("{", '{"requestId":"duplicate",')), (400, b"{}"))
            self.assertEqual(self.post(b"x" * 1025), (400, b"{}"))
            self.assertEqual(self.post(json.dumps(REQUEST), digest="old"), (409, b"{}"))
            self.assertEqual(self.post(json.dumps(REQUEST), path="/try?environment=staging"), (404, b"{}"))
            send.assert_not_called()

    def test_uncertain_and_conflicting_results_are_not_retried(self):
        with patch("try_out.deliver", side_effect=[TimeoutError("untrusted"), None]) as send:
            self.assertEqual(self.post(json.dumps(REQUEST)), (503, b"{}"))
            self.assertEqual(self.post(json.dumps(REQUEST)), (409, b"{}"))
            self.assertEqual(send.call_count, 2)


class Delivery(unittest.IsolatedAsyncioTestCase):
    async def test_wrong_sequence_cannot_be_processed(self):
        nc, js = AsyncMock(), AsyncMock()
        nc.jetstream = unittest.mock.Mock(return_value=js)
        item = AsyncMock()
        item.data = json.dumps(REQUEST).encode()
        item.subject = contract.SUBJECT
        item.metadata.sequence.stream = 42
        js.publish.return_value.stream, js.publish.return_value.seq = "TRY", 11
        js.pull_subscribe_bind.return_value.fetch.return_value = [item]
        with patch("try_out.nats.connect", return_value=nc), patch("try_out.receipt.record") as worker:
            with self.assertRaisesRegex(ValueError, "unconfirmed"):
                await try_out.deliver(4222, ":memory:", REQUEST)
            worker.assert_not_called()
            item.ack_sync.assert_not_awaited()
            nc.close.assert_awaited_once()
