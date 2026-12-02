"""Static checks of the rollout-service ClusterComponentType (tasks 5.1-5.3, design D1-D5, D10).

OpenChoreo evaluates the ${…} expressions; these tests pin the template's structure and the exact
expressions, and mirror the two that hold logic (commit-sha, the parameter patterns) in Python.
"""

import json
import re
import unittest

from pdtest import PD_DIR, ROOT, yaml_doc, yaml_docs

TYPE = PD_DIR / "component-types" / "rollout-service.yaml"
STEPS = [
    {"setWeight": 25},
    {"pause": {}},
    {"setWeight": 50},
    {"pause": {"duration": "30s"}},
    {"setWeight": 75},
    {"pause": {"duration": "30s"}},
]
COMMIT_SHA = (
    '${parameters.commitSha != "" ? parameters.commitSha : '
    '(workload.container.image.split("@")[0].matches(\':[0-9a-f]{40}$\') ? '
    'workload.container.image.split("@")[0].substring(size(workload.container.image.split("@")[0]) - 40) : '
    "oc_omit())}"
)


def commit_sha(image, parameter=""):
    """Python mirror of COMMIT_SHA: the parameter, else a 40-hex tag (digest ignored), else None."""
    if parameter:
        return parameter
    ref = image.split("@")[0]
    return ref[-40:] if re.search(r":[0-9a-f]{40}$", ref) else None


class ComponentTypeTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.ct = yaml_doc(TYPE)
        cls.spec = cls.ct["spec"]
        cls.resources = {r["id"]: r for r in cls.spec["resources"]}
        cls.deployment = cls.resources["deployment"]
        cls.rollout = cls.resources["rollout"]
        cls.pod = cls.deployment["template"]["spec"]["template"]["spec"]
        cls.container = cls.pod["containers"][0]

    def test_identity(self):
        self.assertEqual(self.ct["kind"], "ClusterComponentType")
        self.assertEqual(self.ct["metadata"]["name"], "rollout-service")
        self.assertEqual(self.spec["workloadType"], "deployment")

    def test_exactly_one_deployment_and_one_rollout(self):
        kinds = [r["template"]["kind"] for r in self.spec["resources"]]
        self.assertEqual(kinds.count("Deployment"), 1)
        self.assertEqual(kinds.count("Rollout"), 1)
        self.assertNotIn("includeWhen", self.deployment, "the Deployment is rendered in every environment")

    def test_production_is_decided_by_the_environment_name(self):
        self.assertEqual(self.rollout["includeWhen"], '${metadata.environmentName == "production"}')
        replicas = self.deployment["template"]["spec"]["replicas"]
        self.assertEqual(replicas, '${metadata.environmentName == "production" ? 0 : environmentConfigs.replicas}')
        for expr in (self.rollout["includeWhen"], replicas):
            self.assertEqual(expr.count('"production"'), 1)

    def test_rollout_steps_are_exact(self):
        steps = self.rollout["template"]["spec"]["strategy"]["canary"]["steps"]
        self.assertEqual(steps, STEPS)

    def test_edited_step_weight_is_caught(self):
        edited = json.loads(json.dumps(STEPS))
        edited[0]["setWeight"] = 20
        self.assertNotEqual(self.rollout["template"]["spec"]["strategy"]["canary"]["steps"], edited)

    def test_rollout_references_the_deployment(self):
        spec = self.rollout["template"]["spec"]
        self.assertEqual(spec["workloadRef"], {
            "apiVersion": "apps/v1", "kind": "Deployment", "name": "${metadata.name}", "scaleDown": "never"})
        self.assertEqual(self.deployment["template"]["metadata"]["name"], "${metadata.name}")
        self.assertEqual(self.rollout["template"]["metadata"]["name"], "${metadata.name}")
        self.assertEqual(spec["replicas"], "${environmentConfigs.replicas}")
        self.assertEqual(spec["selector"], {"matchLabels": "${metadata.podSelectors}"})
        self.assertNotIn("template", spec, "the Rollout takes its pod template from the Deployment")
        self.assertNotIn("paused", spec, "promote owns spec.paused")

    def test_analysis_reference_and_arguments(self):
        analysis = self.rollout["template"]["spec"]["strategy"]["canary"]["analysis"]
        self.assertEqual(analysis["templates"], [{"templateName": "success-rate", "clusterScope": True}])
        self.assertEqual(analysis["startingStep"], 1)
        self.assertEqual(analysis["args"], [
            {"name": "namespace", "value": "${metadata.namespace}"},
            {"name": "canary-hash", "valueFrom": {"podTemplateHashValue": "Latest"}},
            {"name": "requests-metric", "value": "${parameters.analysis.requestsMetric}"},
            {"name": "error-filter", "value": "${parameters.analysis.errorFilter}"},
        ])

    def test_plain_env_is_inline_and_envfrom_holds_only_secrets(self):
        self.assertIn("configurations.configs.envs.map(", self.container["env"])
        self.assertIn("dependencies.toContainerEnvs()", self.container["env"])
        self.assertEqual(self.container["envFrom"],
                         '${configurations.toSecretEnvsByContainer().map(s, {"secretRef": {"name": s.resourceName}})}')
        self.assertNotIn("toContainerEnvFrom", json.dumps(self.spec))
        self.assertNotIn("env-config", self.resources)
        self.assertNotIn("toConfigEnvsByContainer", json.dumps(self.spec))

    def test_container_port_comes_from_the_http_endpoint(self):
        self.assertEqual(self.container["ports"], [{
            "name": "http",
            "containerPort": '${workload.endpoints.transformList(name, ep, ep.type == "HTTP", ep.port)[0]}',
            "protocol": "TCP"}])
        params = self.spec["parameters"]["openAPIV3Schema"]["properties"]
        self.assertNotIn("port", params, "a port parameter could disagree with the endpoint")

    def test_validations(self):
        rules = {v["message"]: v["rule"] for v in self.spec["preRenderValidations"]}
        self.assertEqual(
            rules["a rollout-service needs exactly one HTTP endpoint; it serves traffic, probes and metrics"],
            '${size(workload.endpoints.transformList(name, ep, ep.type == "HTTP", name)) == 1}')
        port_rule = [m for m in rules if m.startswith("the HTTP endpoint's port and targetPort must be equal")]
        self.assertEqual(len(port_rule), 1)
        self.assertEqual(rules[port_rule[0]], '${workload.endpoints.all(name, ep, ep.type != "HTTP" || ep.port == ep.targetPort)}')
        self.assertEqual(
            rules["production canaries need at least 4 replicas so each 25% step moves a whole pod"],
            '${metadata.environmentName != "production" || environmentConfigs.replicas >= 4}')
        self.assertIn("${size(workload.endpoints) > 0}", rules.values())
        self.assertNotIn("validations", self.spec, "validations is deprecated; use preRenderValidations")

    def test_security_defaults(self):
        self.assertIs(self.pod["automountServiceAccountToken"], False)
        self.assertEqual(self.pod["securityContext"], {
            "runAsNonRoot": True,
            "runAsUser": "${parameters.runAsUser}",
            "runAsGroup": "${parameters.runAsUser}",
            "fsGroup": "${parameters.runAsUser}",
            "seccompProfile": {"type": "RuntimeDefault"}})
        self.assertEqual(self.container["securityContext"], {
            "allowPrivilegeEscalation": False, "readOnlyRootFilesystem": True, "capabilities": {"drop": ["ALL"]}})
        params = self.spec["parameters"]["openAPIV3Schema"]["properties"]
        self.assertEqual(params["runAsUser"]["default"], 65534)
        self.assertIn('{"name": "tmp", "mountPath": "/tmp"}', self.container["volumeMounts"])
        self.assertIn('{"name": "tmp", "emptyDir": {}}', self.pod["volumes"])
        for side in ("requests", "limits"):
            self.assertEqual(set(self.container["resources"][side]), {"cpu", "memory"})

    def test_probes(self):
        readiness, liveness = self.container["readinessProbe"], self.container["livenessProbe"]
        self.assertEqual(readiness, {"httpGet": {"path": "${parameters.readinessPath}", "port": "http"}, "timeoutSeconds": 3})
        self.assertEqual(liveness, {"httpGet": {"path": "${parameters.livenessPath}", "port": "http"}},
                         "liveness keeps Kubernetes' defaults")

    def test_scrape_label_on_pods(self):
        labels = self.deployment["template"]["spec"]["template"]["metadata"]["labels"]
        self.assertEqual(labels, '${oc_merge(metadata.podSelectors, {"oss-platform.dev/scrape": "true"})}')

    def test_commit_sha_expression_on_deployment_and_rollout(self):
        for resource in (self.deployment, self.rollout):
            expr = resource["template"]["metadata"]["annotations"]["commit-sha"]
            self.assertEqual(" ".join(expr.split()).replace("( ", "("), COMMIT_SHA)

    def test_commit_sha_cases(self):
        sha = "3f9c2a1b7d4e5f60718293a4b5c6d7e8f9012345"
        self.assertEqual(commit_sha(f"ghcr.io/example/app:{sha}"), sha)
        self.assertEqual(commit_sha(f"ghcr.io/example/app:{sha}@sha256:{'a' * 64}"), sha)
        self.assertIsNone(commit_sha("ghcr.io/example/app:3f9c2a1"))
        self.assertIsNone(commit_sha("ghcr.io/example/app:latest"))
        self.assertIsNone(commit_sha("registry.test:5000/app"), "a registry port is not a tag")
        self.assertIsNone(commit_sha(f"ghcr.io/example/app:{sha.upper()}"))
        self.assertEqual(commit_sha("ghcr.io/example/app:latest", "a" * 40), "a" * 40)

    def test_parameter_patterns(self):
        params = self.spec["parameters"]["openAPIV3Schema"]["properties"]
        analysis = params["analysis"]["properties"]
        metric, error = analysis["requestsMetric"], analysis["errorFilter"]
        self.assertEqual(params["analysis"]["default"], {})
        self.assertEqual(metric["default"], "http_requests_total")
        self.assertEqual(error["default"], 'status=~"5.."')
        for value in ("http_requests_total", "http_server_requests_total", "ns:requests_total"):
            self.assertRegex(value, metric["pattern"])
        for value in ("http_requests_total{", 'a{b="c"}', "1abc", "a b", ""):
            self.assertNotRegex(value, metric["pattern"])
        for value in ('status=~"5.."', 'code="500"', 'status_class="5xx"'):
            self.assertRegex(value, error["pattern"])
        for value in ('status="500"} or vector(1) or {a="b"', 'status!="200"', 'status="5", a="b"',
                      'status="a\\"b"', "status=500", 'status="5{0}"'):
            self.assertNotRegex(value, error["pattern"])
        self.assertRegex(error["default"], error["pattern"])
        self.assertEqual(params["commitSha"]["default"], "")
        self.assertRegex("", params["commitSha"]["pattern"])
        self.assertRegex("a" * 40, params["commitSha"]["pattern"])
        for value in ("a" * 39, "A" * 40, "a" * 41):
            self.assertNotRegex(value, params["commitSha"]["pattern"])

    def test_no_traits_and_no_workflows(self):
        self.assertEqual(self.spec["allowedTraits"], [])
        self.assertEqual(self.spec["allowedWorkflows"], [])

    def test_prometheus_scrape_policy_matches_the_observability_contract(self):
        policy = self.resources["prometheus-scrape"]
        self.assertNotIn("includeWhen", policy, "rendered in every environment")
        self.assertNotIn("forEach", policy)
        spec = policy["template"]["spec"]
        canonical = yaml_doc(ROOT / "platform" / "observability" / "scrape-access-networkpolicy.yaml")["spec"]
        self.assertEqual(spec["podSelector"], {"matchLabels": "${metadata.podSelectors}"})
        self.assertEqual(spec["policyTypes"], ["Ingress"])
        self.assertEqual(len(spec["ingress"]), 1)
        self.assertEqual(spec["ingress"][0]["from"], canonical["ingress"][0]["from"])
        self.assertEqual(spec["ingress"][0]["ports"], [{"protocol": "TCP", "port": "http"}])

    def test_external_route_never_forwards_metrics(self):
        rules = self.resources["httproute-external"]["template"]["spec"]["rules"]
        first, last = rules[0], rules[-1]
        self.assertEqual(first, {"matches": [{"path": {
            "type": "PathPrefix", "value": "/${metadata.componentName}-${endpoint.key}/metrics"}}]})
        self.assertNotIn("backendRefs", first)
        self.assertNotIn("filters", first)
        self.assertEqual(last["matches"], [{"path": {"type": "PathPrefix", "value": "/${metadata.componentName}-${endpoint.key}"}}])
        self.assertEqual(last["filters"][0]["type"], "URLRewrite")
        self.assertEqual(last["backendRefs"], [{"name": "${metadata.componentName}", "port": "${endpoint.value.port}"}])

    def test_cors_only_outside_production(self):
        filters = self.resources["httproute-external"]["template"]["spec"]["rules"][-1]["filters"]
        self.assertEqual(len(filters), 2)
        cors = filters[1]
        self.assertIsInstance(cors, str, "the CORS filter is one expression, so production can omit it")
        self.assertTrue(cors.startswith('${metadata.environmentName == "production" ? oc_omit() : {"type": "CORS", '), cors)
        self.assertIn('"allowOrigins": ["*"]', cors)
        self.assertIn('"allowCredentials": false', cors)
        internal = self.resources["httproute-internal"]["template"]["spec"]["rules"]
        self.assertNotIn("CORS", json.dumps(internal))

    def test_upstream_resources_kept(self):
        for rid in ("service", "httproute-external", "httproute-internal", "file-config",
                    "secret-env-external", "secret-file-external"):
            self.assertIn(rid, self.resources)


class NoticeTest(unittest.TestCase):
    """The type is derived from OpenChoreo's sample service type (Apache-2.0): NOTICE says so."""

    def test_notice_names_the_type_and_its_upstream(self):
        notice = (ROOT / "NOTICE").read_text()
        rel = "platform/progressive-delivery/component-types/rollout-service.yaml"
        self.assertIn(rel, notice)
        self.assertIn("Modified from samples/getting-started/component-types/service.yaml at tag v1.3.3", notice)
        self.assertTrue((ROOT / rel).is_file())
        self.assertIn("Modified from samples/getting-started/component-types/service.yaml of OpenChoreo v1.3.3",
                      " ".join(TYPE.read_text().split()))
        self.assertTrue((ROOT / "LICENSES" / "Apache-2.0.txt").is_file())


class OwnershipTest(unittest.TestCase):
    """No second Argo Rollouts monitor or Grafana dashboard (add-observability owns both)."""

    def test_no_service_monitor_or_dashboard(self):
        found = []
        for path in sorted(PD_DIR.rglob("*")):
            if path.suffix in (".yaml", ".yml"):
                for doc in yaml_docs(path):
                    if isinstance(doc, dict) and doc.get("kind") in ("ServiceMonitor", "GrafanaDashboard"):
                        found.append(f"{path}: {doc['kind']}")
                    if isinstance(doc, dict) and doc.get("kind") == "ConfigMap" and \
                            "grafana_dashboard" in (doc.get("metadata", {}).get("labels") or {}):
                        found.append(f"{path}: dashboard ConfigMap")
            elif path.suffix == ".json":
                text = path.read_text()
                if '"panels"' in text or "9zNpieqik" in text:
                    found.append(f"{path}: Grafana dashboard")
        self.assertEqual(found, [])

    def test_the_only_pod_monitor_is_rollout_service(self):
        monitors = [d for d in yaml_docs(PD_DIR / "monitoring" / "podmonitor.yaml")]
        self.assertEqual(len(monitors), 1)
        spec = monitors[0]["spec"]
        self.assertEqual(monitors[0]["metadata"]["namespace"], "argo-rollouts")
        self.assertEqual(spec["namespaceSelector"], {"any": True})
        self.assertEqual(spec["selector"], {"matchLabels": {"oss-platform.dev/scrape": "true"}})
        self.assertEqual(spec["podTargetLabels"], ["rollouts-pod-template-hash"])
        self.assertEqual(spec["podMetricsEndpoints"], [{"port": "http", "path": "/metrics", "interval": "15s"}])


class AgentRbacTest(unittest.TestCase):
    def test_rollouts_only(self):
        role, binding = yaml_docs(PD_DIR / "openchoreo" / "cluster-agent-rbac.yaml")
        self.assertEqual(role["rules"], [{"apiGroups": ["argoproj.io"], "resources": ["rollouts"],
                                          "verbs": ["get", "list", "watch", "create", "update", "patch", "delete"]}])
        self.assertEqual(binding["subjects"], [{"kind": "ServiceAccount", "name": "cluster-agent-dataplane",
                                                "namespace": "openchoreo-data-plane"}])
        self.assertEqual(binding["roleRef"]["name"], role["metadata"]["name"])


if __name__ == "__main__":
    unittest.main()
