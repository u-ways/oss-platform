"""End-to-end passes against fake Kubernetes and ThunderID servers (task 4.5): a team is created
from nothing, the next pass converges with no write to team objects, drift is repaired, and the
team is removed when it leaves the snapshot; the hard stops and the IdP outage are honoured."""

from __future__ import annotations

import io
import json
import os
import tempfile
import unittest

import fakes
import tthelp
from teams_controller import SOURCE_HASH_ANNOTATION, portal
from teams_controller.config import Config, IdpConfig
from teams_controller.idp import Idp
from teams_controller.kube import Kube
from teams_controller.model import Quota, Team, render_snapshot, sha256
from teams_controller.reconcile import Reconciler
from teams_controller.report import Metrics, parse_log_line

E2E = Team("e2e-a", "E2E A", ("u-ways",), "", ("dev@example.org", "ghost@example.org"), Quota(cpu="2"))


class Env:
    def __init__(self) -> None:
        self.kube = fakes.FakeKube()
        self.idp = fakes.FakeIdp(users={"dev@example.org": "u-dev", "lead@example.org": "u-lead"})
        tmp = tempfile.NamedTemporaryFile("w", delete=False)
        tmp.write(self.idp.secret)
        tmp.close()
        self.secret_file = tmp.name
        self.cfg = Config(idp=IdpConfig(base_url=self.idp.url, client_secret_file=tmp.name, timeout_seconds=2))
        for obj in [tthelp.REFERENCE.pipeline, *tthelp.REFERENCE.environments]:
            self.kube.put(obj)
        self.kube.put({"apiVersion": "v1", "kind": "Namespace", "metadata": {"name": "default"}})
        self.kube.put({"apiVersion": "v1", "kind": "Namespace", "metadata": {"name": "oss-platform-teams"}})
        self.kube.put({
            "kind": "ConfigMap",
            "metadata": {"namespace": portal.NAMESPACE, "name": portal.CONFIG_MAP},
            "data": {portal.KEY: portal.render()},
        })
        self.log = io.StringIO()
        self.metrics = Metrics()
        self.rec = Reconciler(Kube(self.kube.url, token_file=None, timeout=2), Idp(self.cfg.idp), self.cfg, _log(self.log), self.metrics)

    def publish(self, teams: list[Team], text: str | None = None, digest: str | None = None, approval: str = "") -> str:
        if text is None:
            text, digest = render_snapshot(teams)
        annotations = {SOURCE_HASH_ANNOTATION: digest if digest is not None else sha256(text)}
        if approval:
            annotations["oss-platform.dev/approve-mass-removal"] = approval
        self.kube.put(
            {
                "apiVersion": "v1",
                "kind": "ConfigMap",
                "metadata": {"name": "teams-source", "namespace": "oss-platform-teams", "annotations": annotations},
                "data": {"teams.json": text},
            }
        )
        return annotations[SOURCE_HASH_ANNOTATION]

    def team_writes(self) -> list[dict]:
        k8s = [r for r in self.kube.writes() if "/configmaps/teams-status" not in r["path"] and "/events" not in r["path"]]
        return k8s + self.idp.writes("/groups")

    def status(self) -> dict:
        return json.loads(self.kube.get("configmaps", "oss-platform-teams", "teams-status")["data"]["status.json"])

    def portal_file(self) -> str:
        return self.kube.get("configmaps", portal.NAMESPACE, portal.CONFIG_MAP)["data"][portal.KEY]

    def close(self) -> None:
        self.kube.close()
        self.idp.close()
        os.unlink(self.secret_file)


def _log(stream):
    from teams_controller.report import ActionLog

    return ActionLog(stream, now=lambda: "2026-12-01T10:00:00Z")


class Lifecycle(unittest.TestCase):
    def setUp(self) -> None:
        self.env = Env()

    def tearDown(self) -> None:
        self.env.close()

    def test_create_converge_drift_and_remove(self) -> None:
        env = self.env
        env.publish([E2E, tthelp.CATALOGUE])
        first = env.rec.run_pass()
        self.assertEqual(first.outcome, "applied")
        ns = env.kube.get("namespaces", "", "team-e2e-a")
        self.assertEqual(ns["metadata"]["labels"]["openchoreo.dev/control-plane"], "true")
        self.assertEqual(ns["metadata"]["annotations"]["oss-platform.dev/team"], "e2e-a")
        project = env.kube.get("projects", "team-e2e-a", "e2e-a")
        self.assertEqual(project["metadata"]["annotations"]["backstage.io/owner"], "group:default/team-e2e-a")
        for envname in ("development", "staging", "production"):
            b = env.kube.get("projectreleasebindings", "team-e2e-a", f"e2e-a-{envname}")
            self.assertEqual(b["spec"]["environmentConfigs"], {"team": "e2e-a", "cpu": "2", "memory": "16Gi", "pods": 60})
        quota = env.kube.get("resourcequotas", "team-e2e-a", "team-objects")
        self.assertEqual(quota["spec"]["hard"], {"count/components.openchoreo.dev": "20", "count/projects.openchoreo.dev": "10"})
        group = env.idp.by_name("team-e2e-a")
        self.assertTrue(group["description"].startswith("managed-by=oss-platform-teams; team=e2e-a"))
        self.assertEqual(env.idp.members[group["id"]], {"u-dev"})
        self.assertEqual(env.status()["teams"]["e2e-a"]["missingMembers"], ["ghost@example.org"])
        self.assertEqual(env.portal_file(), portal.render(["team-catalogue", "team-e2e-a"]))
        lines = [parse_log_line(line) for line in env.log.getvalue().splitlines()]
        self.assertIn({"ts": "2026-12-01T10:00:00Z", "action": "create", "kind": "Namespace", "name": "team-e2e-a", "team": "e2e-a"}, lines)
        self.assertEqual(lines[-1]["action"], "pass")
        self.assertEqual(lines[-1]["outcome"], "applied")
        self.assertIn("TeamCreated", [e["reason"] for e in env.kube.events])
        # every SSA carried our field manager and force
        applies = [
            r for r in env.kube.writes() if r["method"] == "PATCH" and r["headers"]["content-type"] == "application/apply-patch+yaml"
        ]
        self.assertTrue(applies)
        self.assertTrue(all(r["query"] == {"fieldManager": "oss-platform-teams", "force": "true"} for r in applies))

        env.kube.requests.clear()
        env.idp.requests.clear()
        second = env.rec.run_pass()
        self.assertEqual(second.outcome, "converged")
        self.assertEqual(env.team_writes(), [])

        # drift: a stripped label, a deleted group and a tampered binding are repaired in one pass
        ns["metadata"]["labels"].pop("app.kubernetes.io/managed-by")
        binding = env.kube.get("projectreleasebindings", "team-e2e-a", "e2e-a-production")
        binding["spec"]["environmentConfigs"].update({"cpu": "64", "namespaceLabels": {"cost-centre": "x"}})
        del env.idp.groups[group["id"]]
        third = env.rec.run_pass()
        self.assertEqual(third.outcome, "applied")
        ns = env.kube.get("namespaces", "", "team-e2e-a")
        self.assertEqual(ns["metadata"]["labels"]["app.kubernetes.io/managed-by"], "oss-platform-teams")
        binding = env.kube.get("projectreleasebindings", "team-e2e-a", "e2e-a-production")
        self.assertEqual(binding["spec"]["environmentConfigs"], {"team": "e2e-a", "cpu": "2", "memory": "16Gi", "pods": 60})
        merge = [r for r in env.kube.writes() if r["headers"].get("content-type") == "application/merge-patch+json"]
        self.assertEqual(json.loads(merge[0]["raw"]), {"spec": {"environmentConfigs": {"namespaceLabels": None}}})
        self.assertIsNotNone(env.idp.by_name("team-e2e-a"))

        # a hand-deleted namespace comes back with its scaffolding
        env.kube.drop_namespace("team-e2e-a")
        self.assertEqual(env.rec.run_pass().outcome, "applied")
        self.assertIsNotNone(env.kube.get("projects", "team-e2e-a", "e2e-a"))

        # removal: access binding, group, then the namespace, in one pass
        env.kube.requests.clear()
        env.publish([tthelp.CATALOGUE])
        removal = env.rec.run_pass()
        self.assertEqual(removal.plan.removals.removed, ["e2e-a"])
        deletes = [r["path"] for r in env.kube.writes() if r["method"] == "DELETE"]
        self.assertEqual(deletes, ["/apis/openchoreo.dev/v1alpha1/clusterauthzrolebindings/team-e2e-a", "/api/v1/namespaces/team-e2e-a"])
        self.assertIsNone(env.idp.by_name("team-e2e-a"))
        self.assertIsNone(env.kube.get("namespaces", "", "team-e2e-a"))
        self.assertIn("TeamRemovalStarted", [e["reason"] for e in env.kube.events])
        self.assertIsNotNone(env.kube.get("namespaces", "", "team-catalogue"))
        self.assertEqual(env.portal_file(), portal.render(["team-catalogue"]))
        self.assertEqual(env.rec.run_pass().outcome, "converged")


class Guards(unittest.TestCase):
    def setUp(self) -> None:
        self.env = Env()
        self.env.publish([tthelp.CATALOGUE, tthelp.PAYMENTS])
        self.assertEqual(self.env.rec.run_pass().outcome, "applied")

    def tearDown(self) -> None:
        self.env.close()

    def assert_untouched(self, outcome: str) -> None:
        env = self.env
        env.kube.requests.clear()
        env.idp.requests.clear()
        for _ in range(3):
            self.assertEqual(env.rec.run_pass().outcome, outcome)
        self.assertEqual(env.team_writes(), [])
        self.assertIsNotNone(env.kube.get("namespaces", "", "team-payments"))
        self.assertIsNotNone(env.idp.by_name("team-payments"))

    def test_deleted_source_stops_everything(self) -> None:
        del self.env.kube.objects[("configmaps", "oss-platform-teams", "teams-source")]
        self.assert_untouched("stopped: source-unavailable")
        self.assertEqual(self.env.status()["stop"]["reason"], "source-unavailable")
        warnings = [e for e in self.env.kube.events if e["reason"] == "ReconcileStopped"]
        self.assertEqual(len(warnings), 1)  # one Event per stop, not one per pass
        self.assertEqual(warnings[0]["type"], "Warning")

    def test_empty_snapshot_is_refused(self) -> None:
        text = '{"schemaVersion":1,"teams":[]}'
        self.env.publish([], text=text)
        self.assert_untouched("stopped: source-empty")

    def test_wrong_hash_is_refused(self) -> None:
        text, _ = render_snapshot([tthelp.CATALOGUE])
        self.env.publish([], text=text, digest="0" * 64)
        self.assert_untouched("stopped: source-hash-mismatch")

    def test_invalid_team_is_named(self) -> None:
        text = json.dumps({"schemaVersion": 1, "teams": [{"name": "bad_name", "displayName": "x", "codeowners": ["u"]}]})
        self.env.publish([], text=text)
        self.assert_untouched("stopped: source-invalid")
        self.assertIn("bad_name", self.env.status()["stop"]["detail"])

    def test_unreadable_source(self) -> None:
        self.env.publish([], text="{not json")
        self.assert_untouched("stopped: source-unreadable")

    def test_missing_reference_stops(self) -> None:
        del self.env.kube.objects[("deploymentpipelines", "default", "default")]
        self.assert_untouched("stopped: reference-missing")

    def test_idp_outage_isolates(self) -> None:
        env = self.env
        env.idp.down = True
        env.publish([tthelp.CATALOGUE])
        env.kube.drop_namespace("team-catalogue")
        result = env.rec.run_pass()
        self.assertEqual(result.plan.idp, "unavailable")
        self.assertIsNotNone(env.kube.get("namespaces", "", "team-catalogue"))  # recreated
        self.assertIsNotNone(env.kube.get("namespaces", "", "team-payments"))  # not removed
        self.assertEqual(env.status()["teams"]["payments"]["state"], "deferred: idp-unavailable")
        self.assertEqual(env.status()["idp"], "unavailable")
        self.assertEqual(env.portal_file(), portal.render(["team-catalogue", "team-payments"]))
        env.idp.down = False
        env.rec.run_pass()
        self.assertIsNone(env.kube.get("namespaces", "", "team-payments"))

    def test_held_with_components(self) -> None:
        env = self.env
        env.kube.put(
            {"apiVersion": "openchoreo.dev/v1alpha1", "kind": "Component", "metadata": {"name": "api", "namespace": "team-payments"}}
        )
        env.publish([tthelp.CATALOGUE])
        for _ in range(3):
            env.rec.run_pass()
            self.assertEqual(env.status()["teams"]["payments"]["state"], "held: 1 component")
        self.assertIsNotNone(env.kube.get("namespaces", "", "team-payments"))
        self.assertEqual(env.portal_file(), portal.render(["team-catalogue", "team-payments"]))
        del env.kube.objects[("components", "team-payments", "api")]
        env.rec.run_pass()
        self.assertIsNone(env.kube.get("namespaces", "", "team-payments"))

    def test_status_write_failure_does_not_stop_the_loop(self) -> None:
        self.env.kube.fail[("PATCH", "/api/v1/namespaces/oss-platform-teams/configmaps/teams-status")] = (500, "boom")
        self.assertEqual(self.env.rec.run_pass().outcome, "converged")
        self.assertIn("target=kubernetes kind=ConfigMap", self.env.log.getvalue())

    def test_a_failed_write_makes_the_pass_partial(self) -> None:
        env = self.env
        env.kube.fail[("PATCH", "/api/v1/namespaces/team-catalogue")] = (500, "etcd unavailable")
        env.kube.get("namespaces", "", "team-catalogue")["metadata"]["labels"].pop("app.kubernetes.io/managed-by")
        self.assertEqual(env.rec.run_pass().outcome, "partial")
        self.assertIn("etcd unavailable", " ".join(env.status()["teams"]["catalogue"]["errors"]))


if __name__ == "__main__":
    unittest.main()
