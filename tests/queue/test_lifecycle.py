"""Exercise the delegated operator's complete decision path without a kubeconfig."""

import base64
from contextlib import redirect_stdout
from copy import deepcopy
import hashlib
import io
import json
import subprocess
import unittest
from unittest.mock import patch

import cluster
import contract
from lifecycle import APP, BUNDLE, MARK, Queue, Refused, SOURCE
import manifests as m
from test_manifests import CELLS, Inventory, POLICIES

PUBLISHER = "components.openchoreo.dev", "team-payments", "receipt-publisher"
WORKER = "components.openchoreo.dev", "team-payments", "receipt-worker"
DEPLOYMENT = "deployments.apps", CELLS.platform, m.BROKER
CLAIM = "persistentvolumeclaims", CELLS.platform, "receipt-queue-data"
GRANT = POLICIES, CELLS.platform, m.BROKER
CODE = "configmaps", CELLS.payments, APP
SMOKE = "components.openchoreo.dev", "team-payments", "osp-smoke-api"
ADMIN = "operator.key"


class FakeCluster(Inventory):
    def __init__(self):
        super().__init__()
        self.objects[SMOKE] = {"kind": "Component", "metadata": {"name": "osp-smoke-api"}}
        self.objects[SOURCE] = {
            "kind": "Secret", "apiVersion": "v1", "data": {"original": "untouched"},
            "metadata": {"namespace": SOURCE[1], "name": SOURCE[2], "uid": "source", "resourceVersion": "1",
                         "labels": {m.MANAGED: "oss-platform"}},
        }
        self.writes = []
        self.admin_calls = []
        self.deliveries = []
        self.digest = hashlib.sha256(contract.DOCUMENT.read_bytes()).hexdigest()
        self.collision = False
        self.counts = {"stored": 0, "pending": 0, "unacked": 0, "redelivered": 0}

    def catalogue(self):
        return {"digest": self.digest, "collision": self.collision}

    def patch(self, old, *operations):
        addr = cluster.key(old)
        self.writes.append(("patch", addr))
        current = self.objects[addr]
        for operation in operations:
            parent = current
            *names, field = (token.replace("~1", "/") for token in operation["path"].strip("/").split("/"))
            for name in names:
                parent = parent[name]
            if operation["op"] == "remove":
                del parent[field]
            else:
                parent[field] = operation["value"]

    def create(self, doc):
        addr = cluster.key(doc)
        assert addr not in self.objects
        self.writes.append(("create", addr))
        current = self.objects[addr] = deepcopy(doc)
        current["metadata"].update(uid=addr[-1], resourceVersion="12", generation=1)
        if current["kind"] == "Component":
            current["spec"].pop("autoDeploy")
            current["status"] = {"conditions": [{"type": "Ready", "status": "True", "observedGeneration": 1}]}
        if addr == DEPLOYMENT:
            current["spec"]["template"]["spec"]["containers"][0]["terminationMessagePolicy"] = "File"
            self.objects["replicasets.apps", CELLS.platform, "rs"] = {"metadata": {
                "uid": "rs", "ownerReferences": [{"uid": m.BROKER, "kind": "Deployment", "controller": True}],
            }}
            self.objects["pods", CELLS.platform, "pod"] = {"metadata": {
                "name": "pod", "labels": {**m.labels("broker"), "pod-template-hash": "123"},
                "ownerReferences": [{"kind": "ReplicaSet", "uid": "rs", "name": "rs", "controller": True}],
            }, "status": {"conditions": [{"type": "Ready", "status": "True"}]}}
        return current

    def delete(self, doc):
        addr = cluster.key(doc)
        self.writes.append(("delete", addr))
        del self.objects[addr]
        if addr == DEPLOYMENT:
            del self.objects["replicasets.apps", CELLS.platform, "rs"]
            del self.objects["pods", CELLS.platform, "pod"]

    def admin(self, mode, cells, pod, files):
        assert pod == "pod" and cells == CELLS and ADMIN in files
        self.admin_calls.append(mode)
        return self.counts.copy()

    def run(self, pod):
        args = pod["spec"]["containers"][0]["args"]
        self.deliveries.append(args[0])
        if args[0] == "publish":
            self.request_id = args[-1]
            self.counts.update(stored=1, pending=1)
            return True, f"queued {self.request_id} sequence=3"
        if "--interrupt" in args:
            self.counts.update(pending=0, unacked=1)
            return False, f"processed {self.request_id} delivery=1\ninterrupted before acknowledgement"
        self.counts.update(stored=0, unacked=0)
        return True, f"duplicate {self.request_id} delivery=2\nacknowledged {self.request_id}"


class Lifecycle(unittest.TestCase):
    def setUp(self):
        self.cluster = FakeCluster()
        self.original = deepcopy(self.cluster.objects)
        self.output = io.StringIO()
        capture = redirect_stdout(self.output)
        capture.__enter__()
        self.addCleanup(capture.__exit__, None, None, None)

    def test_preview_does_not_generate_credentials_or_write_anything(self):
        with patch("lifecycle.credentials") as generate:
            Queue(self.cluster).install(False)
            generate.assert_not_called()
        self.assertIn("Dry run", self.output.getvalue())
        self.assertEqual(self.cluster.objects, self.original)
        self.assertEqual(self.cluster.admin_calls, [])

    def test_preflight_refuses_ambiguous_cells_foreign_resources_and_catalogue_conflicts(self):
        for collision in ({"kind": "Secret", "metadata": {}}, {"metadata": {"labels": {m.MANAGED: m.MANAGER}}}):
            self.cluster.objects[PUBLISHER] = collision
            with self.assertRaises(Refused):
                Queue(self.cluster).install(True)
        self.cluster.objects.pop(PUBLISHER)
        self.cluster.collision = True
        with self.assertRaisesRegex(Refused, "catalogue"):
            Queue(self.cluster).install(True)
        self.cluster.objects.pop(("namespaces", "", CELLS.payments))
        with self.assertRaisesRegex(Refused, "team-owned"):
            Queue(self.cluster)
        self.assertFalse(self.cluster.writes)

    def test_reapply_while_pending_and_separate_credentials(self):
        Queue(self.cluster).install(True)
        self.cluster.counts.update(stored=1, pending=1)
        installed = deepcopy(self.cluster.objects)
        files = json.loads(base64.b64decode(installed[SOURCE]["data"][BUNDLE]))["files"]
        for role in m.ROLES:
            ns = CELLS.platform if role == "broker" else CELLS.payments
            secret = installed["secrets", ns, f"receipt-{role}-tls"]
            self.assertEqual(secret["metadata"]["annotations"]["oss-platform.dev/derived-from"], "/".join(SOURCE[1:]))
            data = secret["data"]
            self.assertEqual(set(data), {"ca.crt", f"{role}.crt", f"{role}.key"})
            self.assertEqual(data[f"{role}.key"], files[f"{role}.key"])
        self.cluster.writes.clear()
        Queue(self.cluster).install(True)
        self.assertEqual(Queue(self.cluster).verify(True)["pending"], 1)
        self.assertEqual(self.cluster.admin_calls, ["provision", "provision", "status"])
        self.assertEqual(self.cluster.objects, installed)
        self.assertFalse(self.cluster.writes)
        for material in files.values():
            self.assertNotIn(material, self.output.getvalue())
        self.assertNotIn("PRIVATE KEY", self.output.getvalue())

    def test_add_only_missing_client_source_links_without_provisioning_or_delivery(self):
        Queue(self.cluster).install(True)
        self.cluster.writes.clear()
        self.cluster.admin_calls.clear()
        self.cluster.counts.update(stored=1, pending=1)
        publisher = self.cluster.objects[PUBLISHER]["metadata"]["annotations"]
        publisher["extra"] = "preserved"
        expected = deepcopy(self.cluster.objects)
        for field in m.CLIENT_SOURCE:
            del publisher[field]
        del self.cluster.objects[WORKER]["metadata"]["annotations"]["backstage.io/source-location"]
        Queue(self.cluster).install(False)
        for client in (PUBLISHER, WORKER):
            self.assertIn(f"annotate {client[0]} {client[1]}/{client[2]}", self.output.getvalue())
        self.assertFalse(self.cluster.writes)
        with patch.object(self.cluster, "patch", wraps=self.cluster.patch) as update:
            Queue(self.cluster).install(True)
            self.assertEqual([len(call.args) - 1 for call in update.call_args_list], [2, 1])
        self.assertEqual(self.cluster.writes, [("patch", PUBLISHER), ("patch", WORKER)])
        self.assertEqual(self.cluster.admin_calls, ["status"])
        self.assertFalse(self.cluster.deliveries)
        self.assertEqual(self.cluster.objects, expected)
        self.assertEqual(set(Queue(self.cluster).actions.values()), {"keep"})
        self.assertEqual(Queue(self.cluster).verify(True)["pending"], 1)

    def test_missing_source_does_not_excuse_conflicts_or_allow_adoption(self):
        Queue(self.cluster).install(True)
        self.cluster.writes.clear()
        del self.cluster.objects[PUBLISHER]["metadata"]["annotations"]["github.com/project-slug"]
        worker = self.cluster.objects[WORKER]
        for mutate in (
            lambda obj: obj["metadata"]["annotations"].update({"github.com/project-slug": "different/project"}),
            lambda obj: obj["metadata"]["annotations"].update({"backstage.io/source-location": "url:https://example.org"}),
            lambda obj: obj["metadata"]["annotations"].pop(MARK),
            lambda obj: obj["metadata"]["labels"].pop(m.MANAGED),
            lambda obj: obj["spec"].update(autoDeploy=True),
        ):
            obj = self.cluster.objects[WORKER] = deepcopy(worker)
            mutate(obj)
            with self.assertRaises(Refused):
                Queue(self.cluster).install(True)
        self.assertFalse(self.cluster.writes)

    def test_only_client_code_updates_in_place(self):
        Queue(self.cluster).install(True)
        self.cluster.writes.clear()
        self.cluster.objects[CODE]["data"]["asyncapi.yaml"] = "older"
        with self.assertRaisesRegex(Refused, "out-of-date"):
            Queue(self.cluster).verify(True)
        Queue(self.cluster).install(True)
        self.assertEqual(self.cluster.writes, [("patch", CODE)])
        self.assertEqual(self.cluster.objects[CODE]["data"]["asyncapi.yaml"], contract.DOCUMENT.read_text())
        self.cluster.digest = None
        with self.assertRaisesRegex(Refused, "receipt API"):
            Queue(self.cluster).verify(True)
        Queue(self.cluster).verify(False)

    def test_recreated_payments_cell_cannot_inherit_credentials(self):
        Queue(self.cluster).install(True)
        Queue(self.cluster).remove(True, False)
        self.cluster.writes.clear()
        self.cluster.objects["namespaces", "", CELLS.payments]["metadata"]["uid"] = "replacement"
        with self.assertRaisesRegex(Refused, "different development cell"):
            Queue(self.cluster).install(True)
        self.assertFalse(self.cluster.writes)

    def test_retry_startup_until_the_broker_answers(self):
        answers = [Refused("TLS not ready"), self.cluster.counts]
        with patch.object(self.cluster, "admin", side_effect=answers) as admin, patch("cluster.time.sleep"):
            Queue(self.cluster).install(True)
            self.assertEqual(admin.call_count, 2)

    def test_client_egress_deny_stops_install_before_any_write(self):
        self.cluster.objects[POLICIES, CELLS.payments, "other"] = {
            "spec": {"podSelector": {"matchLabels": m.labels("worker")}, "policyTypes": ["Egress"]},
        }
        with self.assertRaisesRegex(Refused, "egress"):
            Queue(self.cluster).install(True)
        self.assertFalse(self.cluster.writes)

    def test_remove_blocks_pending_unacknowledged_and_exhausted_messages(self):
        Queue(self.cluster).install(True)
        self.cluster.writes.clear()
        for pending, unacked in ((1, 0), (0, 1), (0, 0)):
            self.cluster.counts.update(stored=1, pending=pending, unacked=unacked)
            Queue(self.cluster).remove(False, True)
            for storage in (True, False):
                with self.assertRaisesRegex(Refused, "stored work"):
                    Queue(self.cluster).remove(True, storage)
            with self.assertRaisesRegex(Refused, "empty queue"):
                Queue(self.cluster).prove()
        self.assertFalse(self.cluster.writes)
        self.assertFalse(self.cluster.deliveries)

    def test_drain_after_interruption_and_scoped_rollback(self):
        Queue(self.cluster).install(True)
        Queue(self.cluster).prove()
        self.assertEqual(self.cluster.deliveries, ["publish", "work", "work"])
        self.assertIn("duplicate receipt-", self.output.getvalue())
        self.cluster.writes.clear()
        Queue(self.cluster).remove(False, False)
        self.assertFalse(self.cluster.writes)
        Queue(self.cluster).remove(True, False)
        self.assertEqual(self.cluster.writes[0], ("delete", GRANT))
        result = ("persistentvolumeclaims", CELLS.payments, "receipt-results")
        self.assertEqual(set(self.cluster.objects) - self.original.keys(), {CLAIM, result})
        self.assertIn(BUNDLE, self.cluster.objects[SOURCE]["data"])
        Queue(self.cluster).remove(True, False)
        with self.assertRaisesRegex(Refused, "reinstall"):
            Queue(self.cluster).remove(True, True)
        Queue(self.cluster).install(True)
        Queue(self.cluster).remove(True, True)
        self.assertEqual(self.cluster.objects, self.original)

    def test_fails_closed_if_work_arrives_during_removal(self):
        Queue(self.cluster).install(True)
        self.cluster.writes.clear()
        with patch.object(self.cluster, "admin", side_effect=[self.cluster.counts, dict(self.cluster.counts, stored=1)]):
            with self.assertRaisesRegex(Refused, "during removal"):
                Queue(self.cluster).remove(True, True)
        self.assertEqual(self.cluster.writes, [("delete", GRANT)])
        self.assertIn(CLAIM, self.cluster.objects)

    def test_conflicts_stop_install_and_removal_before_mutation(self):
        Queue(self.cluster).install(True)
        self.cluster.writes.clear()
        for mutation in (
            lambda o: o[GRANT]["spec"]["ingress"][0].pop("from"),
            lambda o: o[CLAIM]["metadata"]["annotations"].pop(MARK),
            lambda o: o[PUBLISHER]["spec"].update(autoDeploy=True),
            lambda o: o[DEPLOYMENT]["spec"]["template"]["spec"].update(hostNetwork=True),
            lambda o: o[DEPLOYMENT]["spec"]["template"]["spec"]["containers"][0]["ports"][0].update(hostPort=4222),
            lambda o: o[DEPLOYMENT]["spec"]["template"]["spec"]["containers"][0]["securityContext"].update(privileged=True),
            lambda o: o.pop(("persistentvolumeclaims", CELLS.payments, "receipt-results")),
            lambda o: o[DEPLOYMENT]["spec"]["template"]["spec"]["containers"].append({"name": "foreign"}),
            lambda o: o["services", CELLS.platform, m.BROKER]["spec"].update(externalIPs=["192.0.2.1"]),
            lambda o: o["secrets", CELLS.payments, "receipt-worker-tls"]["data"].update(extra="foreign"),
            lambda o: o["replicasets.apps", CELLS.platform, "rs"]["metadata"]["ownerReferences"][0].update(uid="other"),
            lambda o: o.update({("pods", CELLS.payments, "foreign"): {"metadata": {"name": "foreign", "labels": m.labels("worker")}}}),
        ):
            other = deepcopy(self.cluster)
            mutation(other.objects)
            with self.assertRaises((Refused, ValueError)):
                Queue(other).remove(True, True)
            with self.assertRaises((Refused, ValueError)):
                Queue(other).install(True)
            self.assertFalse(other.writes)

    def test_finaliser_targets_are_never_swept(self):
        Queue(self.cluster).install(True)
        self.cluster.writes.clear()
        for kind in ("workloads", "releasebindings", "componentreleases", "workflowruns"):
            other = deepcopy(self.cluster)
            other.objects[f"{kind}.openchoreo.dev", PUBLISHER[1], "other"] = {
                "metadata": {"name": "other", "labels": {"openchoreo.dev/component": PUBLISHER[2]}},
                "spec": {"owner": {"componentName": PUBLISHER[2]}},
            }
            with self.assertRaisesRegex(Refused, "unrelated"):
                Queue(other).remove(True, True)
            self.assertFalse(other.writes)

    def test_unexpected_pod_output_is_never_relayed_or_counted_as_success(self):
        Queue(self.cluster).install(True)
        with patch.object(self.cluster, "run", side_effect=Refused("untrusted-body")):
            with self.assertRaisesRegex(Refused, "storage unconfirmed for receipt-0123456789abcdef"):
                Queue(self.cluster).publish("receipt-0123456789abcdef")
        self.cluster.run = lambda _pod: (True, "untrusted-body")
        with self.assertRaisesRegex(Refused, "storage unconfirmed"):
            Queue(self.cluster).publish("receipt-0123456789abcdef")
        with self.assertRaisesRegex(Refused, "unconfirmed"):
            Queue(self.cluster).work()
        self.assertNotIn("untrusted-body", self.output.getvalue())
        self.cluster.run = lambda _pod: (False, "invalid receipt sequence=7 delivery=3")
        with self.assertRaisesRegex(Refused, "^invalid receipt sequence=7 delivery=3$"):
            Queue(self.cluster).work()

    def test_finaliser_refuses_replacement_even_with_the_expected_workload_name(self):
        Queue(self.cluster).install(True)
        queue = Queue(self.cluster)
        with self.assertRaisesRegex(Refused, "unrelated workloads"):
            queue.withdraw(queue.current[PUBLISHER])
        self.assertIn(PUBLISHER, self.cluster.objects)


class Transport(unittest.TestCase):
    def test_timeout_only_cleans_up_the_client_it_created(self):
        live = cluster.Cluster()
        client = m.client(CELLS, "worker")
        live.create = lambda _pod: {"metadata": {"uid": "original"}}
        for uid in ("original", "foreign"):
            live.get = lambda *_args, uid=uid: {"metadata": {"uid": uid}}
            with patch("cluster.wait_for", side_effect=Refused("timeout")), patch.object(live, "delete") as delete:
                with self.assertRaisesRegex(Refused, "timeout"):
                    live.run(client)
                self.assertEqual(delete.call_count, int(uid == "original"))

    def test_cleanup_retries_only_a_new_revision_of_the_same_terminal_pod(self):
        live = cluster.Cluster()
        client = m.client(CELLS, "publisher", "receipt-0123456789abcdef")
        pod = {"metadata": {"uid": "ours", "resourceVersion": "1"}, "status": {"phase": "Succeeded"}}
        for uid, revision, phase, retry, refused in (
            ("ours", "2", "Succeeded", True, False),
            ("replacement", "2", "Succeeded", False, False),
            ("ours", "1", "Succeeded", False, True),
            ("ours", "2", "Running", False, True),
        ):
            new = {"metadata": {"uid": uid, "resourceVersion": revision}, "status": {"phase": phase}}
            with (
                self.subTest(uid=uid, revision=revision, phase=phase),
                patch.object(live, "create", return_value=pod) as create,
                patch.object(live, "get", side_effect=[pod, pod, new]),
                patch.object(live, "delete", side_effect=[Refused("conflict"), None]) as delete,
                patch("cluster.kubectl", return_value="queued"),
            ):
                if refused:
                    with self.assertRaisesRegex(Refused, "conflict"):
                        live.run(client)
                else:
                    self.assertEqual(live.run(client), (True, "queued"))
                create.assert_called_once_with(client)
                self.assertEqual([call.args[0] for call in delete.call_args_list], [pod, new] if retry else [pod])

    def test_conditional_patch_and_delete_use_stdin_only_and_do_not_echo_errors(self):
        source = FakeCluster().objects[SOURCE]
        live = cluster.Cluster()
        with patch("subprocess.run", return_value=subprocess.CompletedProcess([], 1, "", "private")) as run:
            with self.assertRaisesRegex(Refused, "^kubectl patch failed, check access and resource versions$"):
                live.patch(source, {"op": "add", "path": "/data/key", "value": "private"})
            self.assertNotIn("private", str(run.call_args.args))
            check = {"op": "test", "path": "/metadata/resourceVersion", "value": "1"}
            self.assertEqual(json.loads(run.call_args.kwargs["input"])[0], check)
            with self.assertRaisesRegex(Refused, "kubectl delete failed"):
                live.delete(source)
            self.assertEqual(json.loads(run.call_args.kwargs["input"])["preconditions"], {"uid": "source", "resourceVersion": "1"})
