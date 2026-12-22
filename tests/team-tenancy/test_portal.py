"""The stock portal organisation file and its reconciliation against managed namespaces."""

import json
import subprocess
import sys
import unittest

import tthelp
from test_reconcile import Env
from teams_controller import portal
from teams_controller.kube import path

TARGET = path("ConfigMap", portal.NAMESPACE, portal.CONFIG_MAP)


class OrganisationFile(unittest.TestCase):
    def test_installer_can_seed_the_default_group_without_importing_the_package(self):
        script = tthelp.CONTROLLER / "teams_controller" / "portal.py"
        output = subprocess.run([sys.executable, "-I", "-B", str(script)], capture_output=True, text=True, check=True)
        self.assertEqual(output.stdout, portal.render())
        default = json.loads(output.stdout)
        self.assertEqual(default["metadata"]["name"], "openchoreo-users")
        self.assertEqual(default["metadata"]["title"], "OpenChoreo Users")
        self.assertEqual(default["spec"], {"type": "team", "children": []})

    @unittest.skipUnless(tthelp.yq(), "needs yq (just install-tools)")
    def test_one_group_per_name_in_order_without_membership_or_contact_data(self):
        rendered = portal.render(["team-payments", "team-catalogue", "team-payments"])
        default, *teams = tthelp.yaml_text(rendered)
        self.assertEqual(default, json.loads(portal.render()))
        self.assertEqual(teams, [
            {
                "apiVersion": "backstage.io/v1alpha1",
                "kind": "Group",
                "metadata": {"name": name, "namespace": "default"},
                "spec": {"type": "team", "children": []},
            }
            for name in ("team-catalogue", "team-payments")
        ])


class PortalReconciliation(unittest.TestCase):
    def setUp(self):
        self.env = Env()
        self.addCleanup(self.env.close)
        self.env.publish([tthelp.PAYMENTS, tthelp.CATALOGUE])
        self.env.rec.run_pass()
        self.expected = portal.render(["team-payments", "team-catalogue"])
        self.assertEqual(self.env.portal_file(), self.expected)
        self.env.kube.requests.clear()
        self.cm = self.env.kube.get("configmaps", portal.NAMESPACE, portal.CONFIG_MAP)

    def test_only_the_group_file_is_repaired_and_unmanaged_namespaces_are_ignored(self):
        env = self.env
        env.kube.put({"kind": "Namespace", "metadata": {"name": "team-unmanaged"}})
        env.kube.put({"kind": "Namespace", "metadata": {"name": "other", "annotations": {"oss-platform.dev/team": "other"}}})
        self.cm["data"] = {"other": "preserve", portal.KEY: "drift"}
        self.assertEqual(env.rec.run_pass().outcome, "applied")
        (patch,) = env.kube.writes(TARGET)
        self.assertEqual(patch["headers"]["content-type"], "application/merge-patch+json")
        self.assertEqual(json.loads(patch["raw"])["metadata"], {"resourceVersion": self.cm["metadata"]["resourceVersion"]})
        self.assertEqual(env.kube.get("configmaps", portal.NAMESPACE, portal.CONFIG_MAP)["data"], {
            portal.KEY: self.expected, "other": "preserve",
        })
        self.assertEqual(env.rec.run_pass().outcome, "converged")
        self.assertEqual(len(env.kube.writes(TARGET)), 1)

    def test_removal_waits_for_namespace_deletion_to_finish(self):
        env = self.env
        env.kube.terminating = True
        env.publish([tthelp.CATALOGUE])
        env.rec.run_pass()
        self.assertEqual(env.portal_file(), self.expected)
        self.assertFalse(env.kube.writes(TARGET))
        env.kube.finish_deletions()
        self.assertEqual(env.rec.run_pass().outcome, "applied")
        self.assertEqual(env.portal_file(), portal.render(["team-catalogue"]))

    def test_stopped_or_incomplete_pass_does_not_publish(self):
        env = self.env
        self.cm["data"][portal.KEY] = "last good file"
        env.publish([], text="invalid")
        self.assertEqual(env.rec.run_pass().outcome, "stopped: source-unreadable")
        env.publish([tthelp.CATALOGUE])
        env.kube.fail["GET", path("Component", "team-payments")] = (500, "list failed")
        self.assertEqual(env.rec.run_pass().outcome, "partial")
        self.assertEqual(env.portal_file(), "last good file")
        self.assertFalse(env.kube.writes(TARGET))

    def test_missing_configmap_is_reported_without_creation(self):
        env = self.env
        del env.kube.objects["configmaps", portal.NAMESPACE, portal.CONFIG_MAP]
        self.assertEqual(env.rec.run_pass().outcome, "partial")
        self.assertFalse(env.kube.writes(path("ConfigMap", portal.NAMESPACE)))
        self.assertIn("kind=ConfigMap name=portal-team-groups", env.log.getvalue())

    def test_patch_failure_is_partial_then_retried(self):
        env = self.env
        self.cm["data"][portal.KEY] = "drift"
        env.kube.fail["PATCH", TARGET] = (409, "version conflict")
        self.assertEqual(env.rec.run_pass().outcome, "partial")
        self.assertIn("version conflict", env.log.getvalue())
        self.assertEqual(env.portal_file(), "drift")
        env.kube.fail.clear()
        self.assertEqual(env.rec.run_pass().outcome, "applied")
        self.assertEqual(env.portal_file(), self.expected)


if __name__ == "__main__":
    unittest.main()
