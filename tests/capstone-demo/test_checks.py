"""The capstone, golden-path and evidence layers (tasks 3.1 to 3.5) against recorded kubectl, HTTP
and gh answers."""

from __future__ import annotations

import datetime
import io
import json
import tempfile
import unittest
from typing import Any
from unittest import mock

import caphelp
import caplib
import checks
import cluster

SETTINGS = caplib.load_settings()
APP = SETTINGS.app
NS = "dp-team-payments-payments-production-307c1492"
PROM = cluster.PROMETHEUS_URL


def template(address: str = PROM) -> dict[str, Any]:
    return {
        "spec": {
            "args": [{"name": "namespace"}, {"name": "canary-hash"}, {"name": "requests-metric", "value": "http_requests_total"}],
            "metrics": [
                {"name": "canary-scraped", "provider": {"prometheus": {"address": address, "query": "up"}}},
                {
                    "name": "success-rate",
                    "provider": {
                        "prometheus": {"address": address, "query": 'rate({{args.requests-metric}}{namespace="{{args.namespace}}"}[1m])'}
                    },
                },
            ],
        }
    }


def rollout(phase: str = "Healthy", step: int | None = None) -> dict[str, Any]:
    return {
        "metadata": {"name": f"{APP}-production-954f6636", "namespace": NS},
        "spec": {
            "replicas": 4,
            "workloadRef": {"kind": "Deployment", "name": f"{APP}-production-954f6636"},
            "strategy": {"canary": {"steps": [{"setWeight": 25}, {"pause": {}}, {"setWeight": 50}]}},
        },
        "status": {"phase": phase, "currentStepIndex": step, "stableRS": "5769b688c5", "currentPodHash": "5769b688c5", "readyReplicas": 4},
    }


def cluster_objects(**changes: Any) -> dict[str, Any]:
    objects = {
        f"get components.openchoreo.dev -n team-payments {APP}": {"metadata": {"name": APP}},
        f"get rollouts.argoproj.io -A -l openchoreo.dev/component={APP},openchoreo.dev/environment=production": {"items": [rollout()]},
        "get clusteranalysistemplates.argoproj.io success-rate": template(),
        f"get deployments -n {NS} {APP}-production-954f6636": {
            "spec": {"replicas": 0, "template": {"metadata": {"annotations": {"commit-sha": "2f87a29430dc769fa4a0e2ecc3e072cbe3536dcd"}}}}
        },
        f"get replicasets -n {NS}": {
            "items": [
                {
                    "metadata": {
                        "creationTimestamp": "2026-12-02T12:00:00Z",
                        "ownerReferences": [{"kind": "Rollout", "name": f"{APP}-production-954f6636"}],
                    }
                }
            ]
        },
        f"get events -n {NS}": {"items": []},
    }
    objects.update(changes)
    return objects


class FakeGrafana:
    def __init__(self, answers: dict[str, list[dict[str, Any]]]) -> None:
        self.answers = answers
        self.queries: list[str] = []

    def query(self, expr: str) -> list[dict[str, Any]]:
        self.queries.append(expr)
        for key, value in self.answers.items():
            if key in expr:
                return value
        return []


def capstone(objects: dict[str, Any] | None = None, grafana: FakeGrafana | None = None) -> checks.CapstoneChecks:
    check = checks.CapstoneChecks(SETTINGS, caphelp.FakeKube(objects if objects is not None else cluster_objects()), sleep=lambda s: None)
    check._grafana = grafana or FakeGrafana({"1 - ": [{"value": [0, "1"]}], "rate(": [{"value": [0, "1"]}]})  # type: ignore[assignment]
    return check


class CapstonePlatformRowsTest(unittest.TestCase):
    def test_wrong_provider_address_names_both(self) -> None:
        check = capstone(cluster_objects(**{"get clusteranalysistemplates.argoproj.io success-rate": template("http://prometheus:9090")}))
        status, detail = caphelp.call(check.analysis_wiring)
        self.assertEqual(status, "fail")
        self.assertIn(PROM, detail)
        self.assertIn("http://prometheus:9090", detail)

    def test_analysis_runs_with_real_arguments(self) -> None:
        grafana = FakeGrafana({"rate(": [{"value": [0, "1"]}]})
        status, detail = caphelp.call(capstone(grafana=grafana).analysis_wiring)
        self.assertEqual(status, "pass", detail)
        self.assertIn(f'namespace="{NS}"', grafana.queries[0])
        self.assertIn("http_requests_total", grafana.queries[0])

    def test_platform_pods(self) -> None:
        ready = {"metadata": {"name": "ok"}, "status": {"phase": "Running", "conditions": [{"type": "Ready", "status": "True"}]}}
        crash = {
            "metadata": {"name": "bad"},
            "status": {"phase": "Running", "containerStatuses": [{"state": {"waiting": {"reason": "CrashLoopBackOff"}}}]},
        }
        objects = {f"get pods -n {ns}": {"items": [ready]} for ns in SETTINGS.platform_namespaces}
        self.assertEqual(caphelp.call(capstone(objects).platform_pods_ready)[0], "pass")
        objects["get pods -n thunder"] = {"items": [ready, crash]}
        status, detail = caphelp.call(capstone(objects).platform_pods_ready)
        self.assertEqual(status, "fail")
        self.assertIn("thunder/bad (CrashLoopBackOff)", detail)


ROLLOUTS_KEY = f"get rollouts.argoproj.io -A -l openchoreo.dev/component={APP},openchoreo.dev/environment=production"


class CapstoneAppRowsTest(unittest.TestCase):
    def test_app_rows_skip_before_the_golden_path(self) -> None:
        check = capstone({})
        for fn in (check.production_rollout, check.production_endpoint, check.image_tags):
            status, detail = caphelp.call(fn)
            self.assertEqual(status, "skip")
            self.assertIn("run just run-golden-path", detail)

    def test_a_registered_app_without_a_production_rollout_fails(self) -> None:
        check = capstone(cluster_objects(**{ROLLOUTS_KEY: {"items": []}}))
        for fn in (check.production_rollout, check.dashboard_lists_rollout, check.grafana_shows_rollout):
            status, detail = caphelp.call(fn)
            self.assertEqual(status, "fail", fn.__name__)
            self.assertIn("registered but has no production Rollout", detail)

    def test_a_registered_app_without_a_route_fails(self) -> None:
        check = capstone()
        with mock.patch("cluster.route", side_effect=caplib.CheckFailed(f"no HTTPRoute for {APP} in production")):
            for fn in (check.production_endpoint, check.rejects_anonymous, check.accepts_platform_token):
                status, detail = caphelp.call(fn)
                self.assertEqual(status, "fail", fn.__name__)
                self.assertIn("no HTTPRoute", detail)

    def test_production_rollout_passes(self) -> None:
        status, detail = caphelp.call(capstone().production_rollout)
        self.assertEqual(status, "pass", detail)

    def test_an_old_denial_is_ignored_and_a_new_one_fails(self) -> None:
        old = {
            "reason": "FailedAdmission",
            "message": "admission webhook denied",
            "lastTimestamp": "2026-12-02T11:00:00Z",
            "source": {"component": "gatekeeper-webhook"},
        }
        new = dict(old, lastTimestamp="2026-12-02T12:30:00Z")
        self.assertEqual(caphelp.call(capstone(cluster_objects(**{f"get events -n {NS}": {"items": [old]}})).production_rollout)[0], "pass")
        status, detail = caphelp.call(capstone(cluster_objects(**{f"get events -n {NS}": {"items": [new]}})).production_rollout)
        self.assertEqual(status, "fail")
        self.assertIn("Gatekeeper denied", detail)

    def test_wrong_steps_and_scaled_deployment_fail(self) -> None:
        bad = rollout()
        bad["spec"]["strategy"]["canary"]["steps"] = [{"setWeight": 50}]
        objects = cluster_objects(
            **{
                f"get rollouts.argoproj.io -A -l openchoreo.dev/component={APP},openchoreo.dev/environment=production": {"items": [bad]},
                f"get deployments -n {NS} {APP}-production-954f6636": {"spec": {"replicas": 2}},
            }
        )
        status, detail = caphelp.call(capstone(objects).production_rollout)
        self.assertEqual(status, "fail")
        self.assertIn("canary steps", detail)
        self.assertIn("replicas 2", detail)

    def test_secured_routes_from_openapi(self) -> None:
        doc = {
            "paths": {
                "/health": {"get": {}},
                "/greetings/{name}": {"get": {"security": [{"HTTPBearer": []}]}},
                "/items": {"get": {"security": []}, "post": {"security": [{"x": []}]}},
            }
        }
        self.assertEqual(checks.secured_routes(doc), ["/greetings/capstone"])
        self.assertEqual(checks.secured_routes({"security": [{"x": []}], "paths": {"/a/{id}": {"get": {}}}}), ["/a/capstone"])
        self.assertEqual(checks.secured_routes({"paths": {"/health": {"get": {}}}}), [])

    def test_no_secured_route_fails(self) -> None:
        check = capstone()
        check._route = (NS, "production-team-payments.openchoreoapis.localhost", f"/{APP}-http")
        with mock.patch("cluster.app_get", lambda *a, **k: cluster.Response(200, json.dumps({"paths": {"/health": {"get": {}}}}), {})):
            status, detail = caphelp.call(check.rejects_anonymous)
        self.assertEqual(status, "fail")
        self.assertIn("no route", detail)

    def test_image_tags_manual_when_private(self) -> None:
        with mock.patch("cluster.ghcr_tags", lambda repository: None):
            self.assertEqual(caphelp.call(capstone().image_tags)[0], "manual")
        with mock.patch("cluster.ghcr_tags", lambda repository: ["a" * 40, "b" * 40, "0.1.0"]):
            self.assertEqual(caphelp.call(capstone().image_tags)[0], "pass")
        with mock.patch("cluster.ghcr_tags", lambda repository: ["a" * 40]):
            self.assertEqual(caphelp.call(capstone().image_tags)[0], "fail")

    def test_serving_prefix_skips_the_metrics_rule(self) -> None:
        rules = [
            {"matches": [{"path": {"value": "/x-http/metrics"}}]},
            {"matches": [{"path": {"value": "/x-http"}}], "backendRefs": [{"name": "x"}]},
        ]
        self.assertEqual(cluster.serving_prefix(rules), "/x-http")


class FakeGitHub(checks.GitHub):
    def __init__(self, catalog_owner: str = "group:default/payments") -> None:
        self.catalog_owner = catalog_owner

    def api(self, path: str, *, allow_404: bool = False) -> Any:
        if path == f"repos/{SETTINGS.repository}":
            return {
                "default_branch": "main",
                "topics": ["oss-platform-app", "team-payments"],
                "template_repository": {"full_name": "u-ways/fastapi-app-template"},
            }
        raise caplib.CheckFailed(path)

    def file(self, repo: str, path: str) -> str | None:
        if path == "catalog-info.yaml":
            return f"spec:\n  owner: {self.catalog_owner}\n"
        return "# owners\n* @u-ways\n"


def golden(
    gh: FakeGitHub, teams: list[str], namespaces: list[str], owner_annotation: str = "group:default/team-payments"
) -> checks.GoldenPathChecks:
    kinds = "components.openchoreo.dev,workloads.openchoreo.dev,releasebindings.openchoreo.dev,componentreleases.openchoreo.dev"
    kube = caphelp.FakeKube(
        {
            f"get {kinds} -n team-payments": {
                "items": [{"kind": "Component", "metadata": {"name": APP, "annotations": {"backstage.io/owner": owner_annotation}}}]
            },
            "get namespaces -l openchoreo.dev/control-plane=true": {"items": [{"metadata": {"name": n}} for n in namespaces]},
        }
    )
    runner = caphelp.FakeRunner(
        [
            ("osp app list", 0, json.dumps([{"app": APP, "team": "payments"}])),
            ("osp team list", 0, json.dumps([{"team": t} for t in teams])),
        ]
    )
    return checks.GoldenPathChecks(SETTINGS, gh, kube, runner)  # type: ignore[arg-type]


class GoldenPathLayerTest(unittest.TestCase):
    def test_owner_mismatch_names_both_values_and_where(self) -> None:
        status, detail = caphelp.call(golden(FakeGitHub("group:default/catalogue"), [], []).owner_consistent)
        self.assertEqual(status, "fail")
        self.assertIn("repository catalog-info.yaml: catalogue", detail)
        self.assertIn("OpenChoreo Component annotation: payments", detail)

    def test_owners_agree(self) -> None:
        self.assertEqual(caphelp.call(golden(FakeGitHub(), [], []).owner_consistent)[0], "pass")

    def test_team_missing_in_openchoreo(self) -> None:
        check = golden(FakeGitHub(), ["platform", "payments", "catalogue"], ["team-platform", "team-payments", "default"])
        status, detail = caphelp.call(check.teams_consistent)
        self.assertEqual(status, "fail")
        self.assertIn("team-catalogue", detail)

    def test_repo_owned(self) -> None:
        self.assertEqual(caphelp.call(golden(FakeGitHub(), [], []).repo_owned)[0], "pass")
        status, detail = caphelp.call(golden(FakeGitHub("group:default/platform"), [], []).repo_owned)
        self.assertEqual(status, "fail")
        self.assertIn("group:default/platform", detail)

    def test_portal_is_manual(self) -> None:
        self.assertEqual(caphelp.call(golden(FakeGitHub(), [], []).portal_shows_app)[0], "manual")


def proof(started: datetime.datetime, result: str = "PASS", failed: str = "") -> dict[str, Any]:
    rows = [
        {"check": "drill.split-measured", "status": "fail" if failed == "drill.split-measured" else "pass", "seconds": 3, "detail": "24%"},
        {"check": "golden-path-run.create", "status": "pass", "seconds": 90, "detail": "ok"},
        {"check": "platform-core.api", "status": "pass", "seconds": 1, "detail": ""},
    ]
    return {"kind": "prove", "started": caplib.iso(started), "commit": "1a2b3c4", "result": result, "rows": rows, "_path": "x"}


class EvidenceTest(unittest.TestCase):
    def run_layer(self, reports: list[dict[str, Any]]) -> list[dict[str, Any]]:
        with tempfile.NamedTemporaryFile("r", suffix=".jsonl") as rows:
            writer = caplib.RowWriter(path=rows.name, out=io.StringIO())
            checks.evidence_rows(writer, 14, reports, now=datetime.datetime(2026, 12, 7, tzinfo=datetime.UTC))
            return caphelp.rows_of(open(rows.name, encoding="utf-8").read())

    def test_recent_pass(self) -> None:
        rows = self.run_layer([proof(datetime.datetime(2026, 12, 5, tzinfo=datetime.UTC))])
        self.assertEqual(
            [(r["check"], r["status"]) for r in rows],
            [("latest-proof", "pass"), ("drill.split-measured", "pass"), ("golden-path-run.create", "pass")],
        )
        self.assertTrue(rows[1]["detail"].startswith("proof 2026-12-05 1a2b3c4"))

    def test_stale_proof_skips(self) -> None:
        rows = self.run_layer([proof(datetime.datetime(2026, 11, 1, tzinfo=datetime.UTC))])
        self.assertEqual({r["status"] for r in rows}, {"skip"})

    def test_no_proof_skips(self) -> None:
        rows = self.run_layer([])
        self.assertEqual((rows[0]["status"], rows[0]["detail"]), ("skip", "no proof yet; run just prove-capstone"))

    def test_failed_proof_names_the_check(self) -> None:
        rows = self.run_layer([proof(datetime.datetime(2026, 12, 6, tzinfo=datetime.UTC), "FAIL", "drill.split-measured")])
        self.assertEqual(rows[0]["status"], "fail")
        self.assertIn("drill.split-measured", rows[0]["detail"])

    def test_newest_of_local_and_committed_wins(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            base = caphelp.pathlib.Path(tmp)
            (base / "20261201T000000Z-prove").mkdir()
            (base / "20261201T000000Z-prove" / "report.json").write_text(
                json.dumps(proof(datetime.datetime(2026, 12, 1, tzinfo=datetime.UTC)))
            )
            committed = base / "capstone-proof.json"
            committed.write_text(json.dumps(proof(datetime.datetime(2026, 12, 6, tzinfo=datetime.UTC))))
            reports = checks.proof_reports(base, committed)
        self.assertEqual(len(reports), 2)
        rows = self.run_layer(reports)
        self.assertIn("2026-12-06", rows[0]["detail"])


class RecordedReleaseTest(unittest.TestCase):
    def test_reads_the_record_and_its_snapshot(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = caphelp.pathlib.Path(tmp)
            folder = root / "releases" / "team-payments" / APP
            folder.mkdir(parents=True)
            (folder / "production.yaml").write_text("spec:\n  releaseName: osp-smoke-api-abc\n", encoding="utf-8")
            (folder / "osp-smoke-api-abc.yaml").write_text(
                "spec:\n  template: |\n    image: ${workload.container.image}\n  workload:\n    container:\n"
                "      image: ghcr.io/u-ways/osp-smoke-api:" + "a" * 40 + "\n", encoding="utf-8"
            )
            self.assertEqual(checks.recorded_release(SETTINGS, root), ("osp-smoke-api-abc", "ghcr.io/u-ways/osp-smoke-api:" + "a" * 40))
        self.assertEqual(checks.image_tag("ghcr.io/u-ways/x:" + "a" * 40 + "@sha256:" + "b" * 64), "a" * 40)


if __name__ == "__main__":
    unittest.main()
