"""Offline tests of the team layer's manifests (tasks 5.1-5.6): the controller's exact RBAC, the
admission policies, the agent quota role, the team-project type, the hardened Deployment and the
kustomization's code generator. YAML is read through the pinned yq."""

from __future__ import annotations

import shutil
import subprocess
import unittest

import tthelp

M = tthelp.MANIFESTS
SA = "system:serviceaccount:oss-platform-teams:teams-controller"


def docs(name):
    return tthelp.yaml_docs(M / name)


def by_kind(items, kind, name=None):
    found = [d for d in items if d["kind"] == kind and (name is None or d["metadata"]["name"] == name)]
    assert len(found) == 1, f"{kind} {name}: {len(found)} found"
    return found[0]


@unittest.skipUnless(tthelp.yq(), "needs yq (just install-tools)")
class Rbac(unittest.TestCase):
    def test_exact_verb_table(self):
        role = by_kind(docs("rbac.yaml"), "ClusterRole", "oss-platform-teams-controller")
        table = {(r["apiGroups"][0], res): sorted(r["verbs"]) for r in role["rules"] for res in r["resources"]}
        self.assertEqual(
            table,
            {
                ("", "namespaces"): sorted(["get", "list", "watch", "create", "patch", "delete"]),
                ("", "resourcequotas"): sorted(["get", "list", "create", "patch"]),
                ("openchoreo.dev", "environments"): sorted(["get", "list", "watch", "create", "patch"]),
                ("openchoreo.dev", "deploymentpipelines"): sorted(["get", "list", "watch", "create", "patch"]),
                ("openchoreo.dev", "projects"): sorted(["get", "list", "watch", "create", "patch"]),
                ("openchoreo.dev", "projectreleasebindings"): sorted(["get", "list", "watch", "create", "patch"]),
                ("openchoreo.dev", "components"): ["get", "list"],
                ("openchoreo.dev", "clusterauthzrolebindings"): sorted(["get", "list", "watch", "create", "patch", "delete"]),
            },
        )

    def test_no_secrets_pods_exec_or_workloads(self):
        for doc in docs("rbac.yaml"):
            for rule in doc.get("rules") or []:
                for res in rule["resources"]:
                    self.assertNotIn(
                        res, {"secrets", "pods", "pods/exec", "deployments", "replicasets", "statefulsets", "daemonsets", "jobs", "*"}
                    )
                self.assertNotIn("*", rule["verbs"])

    def test_namespace_role_writes_only_the_status_and_events(self):
        """Events are granted only in the controller's namespace, where it writes them: a cluster-wide
        grant would let its token forge Events in any namespace."""
        role = by_kind(docs("rbac.yaml"), "Role", "teams-controller")
        config_writes = [r for r in role["rules"] if "configmaps" in r["resources"] and {"patch", "update"} & set(r["verbs"])]
        self.assertEqual([r.get("resourceNames") for r in config_writes], [["teams-status"]])
        self.assertEqual({res for r in role["rules"] for res in r["resources"]}, {"configmaps", "events"})
        (events,) = [r for r in role["rules"] if "events" in r["resources"]]
        self.assertEqual((events["resources"], sorted(events["verbs"])), (["events"], ["create", "patch"]))

    def test_portal_role_is_limited_to_the_precreated_group_file(self):
        items = docs("rbac.yaml")
        role = by_kind(items, "Role", "portal-team-groups")
        binding = by_kind(items, "RoleBinding", "portal-team-groups")
        for item in (role, binding):
            self.assertEqual(item["metadata"]["namespace"], "openchoreo-control-plane")
        self.assertEqual(
            role["rules"],
            [{"apiGroups": [""], "resources": ["configmaps"], "resourceNames": ["portal-team-groups"], "verbs": ["get", "patch"]}],
        )
        self.assertEqual(binding["roleRef"], {"apiGroup": "rbac.authorization.k8s.io", "kind": "Role", "name": "portal-team-groups"})
        self.assertEqual(binding["subjects"], [{"kind": "ServiceAccount", "name": "teams-controller", "namespace": "oss-platform-teams"}])


@unittest.skipUnless(tthelp.yq(), "needs yq (just install-tools)")
class MetricsPolicy(unittest.TestCase):
    def test_only_the_platform_prometheus_reaches_the_metrics_port(self):
        """The controller's metrics peer is the canonical scrape policy's Prometheus pods, not every
        pod of the observability namespace."""
        policy = by_kind(docs("network-policy.yaml"), "NetworkPolicy", "teams-controller")["spec"]
        (canonical,) = tthelp.yaml_docs(tthelp.ROOT / "platform" / "observability" / "scrape-access-networkpolicy.yaml")
        (rule,) = policy["ingress"]
        self.assertEqual(rule["from"], canonical["spec"]["ingress"][0]["from"])
        self.assertEqual(rule["ports"], [{"protocol": "TCP", "port": 8080}])


@unittest.skipUnless(tthelp.yq(), "needs yq (just install-tools)")
class Admission(unittest.TestCase):
    def setUp(self):
        self.items = docs("admission.yaml")

    def test_scope_guard_matches_the_d6_table(self):
        policy = by_kind(self.items, "ValidatingAdmissionPolicy", "oss-platform-teams-scope-guard")["spec"]
        self.assertEqual(policy["failurePolicy"], "Fail")
        rules = {
            (r["apiGroups"][0], res): sorted(r["operations"]) for r in policy["matchConstraints"]["resourceRules"] for res in r["resources"]
        }
        self.assertEqual(rules[("", "namespaces")], ["CREATE", "DELETE", "UPDATE"])
        self.assertEqual(rules[("openchoreo.dev", "clusterauthzrolebindings")], ["CREATE", "DELETE", "UPDATE"])
        for res in ("environments", "deploymentpipelines", "projects", "projectreleasebindings"):
            self.assertEqual(rules[("openchoreo.dev", res)], ["CREATE", "UPDATE"])
        self.assertEqual(rules[("", "resourcequotas")], ["CREATE", "UPDATE"])
        (condition,) = policy["matchConditions"]
        self.assertEqual(condition["expression"], f'request.userInfo.username == "{SA}"')
        text = "\n".join(v["expression"] for v in policy["validations"])
        self.assertIn('startsWith("team-")', text)
        self.assertIn("variables.marked", text)
        self.assertIn('m.roleRef.name == "developer"', text)
        self.assertIn('m.roleRef.name == "cluster-reader" && !has(m.scope)', text)
        self.assertIn("object.spec.entitlement.value == object.metadata.name", text)
        for v in policy["validations"]:
            self.assertTrue(v["messageExpression"].strip().startswith('"oss-platform-teams-scope-guard:'))

    def test_project_type_policy(self):
        policy = by_kind(self.items, "ValidatingAdmissionPolicy", "oss-platform-teams-project-type")["spec"]
        (rule,) = policy["matchConstraints"]["resourceRules"]
        self.assertEqual((rule["resources"], rule["operations"]), (["projects"], ["CREATE"]))
        (validation,) = policy["validations"]
        self.assertIn('object.spec.type.name == "team-project"', validation["expression"])
        self.assertIn("team-project", validation["message"])
        self.assertIn("osp or occ", validation["message"])
        binding = by_kind(self.items, "ValidatingAdmissionPolicyBinding", "oss-platform-teams-project-type")["spec"]
        self.assertEqual(
            binding["matchResources"]["namespaceSelector"]["matchLabels"], {"app.kubernetes.io/managed-by": "oss-platform-teams"}
        )

    def test_bindings_deny(self):
        for b in (d for d in self.items if d["kind"] == "ValidatingAdmissionPolicyBinding"):
            self.assertEqual(b["spec"]["validationActions"], ["Deny"])
            self.assertEqual(b["spec"]["policyName"], b["metadata"]["name"])


@unittest.skipUnless(tthelp.yq(), "needs yq (just install-tools)")
class AgentRole(unittest.TestCase):
    def test_rules_and_subject(self):
        items = docs("cluster-agent-rbac.yaml")
        role = by_kind(items, "ClusterRole", "oss-platform:cluster-agent-quotas")
        (rule,) = role["rules"]
        self.assertEqual((rule["apiGroups"], sorted(rule["resources"])), ([""], ["limitranges", "resourcequotas"]))
        self.assertEqual(sorted(rule["verbs"]), sorted(["get", "list", "watch", "create", "update", "patch", "delete"]))
        binding = by_kind(items, "ClusterRoleBinding", "oss-platform:cluster-agent-quotas")
        self.assertEqual(
            binding["subjects"], [{"kind": "ServiceAccount", "name": "cluster-agent-dataplane", "namespace": "openchoreo-data-plane"}]
        )


@unittest.skipUnless(tthelp.yq(), "needs yq (just install-tools)")
class ProjectType(unittest.TestCase):
    def setUp(self):
        (self.cpt,) = docs("cluster-project-type.yaml")
        self.resources = {r["id"]: r["template"] for r in self.cpt["spec"]["resources"]}

    def test_cell_namespace_merges_openchoreo_labels_last(self):
        self.assertEqual(self.cpt["spec"]["resources"][0]["id"], "cell-namespace")
        ns = self.resources["cell-namespace"]
        self.assertEqual(ns["metadata"]["name"], "${metadata.namespace}")
        self.assertEqual(ns["metadata"]["labels"], '${oc_merge({"oss-platform.dev/team": environmentConfigs.team}, metadata.labels)}')

    def test_no_free_form_label_input(self):
        schema = self.cpt["spec"]["environmentConfigs"]["openAPIV3Schema"]
        self.assertIs(schema["additionalProperties"], False)
        self.assertEqual(sorted(schema["properties"]), ["cpu", "memory", "pods", "team"])
        self.assertEqual(schema["required"], ["team"])
        self.assertEqual(schema["properties"]["pods"]["maximum"], 200)

    def test_team_is_pinned_to_the_project_namespace(self):
        rules = [v["rule"] for v in self.cpt["spec"]["validations"]]
        self.assertIn('${metadata.projectNamespace == "team-" + environmentConfigs.team}', rules)

    def test_exactly_the_two_network_policies(self):
        policies = {i: t for i, t in self.resources.items() if t["kind"] == "NetworkPolicy"}
        self.assertEqual(sorted(policies), ["allow-prometheus-scrape", "deny-ingress-by-default"])
        self.assertEqual(policies["deny-ingress-by-default"]["spec"], {"podSelector": {}, "policyTypes": ["Ingress"]})
        (canonical,) = tthelp.yaml_docs(tthelp.ROOT / "platform" / "observability" / "scrape-access-networkpolicy.yaml")
        self.assertEqual(policies["allow-prometheus-scrape"]["spec"], canonical["spec"])
        self.assertEqual(policies["allow-prometheus-scrape"]["metadata"]["name"], canonical["metadata"]["name"])

    def test_quota_and_limits(self):
        quota = self.resources["team-quota"]
        self.assertEqual(quota["kind"], "ResourceQuota")
        self.assertEqual(sorted(quota["spec"]["hard"]), ["limits.cpu", "limits.memory", "pods"])
        limits = self.resources["team-limits"]["spec"]["limits"][0]
        self.assertEqual(limits["default"], {"cpu": "500m", "memory": "512Mi"})
        self.assertEqual(limits["defaultRequest"], {"cpu": "50m", "memory": "128Mi"})


@unittest.skipUnless(tthelp.yq(), "needs yq (just install-tools)")
class Controller(unittest.TestCase):
    def setUp(self):
        items = docs("controller.yaml")
        self.dep = by_kind(items, "Deployment", "teams-controller")
        self.pod = self.dep["spec"]["template"]["spec"]
        (self.c,) = self.pod["containers"]

    def test_single_writer(self):
        self.assertEqual(self.dep["spec"]["replicas"], 1)
        self.assertEqual(self.dep["spec"]["strategy"], {"type": "Recreate"})

    def test_security_context(self):
        self.assertEqual(
            {k: self.pod["securityContext"][k] for k in ("runAsNonRoot", "runAsUser", "runAsGroup", "fsGroup")},
            {"runAsNonRoot": True, "runAsUser": 65534, "runAsGroup": 65534, "fsGroup": 65534},
        )
        sc = self.c["securityContext"]
        self.assertIs(sc["readOnlyRootFilesystem"], True)
        self.assertIs(sc["allowPrivilegeEscalation"], False)
        self.assertEqual(sc["capabilities"], {"drop": ["ALL"]})
        self.assertEqual(sc["seccompProfile"], {"type": "RuntimeDefault"})
        self.assertIs(self.pod["automountServiceAccountToken"], True)

    def test_probes(self):
        for probe in ("livenessProbe", "readinessProbe"):
            p = self.c[probe]
            self.assertEqual((p["httpGet"]["path"], p["periodSeconds"], p["failureThreshold"]), ("/healthz", 10, 3))

    def test_idp_secret_is_a_read_only_volume_not_env(self):
        self.assertFalse(any("valueFrom" in e for e in self.c.get("env") or []))
        mounts = {m["name"]: m for m in self.c["volumeMounts"]}
        self.assertIs(mounts["settings"]["readOnly"], True)
        self.assertEqual(mounts["settings"]["mountPath"], "/etc/teams-controller")
        (volume,) = [v for v in self.pod["volumes"] if v["name"] == "settings"]
        secret = [s["secret"] for s in volume["projected"]["sources"] if "secret" in s]
        self.assertEqual(secret, [{"name": "teams-controller-idp", "items": [{"key": "client-secret", "path": "idp/client-secret"}]}])
        self.assertIs(mounts["code"]["readOnly"], True)

    def test_teams_controller_is_the_only_image_name(self):
        self.assertEqual(self.c["image"], "teams-controller")
        self.assertEqual(self.c["command"], ["python", "-B", "-u", "-m", "teams_controller", "run"])

    def test_config_paths_match_the_defaults(self):
        import json

        from teams_controller.config import DEFAULT_PATH, IdpConfig

        cfg = json.loads((M / "config" / "controller.json").read_text())
        self.assertEqual(str(DEFAULT_PATH), "/etc/teams-controller/controller.json")
        self.assertEqual(cfg["idp"]["clientSecretFile"], IdpConfig().client_secret_file)


@unittest.skipUnless(tthelp.yq(), "needs yq (just install-tools)")
class Kustomization(unittest.TestCase):
    def test_every_module_is_in_the_code_generator(self):
        (k,) = docs("kustomization.yaml")
        (code,) = [g for g in k["configMapGenerator"] if g["name"] == "teams-controller-code"]
        listed = sorted(f.rsplit("/", 1)[1] for f in code["files"])
        modules = sorted(p.name for p in (tthelp.CONTROLLER / "teams_controller").glob("*.py"))
        self.assertEqual(listed, modules)

    @unittest.skipUnless(shutil.which("kustomize"), "needs the pinned kustomize (just install-tools)")
    def test_render_has_hashed_generated_names(self):
        out = subprocess.run(["kustomize", "build", str(M)], capture_output=True, text=True, check=True).stdout
        items = tthelp.yaml_text(out)
        names = [d["metadata"]["name"] for d in items if d["kind"] == "ConfigMap"]
        self.assertTrue(any(n.startswith("teams-controller-code-") for n in names))
        dep = by_kind(items, "Deployment", "teams-controller")
        volume = [v for v in dep["spec"]["template"]["spec"]["volumes"] if v["name"] == "code"][0]
        self.assertTrue(volume["configMap"]["name"].startswith("teams-controller-code-"))
        self.assertTrue(all(d["metadata"].get("labels", {}).get("app.kubernetes.io/part-of") == "oss-platform" for d in items))


if __name__ == "__main__":
    unittest.main()
