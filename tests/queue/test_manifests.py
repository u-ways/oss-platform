"""Exercise the same development boundaries as the operator, with no cluster."""

import base64
import copy
import json
import os
from pathlib import Path
import subprocess
import sys
import tarfile
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "scripts/queue"))
import manifests as m  # noqa: E402

PLATFORM, PAYMENTS = "dp-platform-development-abc01234", "dp-payments-development-ef567890"
CELLS = m.Cells(PLATFORM, PAYMENTS, (f"ns-{PLATFORM}", "p-platform", "e-platform", f"ns-{PAYMENTS}", "p-payments", "e-payments"))
POLICIES = "networkpolicies.networking.k8s.io"


def yaml(raw):
    return json.loads(subprocess.run(["yq", "-o=json", "."], input=raw, capture_output=True, check=True).stdout)


class Inventory:
    """A snapshot with two active cells, independent CP identities and existing policies."""

    def __init__(self):
        self.objects = {}
        scrape = yaml((ROOT / "platform/observability/scrape-access-networkpolicy.yaml").read_bytes())
        for team, target in (("platform", CELLS.platform), ("payments", CELLS.payments)):
            cp = f"team-{team}"
            managed = {m.MANAGED: "oss-platform-teams", m.TEAM: team}
            control = {**managed, "openchoreo.dev/control-plane": "true"}
            cell = {
                m.TEAM: team, "openchoreo.dev/namespace": cp, "openchoreo.dev/project": team, "openchoreo.dev/environment": "development",
                "openchoreo.dev/project-uid": f"p-{team}", "openchoreo.dev/environment-uid": f"e-{team}",
            }
            for name, labels in ((cp, control), (target, cell)):
                self.objects["namespaces", "", name] = {
                    "metadata": {"name": name, "uid": f"ns-{name}", "labels": {**labels, m.NS_NAME: name}},
                    "status": {"phase": "Active"},
                }
            self.objects["projects.openchoreo.dev", cp, team] = {
                "metadata": {"name": team, "namespace": cp, "uid": f"p-{team}", "labels": managed,
                             "annotations": {"backstage.io/owner": f"group:default/{cp}"}},
                "spec": {"type": {"kind": "ClusterProjectType", "name": "team-project"}},
            }
            self.objects["environments.openchoreo.dev", cp, "development"] = {
                "metadata": {"name": "development", "namespace": cp, "uid": f"e-{team}", "labels": managed},
                "spec": {"dataPlaneRef": {"kind": "ClusterDataPlane", "name": "default"}},
            }
            self.objects["projectreleasebindings.openchoreo.dev", cp, "dev"] = {
                "metadata": {"name": "dev", "namespace": cp, "generation": 3},
                "spec": {"environment": "development", "owner": {"projectName": team}},
                "status": {"namespace": target, "conditions": [
                    {"type": k, "observedGeneration": 3, "status": "True"} for k in ("Ready", "ResourcesReady")
                ]},
            }
            for name, spec in (("deny-ingress-by-default", {"policyTypes": ["Ingress"], "podSelector": {}}),
                               ("allow-prometheus-scrape", scrape["spec"])):
                self.objects[POLICIES, target, name] = {"metadata": {"name": name, "namespace": target}, "spec": copy.deepcopy(spec)}

    def get(self, resource, namespace, name):
        return self.objects.get((resource, namespace, name))

    def listing(self, resource, namespace):
        return [obj for (kind, ns, _), obj in self.objects.items() if (kind, ns) == (resource, namespace)]


class Discovery(unittest.TestCase):
    def test_match_all_owners_and_ready_bindings(self):
        inventory = Inventory()
        inventory.objects["namespaces", "", "unrelated"] = {"metadata": {"name": "unrelated"}}
        self.assertEqual(m.discover(inventory.get, inventory.listing), CELLS)
        self.assertEqual(CELLS.host, f"receipt-queue.{CELLS.platform}.svc.cluster.local")

    def test_one_cell_per_project_and_environment_uid_pair(self):
        for team in ("platform", "payments"):
            inventory = Inventory()
            other = copy.deepcopy(inventory.get("namespaces", "", getattr(CELLS, team)))
            other["metadata"]["name"] = "other"
            marks = other["metadata"]["labels"]
            marks.update({m.NS_NAME: "other", "openchoreo.dev/environment": "staging", "openchoreo.dev/environment-uid": "staging"})
            inventory.objects["namespaces", "", "other"] = other
            self.assertEqual(m.discover(inventory.get, inventory.listing), CELLS)
            marks["openchoreo.dev/environment-uid"] = f"e-{team}"
            with self.subTest(team=team), self.assertRaises(ValueError):
                m.discover(inventory.get, inventory.listing)
        inventory = Inventory()
        inventory.get("projects.openchoreo.dev", "team-payments", "payments")["metadata"]["uid"] = "p-platform"
        inventory.get("namespaces", "", CELLS.payments)["metadata"]["labels"]["openchoreo.dev/project-uid"] = "p-platform"
        with self.assertRaises(ValueError):
            m.discover(inventory.get, inventory.listing)

    def test_refuse_missing_ambiguous_stale_or_foreign_targets(self):
        inventory = Inventory()
        target = ("namespaces", "", CELLS.payments)
        project = ("projects.openchoreo.dev", "team-platform", "platform")
        env = ("environments.openchoreo.dev", "team-payments", "development")
        binding = ("projectreleasebindings.openchoreo.dev", "team-payments", "dev")
        for mutate in (
            lambda o: o.pop(target),
            lambda o: o.pop(env),
            lambda o: o.update({("namespaces", "", "another"): o[target]}),
            lambda o: o.update({(*binding[:2], "duplicate"): o[binding]}),
            lambda o: o[binding]["status"].update(namespace=CELLS.platform),
            lambda o: o[binding]["metadata"].update(generation=4),
            lambda o: o[binding]["status"]["conditions"][1].update(status="False"),
            lambda o: o[project]["metadata"]["annotations"].update({"backstage.io/owner": "group:default/team-catalogue"}),
            lambda o: o[project]["metadata"].update(uid="recreated"),
            lambda o: o[env]["metadata"].update(uid="recreated"),
            lambda o: o[env]["spec"].update(isProduction=True),
            lambda o: o[target]["metadata"].update(deletionTimestamp="today"),
            lambda o: o[target]["metadata"]["labels"].update({m.TEAM: "catalogue"}),
            lambda o: o[target]["metadata"]["labels"].update({"openchoreo.dev/environment": "staging"}),
        ):
            wrong = copy.deepcopy(inventory)
            mutate(wrong.objects)
            with self.subTest(line=mutate.__code__.co_firstlineno), self.assertRaises(ValueError):
                m.discover(wrong.get, wrong.listing)

    def test_additive_policy_conflicts(self):
        existing = Inventory().listing(POLICIES, CELLS.platform)
        m.check_policies(CELLS, existing)
        m.check_policies(CELLS, [*existing, m.grant(CELLS)])
        with self.assertRaisesRegex(ValueError, "deny-ingress"):
            m.check_policies(CELLS, existing[1:])
        for selector in ({}, {"matchLabels": m.labels("broker")}, {"matchLabels": {"pod-template-hash": "unknown"}}):
            other = m.grant(CELLS)
            other["metadata"]["name"] = "openchoreo-unrelated"
            other["spec"]["podSelector"] = selector
            with self.assertRaisesRegex(ValueError, "additional ingress"):
                m.check_policies(CELLS, [*existing, other])


class Render(unittest.TestCase):
    def setUp(self):
        self.files = {role: {k: "ZGF0YQ==" for k in ("ca.crt", f"{role}.crt", f"{role}.key")} for role in m.ROLES}
        self.items = m.render(CELLS, self.files)
        self.by_name = {(o["kind"], o["metadata"]["name"]): o for o in self.items}

    def test_unchanged_private_broker_and_one_narrow_peer(self):
        self.assertEqual(self.items, m.render(CELLS, self.files))
        self.assertEqual(len(self.by_name), len(self.items))
        for obj in self.items:
            self.assertEqual(obj["metadata"]["labels"][m.MANAGED], m.MANAGER)
            self.assertIn(obj["metadata"]["namespace"], {CELLS.platform, CELLS.payments, "team-platform", "team-payments"})
        self.assertEqual([o["kind"] for o in self.items if o["kind"] in {"Service", "Deployment", "Pod"}], ["Service", "Deployment"])
        service = self.by_name["Service", m.BROKER]["spec"]
        self.assertEqual(service["type"], "ClusterIP")
        self.assertEqual(service["ports"], [{"name": "nats", "port": 4222, "targetPort": 4222, "protocol": "TCP"}])
        deployment = self.by_name["Deployment", m.BROKER]["spec"]
        self.assertEqual((deployment["replicas"], deployment["strategy"]["type"]), (1, "Recreate"))
        self.assertEqual(deployment["template"]["metadata"]["labels"], service["selector"])
        self.assertNotIn("openchoreo.dev/component", service["selector"])
        policy = self.by_name["NetworkPolicy", m.BROKER]["spec"]
        self.assertEqual(policy["podSelector"]["matchLabels"], service["selector"])
        rule, = policy["ingress"]
        self.assertEqual(rule["ports"], [{"protocol": "TCP", "port": 4222}])
        peer, = rule["from"]
        self.assertEqual(peer["namespaceSelector"]["matchLabels"], {
            "kubernetes.io/metadata.name": CELLS.payments, "oss-platform.dev/team": "payments",
            "openchoreo.dev/namespace": "team-payments", "openchoreo.dev/project": "payments", "openchoreo.dev/environment": "development",
        })
        self.assertEqual(peer["podSelector"], {
            "matchLabels": {m.MANAGED: m.MANAGER},
            "matchExpressions": [{"key": m.ROLE, "operator": "In", "values": ["publisher", "worker"]}],
        })

    def test_one_credential_per_runtime_and_separate_volumes(self):
        for role in m.ROLES:
            broker = role == "broker"
            target = self.by_name["Deployment", m.BROKER]["spec"]["template"] if broker else m.client(CELLS, role)
            spec = target["spec"]
            if not broker:
                self.assertEqual((spec["restartPolicy"], target["metadata"]["namespace"]), ("Never", CELLS.payments))
            self.assertFalse(spec["automountServiceAccountToken"])
            self.assertTrue(spec["securityContext"]["runAsNonRoot"])
            self.assertEqual(spec["securityContext"]["fsGroup"], spec["securityContext"]["runAsGroup"])
            container, = spec["containers"]
            self.assertTrue(container["securityContext"]["readOnlyRootFilesystem"])
            self.assertRegex(container["image"], r"@sha256:[a-f0-9]{64}$")
            tls, = [v["secret"] for v in spec["volumes"] if "secret" in v]
            self.assertEqual(tls["defaultMode"], 0o440)
            self.assertEqual(self.by_name["Secret", tls["secretName"]]["data"], self.files[role])
            claims = [v["persistentVolumeClaim"]["claimName"] for v in spec["volumes"] if "persistentVolumeClaim" in v]
            self.assertEqual(claims, {"broker": ["receipt-queue-data"], "publisher": [], "worker": ["receipt-results"]}[role])
            for claim in claims:
                self.assertEqual(self.by_name["PersistentVolumeClaim", claim]["spec"]["storageClassName"], "local-path")
        self.files["worker"]["operator.key"] = "ZGF0YQ=="
        with self.assertRaises(ValueError):
            m.render(CELLS, self.files)

    def test_only_payments_client_components_declare_the_shared_source(self):
        source = {
            "github.com/project-slug": "u-ways/oss-platform",
            "backstage.io/source-location": "url:https://github.com/u-ways/oss-platform/blob/main/examples/payments-receipts/receipt.py",
        }
        for item in m.registrations(CELLS):
            meta = item["metadata"]
            client = item["kind"] == "Component" and meta["name"] in ("receipt-publisher", "receipt-worker")
            self.assertEqual({k: v for k, v in meta.get("annotations", {}).items() if k in source}, source if client else {})

    def test_app_and_workload_descriptions(self):
        code = self.by_name["ConfigMap", "receipt-clients"]
        self.assertEqual(base64.b64decode(code["binaryData"]["nats.whl"]), (ROOT / ".tools/queue/nats.whl").read_bytes())
        self.assertEqual(set(code["data"]), {"receipt.py", "contract.py", "asyncapi.yaml"})
        for name, text in code["data"].items():
            self.assertEqual(text, (ROOT / "examples/payments-receipts" / name).read_text())
        for name in ("receipt-queue", "receipt-publisher", "receipt-worker"):
            component = self.by_name["Component", name]
            project = "platform" if name == m.BROKER else "payments"
            self.assertFalse(component["spec"]["autoDeploy"])
            self.assertEqual(component["metadata"]["annotations"]["backstage.io/owner"], f"group:default/team-{project}")
            self.assertEqual(component["metadata"]["annotations"]["oss-platform.dev/contract"], "payment-receipts")
            workload = self.by_name["Workload", name + "-workload"]["spec"]
            self.assertEqual(workload["owner"], {"componentName": name, "projectName": project})
            if name == m.BROKER:
                self.assertEqual(component["spec"]["componentType"]["name"], "deployment/service")
                self.assertEqual(workload["endpoints"], {"nats": {"type": "TCP", "port": 4222}})
            else:
                self.assertEqual(component["spec"]["componentType"]["name"], "deployment/worker")
                self.assertNotIn("endpoints", workload)
                self.assertIn(CELLS.host, workload["container"]["args"])
        self.assertIn("--interrupt", m.client(CELLS, "worker", interrupt=True)["spec"]["containers"][0]["args"])
        with self.assertRaises(ValueError):
            m.client(CELLS, "operator")
        with self.assertRaises(ValueError):
            m.client(CELLS, "publisher", interrupt=True)

    def test_registrations_match_the_installed_chart_crds(self):
        with tarfile.open(os.environ["QUEUE_CP_CHART"]) as chart, tempfile.TemporaryDirectory() as tmp:
            for kind in ("Component", "Workload"):
                raw = chart.extractfile(f"openchoreo-control-plane/crds/openchoreo.dev_{kind.lower()}s.yaml").read()
                version, = [v for v in yaml(raw)["spec"]["versions"] if v["name"] == "v1alpha1" and v["served"]]
                schema = Path(tmp) / "schema.json"
                schema.write_text(json.dumps(version["schema"]["openAPIV3Schema"]))
                files = []
                for obj in self.items:
                    if obj["kind"] == kind:
                        path = Path(tmp) / (obj["metadata"]["name"] + ".json")
                        path.write_text(json.dumps(obj))
                        files.append(path)
                self.assertEqual(len(files), 3)
                subprocess.run([ROOT / "tools/.venv/bin/check-jsonschema", "--schemafile", schema, *files], check=True)
