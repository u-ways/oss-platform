"""The guarded lab path against the controller's converged and deliberately broken observations."""

from __future__ import annotations

import contextlib
import copy
import io
import json
import shutil
import tempfile
import time
import unittest
from pathlib import Path
from unittest import mock

import tthelp
import publish_team_lab as lab
import team_state as state
import ttlib
from teams_controller import APPROVAL_ANNOTATION, SOURCE_HASH_ANNOTATION, source
from teams_controller.idp import IdpUnavailable
from teams_controller.model import Team, render_snapshot
from teams_controller.report import status_document

DEMO = Team("demo-orbit", "Demo Orbit", ("u-ways",))
NS = "team-demo-orbit"
BASE = [tthelp.CATALOGUE, tthelp.PAYMENTS, tthelp.PLATFORM]
SESSION = "1" * 64


def inventory(teams):
    snapshot, digest = render_snapshot(teams)
    cm = {
        "apiVersion": "v1",
        "kind": "ConfigMap",
        "metadata": {
            "name": "teams-source", "namespace": "oss-platform-teams",
            "uid": "source", "resourceVersion": "10", "annotations": {SOURCE_HASH_ANNOTATION: digest},
        },
        "data": {"teams.json": snapshot},
    }
    if DEMO in teams:
        cm["metadata"]["annotations"][state.SESSION] = SESSION
    cluster = tthelp.converged_cluster(teams)
    namespaces = {"kube-system": {"kind": "Namespace", "metadata": {"uid": "lab", "name": "kube-system"}}, **cluster.namespaces}
    for ns, contents in cluster.contents.items():
        for obj in [cluster.namespaces[ns], cluster.access_bindings[ns]]:
            obj["metadata"]["uid"] = f"{obj['kind']}-{ns}"
        for kind, objects in contents.objects.items():
            for name, obj in objects.items():
                obj["metadata"]["uid"] = f"{ns}-{kind}-{name}"
        for binding in contents.of("ProjectReleaseBinding").values():
            cell = binding["status"]["namespace"]
            labels = {
                "openchoreo.dev/namespace": ns,
                "openchoreo.dev/project": ns[5:],
                "openchoreo.dev/environment": binding["spec"]["environment"],
                "oss-platform.dev/team": ns[5:],
            }
            namespaces[cell] = {"kind": "Namespace", "metadata": {"uid": cell, "name": cell, "labels": labels}}
    result = state.Inventory(cm, source.read(cm, state.CFG), {}, namespaces, cluster, tthelp.converged_idp(teams),
                             tthelp.REFERENCE, set(cluster.namespaces), 103)
    doc = status_document(result.plan(result.snapshot), "converged", "1970-01-01T00:01:40Z", 10, {})
    result.controller = state._controller(doc)
    return result


def capture(fn, *args):
    output = io.StringIO()
    with contextlib.redirect_stdout(output):
        status = fn(*args)
    return status, json.loads(output.getvalue())


class Inspection(unittest.TestCase):
    def setUp(self):
        self.live = inventory([*BASE, DEMO])

    def row(self):
        return self.live.report()["teams"][DEMO.name]

    def test_three_ready_cells_and_only_redacted_fields(self):
        view = self.live.report()
        row = self.row()
        self.assertEqual((view["target"], view["sourceUid"], view["version"]), ("lab", "source", "10"))
        self.assertEqual((row["phase"], row["coreReady"], row["deletable"]), ("Ready", True, True))
        self.assertEqual(set(row["cells"]), state.ENVIRONMENTS)
        self.assertTrue(set(row["cells"].values()) <= set(view["namespaces"]))
        self.assertTrue(all(not view["teams"][name]["deletable"] for name in state.SEEDED))
        self.assertNotIn("payments-dev@", json.dumps(view))
        self.assertNotIn("u-payments-dev", json.dumps(view))
        self.assertNotIn("teams.json", json.dumps(view))

    def test_hash_and_pass_age_gate_readiness(self):
        self.live.controller["hash"] = "0" * 64
        self.assertEqual(self.row()["phase"], "Reconciling")
        self.live.observed_at += 31
        self.assertEqual(self.row()["phase"], "Failed")
        self.assertFalse(self.row()["deletable"])

    def test_missing_cell_and_unready_binding_do_not_pass(self):
        cell = self.row()["cells"]["development"]
        ns = self.live.namespaces.pop(cell)
        self.assertEqual(self.row()["phase"], "Reconciling")
        self.live.namespaces[cell] = ns
        binding = self.live.cluster.contents[NS].of("ProjectReleaseBinding")["demo-orbit-development"]
        binding["status"]["conditions"] = [{"type": "Ready", "status": "True"}]
        self.assertEqual(self.row()["phase"], "Reconciling")
        self.assertTrue(self.row()["coreReady"])

    def test_ready_conditions_must_cover_the_live_generation(self):
        binding = self.live.cluster.contents[NS].of("ProjectReleaseBinding")["demo-orbit-development"]
        binding["metadata"]["generation"] = 2
        for condition in binding["status"]["conditions"]:
            condition["observedGeneration"] = 1
        self.assertEqual(self.row()["phase"], "Reconciling")
        for condition in binding["status"]["conditions"]:
            condition["observedGeneration"] = 2
        self.assertEqual(self.row()["phase"], "Ready")

    def test_readiness_is_independently_bound_to_the_live_bindings(self):
        plan = self.live.plan(self.live.snapshot)
        binding = self.live.cluster.contents[NS].of("ProjectReleaseBinding")["demo-orbit-development"]
        binding["status"]["conditions"] = [{"type": "Ready", "status": "True"}]
        with mock.patch.object(self.live, "plan", return_value=plan):
            self.assertEqual(self.row()["phase"], "Reconciling")

    def test_terminating_and_held_removals_are_visible(self):
        previous = self.row()["cells"]
        self.live.snapshot = inventory(BASE).snapshot
        self.live.controller["hash"] = self.live.snapshot.hash
        self.live.cluster.contents[NS].components = 2
        self.assertEqual(self.row()["phase"], "Held")
        self.live.cluster.contents[NS].components = 0
        self.live.namespaces[NS]["metadata"]["deletionTimestamp"] = "now"
        self.assertEqual(self.row()["phase"], "Deleting")
        self.assertTrue(self.row()["terminating"])
        # The control namespace can disappear before a recorded cell.
        self.live = inventory(BASE)
        self.live.namespaces[previous["production"]] = {"metadata": {"labels": {"openchoreo.dev/namespace": NS}}}
        self.assertEqual(self.row()["phase"], "Deleting")

    def test_unavailable_source_or_identity_inventory_cannot_be_an_empty_team_list(self):
        with mock.patch.object(ttlib, "published", return_value=None):
            code, doc = capture(state.main)
        self.assertEqual(code, 1)
        self.assertIn("source-unavailable", doc["error"])
        self.live.idp.available = False
        with self.assertRaises(state.Refused):
            self.live.report()
        with mock.patch.object(state, "observe", side_effect=IdpUnavailable("sensitive provider body")):
            code, doc = capture(state.main)
        self.assertEqual(code, 1)
        self.assertNotIn("sensitive", doc["error"])

    def test_incomplete_kubernetes_pages_and_unavailable_controller(self):
        with mock.patch.object(ttlib, "kubectl", return_value=mock.Mock(stdout='{"metadata": {}}')):
            with self.assertRaises(state.Refused):
                state._Reads().list("/api/v1/namespaces")
        with mock.patch.object(ttlib, "published", return_value=self.live.cm), mock.patch.object(ttlib, "kget", return_value=None):
            with self.assertRaisesRegex(state.Refused, "controller"):
                state.observe()

    def test_batched_inventory_matches_controller_observation_and_rejects_a_source_race(self):
        live = self.live
        items = [
            tthelp.REFERENCE.pipeline, *tthelp.REFERENCE.environments, *live.namespaces.values(), *live.cluster.access_bindings.values(),
        ]
        for contents in live.cluster.contents.values():
            for objects in contents.objects.values():
                items.extend(objects.values())
        doc = status_document(live.plan(live.snapshot), "converged", "1970-01-01T00:01:40Z", 10, {})
        idp = mock.Mock()
        idp.list_groups.return_value = list(live.idp.groups.values())
        idp.group_members.side_effect = {
            group.id: [{"id": user, "type": "user"} for user in group.members] for group in live.idp.groups.values()
        }.__getitem__
        idp.find_user.side_effect = live.idp.users.__getitem__
        listing = {"items": [{"metadata": {"name": n}} for n in live.openchoreo]}
        with (
            mock.patch.object(ttlib, "published", return_value=live.cm) as published,
            mock.patch.object(ttlib, "status", return_value=doc),
            mock.patch.object(ttlib, "kget", return_value={"status": {"availableReplicas": 1}}),
            mock.patch.object(ttlib, "kjson", return_value={"items": items}) as batch,
            mock.patch.object(state, "_resources", return_value={"pods"}),
            mock.patch.object(state, "_scaffold", return_value="scaffold") as scaffold,
            mock.patch.object(ttlib, "idp_client", return_value=idp),
            mock.patch.object(ttlib, "automation_token", return_value="auth"),
            mock.patch.object(ttlib, "api_get", return_value=listing),
            mock.patch.object(state.time, "time", return_value=103),
        ):
            live.scaffold[NS] = "scaffold"
            self.assertEqual(state.observe().report(), live.report())
            self.assertIn("components.openchoreo.dev", batch.call_args.args[1])
            self.assertEqual(batch.call_count, 1)
            scaffold.assert_called_once_with({"pods"}, DEMO.name, live.cluster.contents[NS], self.row()["cells"])
            scaffold.return_value = ""
            blocked = state.observe().report()["teams"][DEMO.name]
            self.assertFalse(blocked["deletable"])
            self.assertIn("ownership", blocked["deleteReason"])
            live.cluster.contents[NS].components = 1
            items.append({"kind": "Component", "metadata": {"namespace": NS, "name": "app"}})
            scaffold.reset_mock()
            self.assertFalse(state.observe().report()["teams"][DEMO.name]["deletable"])
            scaffold.assert_not_called()
            published.side_effect = [live.cm, {"metadata": {"resourceVersion": "11"}}]
            with self.assertRaisesRegex(state.Refused, "source changed"):
                state.observe()

    def test_openchoreo_checks_every_page(self):
        pages = [{"items": [], "pagination": {"nextCursor": "part 2"}}, {"items": [{"metadata": {"name": NS}}]}]
        with (
            mock.patch.object(ttlib, "automation_token", return_value="auth"),
            mock.patch.object(ttlib, "api_get", side_effect=pages) as api,
        ):
            self.assertEqual(state._openchoreo(), {NS})
        self.assertEqual(api.call_args.args, ("/api/v1/namespaces?cursor=part+2", "auth"))


class EmptyTeam(unittest.TestCase):
    def setUp(self):
        live = inventory([*BASE, DEMO])
        self.contents = live.cluster.contents[NS]
        self.cells = live.report()["teams"][DEMO.name]["cells"]
        self.kinds = state.CONTROL | state.GUARDS | state.RELEASES | {
            "events", "events.events.k8s.io", "serviceaccounts", "configmaps", "secrets", "pods", "components.openchoreo.dev",
            "resources.openchoreo.dev", "rolebindings.rbac.authorization.k8s.io", "widgets.example.org",
        }
        self.tables = {ns: "configmap/kube-root-ca.crt   1   10s\nserviceaccount/default   0   10s\n" for ns in [NS, *self.cells.values()]}
        self.objects = {NS: {"items": [{
            "kind": "ProjectRelease", "metadata": {"name": "rel-1", "namespace": NS, "uid": "project-release"},
            "spec": {"owner": {"projectName": DEMO.name}},
        }]}}
        for b in self.contents.of("ProjectReleaseBinding").values():
            env = b["spec"]["environment"]
            cell = self.cells[env]
            self.objects[NS]["items"].append({
                "kind": "RenderedRelease", "spec": {"owner": {"projectName": DEMO.name}, "environmentName": env},
                "metadata": {"namespace": NS, "name": env, "uid": f"rendered-{env}", "ownerReferences": [
                    {"controller": True, "kind": "ProjectReleaseBinding", "uid": b["metadata"]["uid"]},
                ]},
            })
            labels = live.namespaces[cell]["metadata"]["labels"].copy()
            labels["openchoreo.dev/project-uid"] = self.contents.of("Project")[DEMO.name]["metadata"]["uid"]
            labels["openchoreo.dev/environment-uid"] = self.contents.of("Environment")[env]["metadata"]["uid"]
            self.objects[cell] = {"items": [
                {"kind": kind, "metadata": {"namespace": cell, "name": name, "uid": f"{cell}-{name}", "labels": labels.copy()}}
                for kind, name in [("ResourceQuota", "team-quota"), ("LimitRange", "team-limits"),
                                   ("NetworkPolicy", "deny-ingress-by-default"), ("NetworkPolicy", "allow-prometheus-scrape")]
            ]}
        self.calls = self.enterContext(mock.patch.object(ttlib, "kubectl", side_effect=self.kubectl))

    def kubectl(self, command, *args):
        if command == "api-resources":
            self.assertIn("--verbs=list,delete", args)
            self.assertIn("--namespaced", args)
            return mock.Mock(stdout="\n".join(sorted(self.kinds)))
        self.assertEqual(command, "get")
        self.assertNotIn("-A", args)
        ns = args[args.index("-n") + 1]
        kinds = set(args[0].split(","))
        if "--server-print" in args:
            self.assertIn("--show-kind", args)
            self.assertNotIn("-o", args)
            self.assertTrue({"secrets", "widgets.example.org", "resources.openchoreo.dev"} <= kinds)
            self.assertFalse({"events", "events.events.k8s.io"} & kinds)
            return mock.Mock(stdout=self.tables[ns])
        self.assertEqual(kinds, state.RELEASES if ns == NS else state.GUARDS)
        return mock.Mock(stdout=json.dumps(self.objects[ns]))

    def digest(self):
        return state._scaffold(state._resources(), DEMO.name, self.contents, self.cells)

    def test_only_expected_project_releases_and_cell_guards(self):
        original = self.digest()
        self.assertTrue(original)
        self.assertEqual(self.calls.call_count, 9)  # discovery, then two bounded lists per namespace
        quota = self.objects[self.cells["production"]]["items"][0]
        quota["spec"] = {"hard": {"pods": "111"}}
        self.assertNotEqual(original, self.digest())
        del quota["spec"]
        release = self.objects[NS]["items"][1]["metadata"]
        release["uid"] = "replacement"
        self.assertNotEqual(original, self.digest())
        release["ownerReferences"][0]["uid"] = "different-binding"
        self.assertFalse(self.digest())

    def test_foreign_objects_in_control_namespace_or_cells_block_deletion(self):
        for ns, extra in [(NS, "configmap/mine"), (NS, "secret/my-secret"), (self.cells["production"], "widget.example.org/extra"),
                          (self.cells["staging"], "rolebinding.rbac.authorization.k8s.io/foreign")]:
            with self.subTest(ns=ns, extra=extra), mock.patch.dict(self.tables, {ns: self.tables[ns] + extra}):
                self.assertFalse(self.digest())
        self.objects[self.cells["development"]]["items"][0]["metadata"]["labels"]["openchoreo.dev/project"] = "other"
        self.assertFalse(self.digest())

    def test_reject_partial_or_unavailable_lists(self):
        self.objects[NS]["metadata"] = {"continue": "incomplete"}
        with self.assertRaises(state.Refused):
            self.digest()
        self.kinds.remove("secrets")
        with self.assertRaises(state.Refused):
            self.digest()
        self.calls.side_effect = ttlib.Fail("unavailable")
        with self.assertRaises(ttlib.Fail):
            self.digest()


@unittest.skipUnless(tthelp.yq(), "needs yq (just install-tools)")
class Publication(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.folder = Path(temp.name)
        self.enterContext(mock.patch.object(lab, "TEAMS", self.folder))
        self.enterContext(mock.patch.object(lab, "_server_lock", return_value=True))
        self.accepted = self.enterContext(mock.patch.object(lab, "lab_accepted", return_value=True))
        self.write = self.enterContext(mock.patch.object(ttlib, "kubectl", side_effect=self.replace))
        self.observer = self.enterContext(mock.patch.object(lab, "observe"))
        # JSON is valid YAML. Use the real renderer on a dedicated candidate directory.
        for team in BASE:
            (self.folder / f"{team.name}.yaml").write_text(json.dumps(team.to_dict()))
        self.file = self.folder / state.DECLARATION.name
        shutil.copyfile(state.DECLARATION, self.file)
        self.live = self.observer.return_value = inventory(BASE)
        self.args = ["create", "lab", "source", "10", self.live.snapshot.hash,
                     render_snapshot([*BASE, DEMO])[1], "-", SESSION, str(int(time.time()) + 60)]

    def replace(self, *args, stdin):
        self.assertEqual(args[0], "replace")
        self.assertNotIn("--force", args)
        self.written = cm = json.loads(stdin)
        self.assertEqual(cm["metadata"]["resourceVersion"], "10")
        cm["metadata"]["resourceVersion"] = "11"
        return mock.Mock(stdout=json.dumps(cm))

    def prepare_delete(self):
        self.live = self.observer.return_value = inventory([*BASE, DEMO])
        self.file.unlink()
        fingerprint = self.live.report()["teams"][DEMO.name]["fingerprint"]
        self.args = ["delete", "lab", "source", "10", self.live.snapshot.hash,
                     render_snapshot(BASE)[1], fingerprint, SESSION, str(int(time.time()) + 60)]

    def refused(self):
        code, doc = capture(lab.main, self.args)
        self.assertEqual(code, 1, doc)
        self.assertTrue(doc["unpublished"])
        self.write.assert_not_called()

    def test_adr_status_checks_only_the_header(self):
        adr = self.folder / "adr.md"
        with mock.patch.object(state, "ADR", adr):
            self.assertFalse(state.lab_accepted())
            adr.write_text("| Status | Date |\n| --- | --- |\n| Proposed | now |\n\n| Accepted | maybe |\n")
            self.assertFalse(state.lab_accepted())
            adr.write_text("| Status | Date |\n| --- | --- |\n| Accepted | now |\n")
            self.assertTrue(state.lab_accepted())

    def test_create_and_inverse_replace_only_the_source_and_session(self):
        for action in ("create", "delete"):
            if action == "delete":
                self.prepare_delete()
            original = copy.deepcopy(self.live.cm)
            code, result = capture(lab.main, self.args)
            self.assertEqual(code, 0, result)
            self.assertEqual(result["version"], "11")
            self.assertEqual(result["hash"], self.args[5])
            self.assertGreater(result["publishedAt"], 0)
            self.assertEqual(self.live.cm, original)
            self.assertEqual(self.written["metadata"]["annotations"].get(state.SESSION), SESSION if action == "create" else None)
            self.assertEqual(source.read(self.written, state.CFG).hash, self.args[5])
        self.assertEqual(self.write.call_count, 2)

    def test_wrong_cluster_source_uid_version_hash_candidate_or_session(self):
        for index, value in enumerate(("other", "other", "other", "20", "old", "wrong", "existing", "invalid", "1")):
            with self.subTest(index=index):
                self.args[index], old = value, self.args[index]
                self.refused()
                self.args[index] = old
        self.live.cm["metadata"]["name"] = "different"
        self.refused()
        self.live.cm["metadata"]["name"] = "teams-source"
        self.accepted.return_value = False
        self.refused()

    def test_approval_or_unrelated_controller_action_is_refused(self):
        self.live.cm["metadata"]["annotations"][APPROVAL_ANNOTATION] = "anything"
        self.refused()
        del self.live.cm["metadata"]["annotations"][APPROVAL_ANNOTATION]
        del self.live.cluster.namespaces["team-payments"]["metadata"]["labels"]["oss-platform.dev/team"]
        self.refused()

    def test_candidate_plan_must_only_contain_the_expected_actions(self):
        original = self.live.plan(self.live.snapshot)
        changed = self.live.plan(inventory([*BASE, DEMO]).snapshot)
        changed.actions[0].verb = "adopt"
        with mock.patch.object(self.live, "plan", side_effect=[original, changed]):
            self.refused()
        changed.actions[0].verb = "create"
        changed.removals.held.append(("other", 1))
        with mock.patch.object(self.live, "plan", side_effect=[original, changed]):
            self.refused()

    def test_creation_will_not_adopt_any_collision(self):
        other = inventory([*BASE, DEMO])
        for resource in ("namespaces", "access_bindings", "groups"):
            obj = "idp" if resource == "groups" else "cluster"
            items = getattr(getattr(self.live, obj), resource)
            items[NS] = getattr(getattr(other, obj), resource)[NS]
            self.refused()
            del items[NS]

    def test_extra_file_changed_declaration_or_symlink_is_refused_even_with_valid_hash(self):
        self.file.write_text(self.file.read_text() + "# extra\n")
        self.refused()
        shutil.copyfile(state.DECLARATION, self.file)
        unrelated = Team("other", "Other", ("u-ways",))
        extra = self.folder / "other.yaml"
        extra.write_text(json.dumps(unrelated.to_dict()))
        self.args[5] = render_snapshot([*BASE, DEMO, unrelated])[1]
        self.refused()
        extra.unlink()
        extra.symlink_to(self.file)
        self.args[5] = render_snapshot([*BASE, DEMO])[1]
        self.refused()

    def test_deletion_rechecks_unchanged_managed_empty_team_and_session(self):
        self.prepare_delete()
        original = self.live
        for issue in (
            "component", "project", "ownership", "identity", "group", "session", "incomplete", "idp",
            "members", "nested-members", "extra-cell", "workload", "foreign-binding", "changed-fields",
        ):
            with self.subTest(issue=issue):
                live = self.observer.return_value = copy.deepcopy(original)
                contents = live.cluster.contents[NS]
                if issue == "component":
                    contents.components = 1
                if issue == "project":
                    contents.of("Project")["extra"] = contents.of("Project")[DEMO.name]
                if issue == "ownership":
                    live.cluster.access_bindings[NS]["metadata"]["annotations"] = {}
                if issue == "identity":
                    live.namespaces[NS]["metadata"]["uid"] = "replacement"
                if issue == "group":
                    live.idp.groups[NS].id = "replacement"
                if issue == "members":
                    live.idp.groups[NS].members.add("new-user")
                if issue == "nested-members":
                    live.nested[NS] = ["other-group"]
                if issue == "extra-cell":
                    live.namespaces["extra"] = {"metadata": {"labels": {"openchoreo.dev/namespace": NS}}}
                if issue == "workload":
                    live.occupied.add(NS)
                if issue == "foreign-binding":
                    contents.of("ProjectReleaseBinding")["extra"] = contents.of("ProjectReleaseBinding")["demo-orbit-development"]
                if issue == "changed-fields":
                    live.namespaces[NS]["metadata"]["annotations"]["new"] = "foreign"
                if issue == "session":
                    live.cm["metadata"]["annotations"][state.SESSION] = "0" * 64
                if issue == "incomplete":
                    live.cluster.errors.append("list failed")
                if issue == "idp":
                    live.idp.available = False
                self.refused()

    def test_lost_response_is_not_a_definite_rejection_or_a_retry(self):
        self.write.side_effect = ttlib.Fail("sensitive provider response")
        code, doc = capture(lab.main, self.args)
        self.assertEqual(code, 1)
        self.assertNotIn("unpublished", doc)
        self.assertNotIn("sensitive", doc["error"])
        self.write.assert_called_once()
