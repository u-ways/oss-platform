"""Planning (tasks 3.2 and 3.4-3.7): the subset diff and its actions, orphans and the removal
guards, the rate limit and removal order, ownership boundaries, the identity-provider plan, and
the plan text."""

from __future__ import annotations

import copy
import dataclasses
import json
import os
import unittest

import tthelp
from teams_controller import desired
from teams_controller.idp import Group
from teams_controller.model import Quota, Team
from teams_controller.observe import ClusterState, IdpState, cluster_to_dict, idp_to_dict
from teams_controller.plan import make_plan, object_diff, render_text, subset_diff

CFG = tthelp.CFG
REF = tthelp.REFERENCE
TEAMS = [tthelp.CATALOGUE, tthelp.PAYMENTS, tthelp.PLATFORM]
HASH = "a" * 64


def plan(teams=TEAMS, cluster=None, idp=None, approval="", cfg=CFG):
    cluster = cluster if cluster is not None else tthelp.converged_cluster(TEAMS)
    idp = idp if idp is not None else tthelp.converged_idp(TEAMS)
    return make_plan(list(teams), REF, cluster, idp, cfg, HASH, approval)


def summary(p):
    return [(a.verb, a.kind, a.ref) for a in p.actions]


class SubsetDiff(unittest.TestCase):
    def test_extra_observed_fields_are_ignored(self):
        self.assertEqual(subset_diff({"a": 1}, {"a": 1, "b": 2}), [])
        self.assertEqual(subset_diff({"a": [{"x": 1}]}, {"a": [{"x": 1, "y": 2}]}), [])

    def test_differences_are_paths(self):
        self.assertEqual(subset_diff({"a": {"b": 1}}, {"a": {"b": 2}}), [".a.b"])
        self.assertEqual(subset_diff({"a": [1, 2]}, {"a": [1]}), [".a"])

    def test_object_diff_compares_labels_key_by_key(self):
        want = {"kind": "X", "metadata": {"name": "n", "labels": {"a": "1"}}, "spec": {"s": 1}}
        have = {"kind": "X", "metadata": {"name": "n", "labels": {"a": "1", "other": "kept"}, "uid": "u"}, "spec": {"s": 1}, "status": {}}
        self.assertEqual(object_diff(want, have), [])


class Desired(unittest.TestCase):
    def test_create_from_nothing(self):
        p = plan(cluster=ClusterState({}, {}, {}), idp=IdpState(True, {}, {m: tthelp.user_id(m) for t in TEAMS for m in t.members}))
        kinds = [(a.verb, a.kind) for a in p.actions if a.team == "payments"]
        self.assertEqual(
            kinds,
            [("create", "Namespace"), ("create", "ResourceQuota")]
            + [("create", "Environment")] * 3
            + [("create", "DeploymentPipeline"), ("create", "Project")]
            + [("create", "ProjectReleaseBinding")] * 3
            + [("create", "ClusterAuthzRoleBinding"), ("create", "Group")],
        )
        group = [a for a in p.actions if a.kind == "Group" and a.team == "payments"][0]
        self.assertEqual(group.add, ["u-payments-dev"])
        self.assertEqual(p.teams["payments"].state, "progressing")
        bindings = [a.obj for a in p.actions if a.kind == "ProjectReleaseBinding" and a.team == "payments"]
        self.assertTrue(all("projectRelease" not in b["spec"] for b in bindings))  # OpenChoreo seeds it

    def test_second_pass_plans_nothing(self):
        p = plan()
        self.assertEqual(p.actions, [])
        self.assertEqual({n: t.state for n, t in p.teams.items()}, {"catalogue": "ready", "payments": "ready", "platform": "ready"})
        self.assertEqual(p.teams["payments"].cells["production"], "dp-team-payments-payments-production-0000abcd")
        self.assertEqual(p.managed, 3)

    def test_stripped_label_is_restored(self):
        cluster = tthelp.converged_cluster(TEAMS)
        del cluster.namespaces["team-payments"]["metadata"]["labels"]["app.kubernetes.io/managed-by"]
        self.assertEqual(summary(plan(cluster=cluster)), [("change", "Namespace", "team-payments")])

    def test_tampered_binding_is_reset_and_foreign_key_cleared(self):
        cluster = tthelp.converged_cluster(TEAMS)
        b = cluster.contents["team-payments"].of("ProjectReleaseBinding")["payments-production"]
        b["spec"]["environmentConfigs"].update({"cpu": "64", "namespaceLabels": {"openchoreo.dev/environment": "development"}})
        (action,) = plan(cluster=cluster).actions
        self.assertEqual((action.verb, action.kind, action.name), ("change", "ProjectReleaseBinding", "payments-production"))
        self.assertEqual(action.clear, ["namespaceLabels"])
        self.assertEqual(action.obj["spec"]["environmentConfigs"]["cpu"], "4")
        self.assertIn("spec.environmentConfigs.cpu", action.reason)

    def test_unmarked_same_named_namespace_is_adopted(self):
        cluster = tthelp.converged_cluster(TEAMS)
        meta = cluster.namespaces["team-payments"]["metadata"]
        meta["labels"] = {"kubernetes.io/metadata.name": "team-payments"}
        meta["annotations"] = {}
        actions = plan(cluster=cluster).actions
        self.assertEqual(actions[0].verb, "adopt")
        self.assertEqual(actions[0].obj["metadata"]["labels"]["app.kubernetes.io/managed-by"], "oss-platform-teams")

    def test_terminating_namespace_is_waited_for(self):
        cluster = tthelp.converged_cluster(TEAMS)
        cluster.namespaces["team-payments"]["metadata"]["deletionTimestamp"] = "2026-12-01T10:00:00Z"
        p = plan(cluster=cluster)
        self.assertEqual(p.teams["payments"].state, "terminating")
        self.assertEqual([a for a in p.actions if a.team == "payments" and a.namespace], [])

    def test_project_type_mismatch_is_reported_and_left_alone(self):
        cluster = tthelp.converged_cluster(TEAMS)
        legacy = desired.project(tthelp.PAYMENTS, CFG)
        legacy["metadata"]["name"] = "legacy"
        legacy["spec"]["type"]["name"] = "default"
        cluster.contents["team-payments"].objects["Project"]["legacy"] = legacy
        p = plan(cluster=cluster)
        self.assertEqual(p.actions, [])
        self.assertEqual(p.teams["payments"].state, "project-type-mismatch")
        self.assertIn("project legacy", p.teams["payments"].errors[0])

    def test_a_second_project_gets_bindings(self):
        cluster = tthelp.converged_cluster(TEAMS)
        orders = desired.project(tthelp.PAYMENTS, CFG)
        orders["metadata"]["name"] = "orders-api"
        cluster.contents["team-payments"].objects["Project"]["orders-api"] = orders
        names = [a.name for a in plan(cluster=cluster).actions]
        self.assertEqual(names, ["orders-api-development", "orders-api-staging", "orders-api-production"])

    def test_an_existing_binding_name_is_reused(self):
        cluster = tthelp.converged_cluster(TEAMS)
        bindings = cluster.contents["team-payments"].objects["ProjectReleaseBinding"]
        b = bindings.pop("payments-staging")
        b["metadata"]["name"] = "custom-staging"
        b["spec"]["environmentConfigs"]["cpu"] = "1"
        bindings["custom-staging"] = b
        (action,) = plan(cluster=cluster).actions
        self.assertEqual(action.name, "custom-staging")

    def test_pin_advances_after_a_type_change(self):
        cluster = tthelp.converged_cluster(TEAMS)
        cluster.contents["team-payments"].of("Project")["payments"]["status"]["latestRelease"] = {"name": "rel-2"}
        actions = plan(cluster=cluster).actions
        self.assertEqual([a.name for a in actions], ["payments-development", "payments-staging", "payments-production"])
        self.assertTrue(all(a.obj["spec"]["projectRelease"] == "rel-2" for a in actions))

    def test_reference_environment_change_propagates(self):
        ref = copy.deepcopy(REF)
        ref.environments[1]["spec"]["gateway"] = {"ingress": {"external": {"name": "gw"}}}
        p = make_plan(TEAMS, ref, tthelp.converged_cluster(TEAMS), tthelp.converged_idp(TEAMS), CFG, HASH)
        self.assertEqual({(a.kind, a.ref) for a in p.actions}, {("Environment", f"team-{t.name}/staging") for t in TEAMS})

    def test_quota_change_follows(self):
        bigger = dataclasses.replace(tthelp.PAYMENTS, quota=Quota("2", "8Gi", 40, 2, 1))
        p = plan(teams=[tthelp.CATALOGUE, bigger, tthelp.PLATFORM])
        kinds = sorted({a.kind for a in p.actions})
        self.assertEqual(kinds, ["ProjectReleaseBinding", "ResourceQuota"])
        quota = [a for a in p.actions if a.kind == "ResourceQuota"][0]
        self.assertEqual(quota.obj["spec"]["hard"], {"count/components.openchoreo.dev": "1", "count/projects.openchoreo.dev": "2"})

    def test_unlisted_kind_skips_with_an_error(self):
        cluster = tthelp.converged_cluster(TEAMS)
        cluster.contents["team-payments"].objects["ProjectReleaseBinding"] = None
        cluster.errors.append("list ProjectReleaseBinding in team-payments: HTTP 500")
        p = plan(cluster=cluster)
        self.assertEqual(p.actions, [])
        self.assertTrue(p.partial)
        self.assertIn("cannot list ProjectReleaseBinding", p.teams["payments"].errors[0])


def orphaned(*names, components=0):
    """A converged cluster and IdP for TEAMS plus the named orphan teams."""
    extra = [Team(n, n.title(), ("u-ways",)) for n in names]
    cluster = tthelp.converged_cluster(TEAMS + extra)
    for n in names:
        cluster.contents[f"team-{n}"].components = components
    return cluster, tthelp.converged_idp(TEAMS + extra)


class Orphans(unittest.TestCase):
    def test_one_orphan_is_removed_access_first(self):
        cluster, idp = orphaned("old")
        p = plan(cluster=cluster, idp=idp)
        self.assertEqual(
            summary(p),
            [("remove", "ClusterAuthzRoleBinding", "team-old"), ("remove", "Group", "team-old"), ("remove", "Namespace", "team-old")],
        )
        self.assertEqual(p.removals.removed, ["old"])
        self.assertEqual(p.teams["old"].state, "removing")

    def test_leftover_group_is_found(self):
        idp = tthelp.converged_idp(TEAMS)
        idp.groups["team-old"] = Group("g-old", "team-old", "managed-by=oss-platform-teams; team=old; Old", "ou")
        self.assertEqual(summary(plan(idp=idp)), [("remove", "Group", "team-old")])

    def test_leftover_access_binding_is_found(self):
        cluster = tthelp.converged_cluster(TEAMS)
        cluster.access_bindings["team-old"] = desired.access_binding(Team("old", "Old", ("u-ways",)), CFG)
        self.assertEqual(summary(plan(cluster=cluster)), [("remove", "ClusterAuthzRoleBinding", "team-old")])

    def test_idp_outage_defers_every_removal_but_kubernetes_still_converges(self):
        cluster, _ = orphaned("old")
        del cluster.namespaces["team-payments"]
        p = plan(cluster=cluster, idp=IdpState(False, error="connection refused"))
        self.assertEqual(p.removals.deferred, [("old", "idp-unavailable")])
        self.assertEqual(p.teams["old"].state, "deferred")
        self.assertFalse(any(a.kind.startswith("Group") for a in p.actions))
        self.assertIn(("create", "Namespace", "team-payments"), summary(p))
        self.assertEqual(p.idp, "unavailable")

    def test_incomplete_observation_defers_removals(self):
        cluster, idp = orphaned("old")
        cluster.errors.append("list Project in team-old: timeout")
        p = plan(cluster=cluster, idp=idp)
        self.assertEqual(p.removals.deferred, [("old", "observation-incomplete")])
        self.assertEqual(p.actions, [])

    def test_mass_removal_is_blocked(self):
        cluster, idp = orphaned("e2e-e", "e2e-f", "e2e-g")
        p = plan(cluster=cluster, idp=idp)
        self.assertEqual(p.actions, [])
        self.assertEqual(p.removals.blocked, {"reason": "mass-delete", "teams": ["e2e-e", "e2e-f", "e2e-g"], "hash": HASH})
        self.assertEqual(p.teams["e2e-f"].state, "blocked")

    def test_an_approval_for_another_hash_does_not_count(self):
        cluster, idp = orphaned("e2e-e", "e2e-f", "e2e-g")
        self.assertIsNotNone(plan(cluster=cluster, idp=idp, approval="b" * 64).removals.blocked)

    def test_approved_mass_removal_goes_one_per_pass(self):
        cluster, idp = orphaned("e2e-e", "e2e-f", "e2e-g")
        p = plan(cluster=cluster, idp=idp, approval=HASH)
        self.assertIsNone(p.removals.blocked)
        self.assertEqual(p.removals.removed, ["e2e-e"])
        self.assertEqual(p.removals.deferred, [("e2e-f", "rate-limit"), ("e2e-g", "rate-limit")])

    def test_teams_with_components_are_held(self):
        cluster, idp = orphaned("old", components=1)
        p = plan(cluster=cluster, idp=idp)
        self.assertEqual(p.actions, [])
        self.assertEqual(p.removals.held, [("old", 1)])
        self.assertEqual(p.teams["old"].reason, "1 component")

    def test_uncountable_components_hold(self):
        cluster, idp = orphaned("old")
        cluster.contents["team-old"].components = None
        self.assertEqual(plan(cluster=cluster, idp=idp).removals.held, [("old", None)])

    def test_rate_limit_in_name_order(self):
        cluster, idp = orphaned("e2e-d", "e2e-c")
        p = plan(cluster=cluster, idp=idp)
        self.assertEqual(p.removals.removed, ["e2e-c"])
        self.assertEqual(p.removals.deferred, [("e2e-d", "rate-limit")])

    def test_teams_already_removing_are_not_counted_again(self):
        cluster, idp = orphaned("e2e-c", "e2e-d")
        cluster.namespaces["team-e2e-c"]["metadata"]["deletionTimestamp"] = "2026-12-01T10:00:00Z"
        del cluster.access_bindings["team-e2e-c"]
        del idp.groups["team-e2e-c"]
        p = plan(cluster=cluster, idp=idp)
        self.assertEqual(p.removals.removed, ["e2e-d"])
        self.assertEqual(p.teams["e2e-c"].state, "removing")
        self.assertNotIn(("remove", "Namespace", "team-e2e-c"), summary(p))

    def test_unmarked_team_objects_are_never_planned(self):
        cluster = tthelp.converged_cluster(TEAMS)
        cluster.namespaces["team-legacy"] = {"metadata": {"name": "team-legacy", "labels": {}}, "status": {"phase": "Active"}}
        cluster.access_bindings["team-legacy"] = {"metadata": {"name": "team-legacy"}, "spec": {}}
        idp = tthelp.converged_idp(TEAMS)
        idp.groups["team-legacy"] = Group("g", "team-legacy", "made by hand", "ou")
        p = plan(cluster=cluster, idp=idp)
        self.assertEqual(p.actions, [])
        self.assertNotIn("legacy", p.teams)

    def test_either_mark_is_enough(self):
        cluster, idp = orphaned("old")
        del cluster.namespaces["team-old"]["metadata"]["labels"]["app.kubernetes.io/managed-by"]
        self.assertIn(("remove", "Namespace", "team-old"), summary(plan(cluster=cluster, idp=idp)))


class IdentityProvider(unittest.TestCase):
    def test_members_added_and_removed_users_only(self):
        idp = tthelp.converged_idp(TEAMS)
        group = idp.groups["team-payments"]
        group.members = {"u-someone-else"}
        idp.users["payments-dev@example.org"] = "u-payments-dev"
        (action,) = plan(idp=idp).actions
        self.assertEqual((action.kind, action.add, action.remove), ("GroupMembers", ["u-payments-dev"], ["u-someone-else"]))

    def test_unknown_member_is_reported_not_fatal(self):
        idp = tthelp.converged_idp(TEAMS)
        idp.users["payments-dev@example.org"] = None
        p = plan(idp=idp)
        self.assertEqual(p.teams["payments"].missing_members, ["payments-dev@example.org"])
        (action,) = p.actions
        self.assertEqual(action.remove, ["u-payments-dev"])

    def test_wrong_description_is_corrected(self):
        idp = tthelp.converged_idp(TEAMS)
        idp.groups["team-payments"].description = "managed-by=oss-platform-teams; team=payments; Old name"
        (action,) = plan(idp=idp).actions
        self.assertEqual(
            (action.verb, action.kind, action.description), ("change", "Group", "managed-by=oss-platform-teams; team=payments; Payments")
        )

    def test_same_named_unmanaged_group_is_adopted(self):
        idp = tthelp.converged_idp(TEAMS)
        idp.groups["team-payments"].description = "made by hand"
        (action,) = plan(idp=idp).actions
        self.assertEqual(action.verb, "adopt")

    def test_no_idp_action_while_unavailable(self):
        p = plan(cluster=ClusterState({}, {}, {}), idp=IdpState(False, error="down"))
        self.assertFalse(any(a.kind.startswith("Group") for a in p.actions))
        self.assertTrue(any(a.kind == "Namespace" for a in p.actions))


class Text(unittest.TestCase):
    """A plan that creates one team, changes a quota, removes one team and defers another."""

    def scenario(self):
        new = Team("e2e-a", "E2E A", ("u-ways",))
        smaller = dataclasses.replace(tthelp.PAYMENTS, quota=Quota("2", "8Gi", 40))
        cluster, idp = orphaned("e2e-c", "e2e-d")
        teams = [tthelp.CATALOGUE, smaller, tthelp.PLATFORM, new]
        return teams, cluster, idp

    def test_golden_output(self):
        teams, cluster, idp = self.scenario()
        text = render_text(plan(teams=teams, cluster=cluster, idp=idp))
        golden = tthelp.GOLDEN / "plan.txt"
        if os.environ.get("TT_UPDATE_GOLDEN"):
            golden.write_text(text)
        self.assertEqual(text, golden.read_text())
        self.assertTrue(text.startswith(f"snapshot {HASH}\n"))
        self.assertIn("\n+ team e2e-a\n", text)
        self.assertIn("\n! team payments\n", text)
        self.assertIn("\n- team e2e-c\n", text)
        self.assertIn("\n= team e2e-d: deferred (rate-limit)\n", text)

    def test_recorded_observation_round_trip(self):
        """`plan --observation FILE` replays a recorded observation: the recorded file in
        fixtures/observation.json gives the golden plan."""
        teams, cluster, idp = self.scenario()
        recorded = {
            "reference": {"pipeline": REF.pipeline, "environments": REF.environments},
            "cluster": cluster_to_dict(cluster),
            "idp": idp_to_dict(idp),
            "approval": "",
        }
        path = tthelp.FIXTURES / "observation.json"
        if os.environ.get("TT_UPDATE_GOLDEN"):
            path.write_text(json.dumps(recorded, indent=1, sort_keys=True) + "\n")
        self.assertEqual(json.loads(path.read_text()), json.loads(json.dumps(recorded)))

    def test_blocked_plan_names_the_approve_command(self):
        cluster, idp = orphaned("e2e-e", "e2e-f", "e2e-g")
        text = render_text(plan(cluster=cluster, idp=idp))
        self.assertIn(f"just approve-team-removal {HASH}", text)
        self.assertIn("= team e2e-e: blocked (mass-delete)", text)

    def test_blocked_plan_of_an_unpublished_snapshot_says_to_publish_first(self):
        cluster, idp = orphaned("e2e-e", "e2e-f", "e2e-g")
        text = render_text(plan(cluster=cluster, idp=idp), published=False)
        self.assertIn("not published yet; publish it with `just apply-teams`, then approve it", text)
        self.assertNotIn("approve with", text)

    def test_converged_plan(self):
        self.assertEqual(render_text(plan()), f"snapshot {HASH}\nno changes\n")


if __name__ == "__main__":
    unittest.main()
