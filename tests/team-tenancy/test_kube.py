"""The Kubernetes adapter (task 4.1) against a standard-library fake server: paths, query
strings, headers, the token re-read per request, paging, and the error mapping."""

import json
import os
import tempfile
import unittest

import fakes
from teams_controller import kube
from teams_controller.kube import Conflict, Kube, KubeError, NotFound


class Paths(unittest.TestCase):
    def test_paths(self):
        self.assertEqual(kube.path("Namespace"), "/api/v1/namespaces")
        self.assertEqual(kube.path("Namespace", name="team-a"), "/api/v1/namespaces/team-a")
        self.assertEqual(kube.path("ResourceQuota", "team-a", "q"), "/api/v1/namespaces/team-a/resourcequotas/q")
        self.assertEqual(kube.path("Project", "team-a"), "/apis/openchoreo.dev/v1alpha1/namespaces/team-a/projects")
        self.assertEqual(
            kube.path("ClusterAuthzRoleBinding", name="team-a"), "/apis/openchoreo.dev/v1alpha1/clusterauthzrolebindings/team-a"
        )


class Client(unittest.TestCase):
    def setUp(self):
        self.server = fakes.FakeKube()
        token = tempfile.NamedTemporaryFile("w", delete=False)
        token.write("first-token\n")
        token.close()
        self.token = token.name
        self.kube = Kube(self.server.url, token_file=self.token, timeout=0.5)

    def tearDown(self):
        self.server.close()
        os.unlink(self.token)

    def test_get_and_token_reread_per_request(self):
        self.server.put({"apiVersion": "v1", "kind": "Namespace", "metadata": {"name": "team-a"}})
        self.assertEqual(self.kube.get("/api/v1/namespaces/team-a")["metadata"]["name"], "team-a")
        with open(self.token, "w") as f:
            f.write("rotated-token")
        self.kube.get("/api/v1/namespaces/team-a")
        auth = [r["headers"]["authorization"] for r in self.server.requests]
        self.assertEqual(auth, ["Bearer first-token", "Bearer rotated-token"])

    def test_list_pages_with_continue_and_selector(self):
        calls = []
        original = self.server.handle

        def paged(req):
            calls.append(req["query"])
            if "continue" not in req["query"]:
                return 200, {"items": [{"metadata": {"name": "a"}}], "metadata": {"continue": "tok"}}, "application/json"
            return 200, {"items": [{"metadata": {"name": "b"}}], "metadata": {}}, "application/json"

        self.server.handle = paged
        try:
            items = self.kube.list("/api/v1/namespaces", label_selector="a=b")
        finally:
            self.server.handle = original
        self.assertEqual([i["metadata"]["name"] for i in items], ["a", "b"])
        self.assertEqual(calls, [{"limit": "500", "labelSelector": "a=b"}, {"limit": "500", "labelSelector": "a=b", "continue": "tok"}])

    def test_server_side_apply(self):
        obj = {"apiVersion": "v1", "kind": "Namespace", "metadata": {"name": "team-a", "labels": {"x": "y"}}}
        self.kube.apply(obj, "oss-platform-teams")
        (req,) = self.server.requests
        self.assertEqual(req["method"], "PATCH")
        self.assertEqual(req["path"], "/api/v1/namespaces/team-a")
        self.assertEqual(req["query"], {"fieldManager": "oss-platform-teams", "force": "true"})
        self.assertEqual(req["headers"]["content-type"], "application/apply-patch+yaml")
        self.assertEqual(json.loads(req["raw"]), obj)

    def test_merge_patch_and_background_delete(self):
        self.server.put({"apiVersion": "v1", "kind": "Namespace", "metadata": {"name": "team-a"}})
        self.kube.merge_patch("/api/v1/namespaces/team-a", {"metadata": {"labels": {"x": None}}}, "oss-platform-teams")
        self.kube.delete("/api/v1/namespaces/team-a")
        patch, delete = self.server.requests
        self.assertEqual(patch["headers"]["content-type"], "application/merge-patch+json")
        self.assertEqual(patch["query"], {"fieldManager": "oss-platform-teams"})
        self.assertEqual(json.loads(delete["raw"])["propagationPolicy"], "Background")

    def test_events_are_created(self):
        self.kube.create("/api/v1/namespaces/ns/events", {"kind": "Event", "metadata": {"generateName": "x-"}})
        self.assertEqual(self.server.requests[0]["method"], "POST")

    def test_error_mapping(self):
        with self.assertRaises(NotFound):
            self.kube.get("/api/v1/namespaces/missing")
        self.server.fail[("GET", "/api/v1/namespaces/conflict")] = (409, "conflict")
        with self.assertRaises(Conflict):
            self.kube.get("/api/v1/namespaces/conflict")
        self.server.fail[("GET", "/api/v1/namespaces/broken")] = (503, "etcd is down")
        with self.assertRaises(KubeError) as caught:
            self.kube.get("/api/v1/namespaces/broken")
        self.assertEqual((caught.exception.status, caught.exception.message), (503, "etcd is down"))

    def test_timeout_is_an_error(self):
        self.server.delay[("GET", "/api/v1/namespaces/slow")] = 1.5
        with self.assertRaises(KubeError) as caught:
            self.kube.get("/api/v1/namespaces/slow")
        self.assertEqual(caught.exception.status, 0)

    def test_refused_connection_is_an_error(self):
        dead = Kube("http://127.0.0.1:9", token_file=None, timeout=0.5)
        with self.assertRaises(KubeError):
            dead.get("/api/v1/namespaces")


if __name__ == "__main__":
    unittest.main()
