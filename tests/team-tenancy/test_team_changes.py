"""Both clients use the same validation, file authoring, observations and retry logic."""

from __future__ import annotations

import json
import os
import signal
import subprocess
import unittest
from concurrent.futures import ThreadPoolExecutor
from unittest import mock

import tthelp
import team_changes as changes
import team_state
import ttlib
from lifecycle_fixture import CREATE, NS, Fixture
from teams_controller.model import parse_snapshot


def removal(row):
    return {"confirm": row["name"], "revision": row["revision"]}


@unittest.skipUnless(tthelp.yq(), "requires the pinned yq")
class Changes(unittest.TestCase):
    def test_lab_through_the_controller_and_back(self):
        with Fixture() as lab:
            original = lab.api.listing()
            self.assertIsNone(original["operation"])
            preview = lab.api.change(None, {**CREATE, "dryRun": True}, "cli")
            self.assertIn("+++ b/teams/demo-orbit.yaml", preview["diff"])
            self.assertIn("authorised lab", preview["reason"])
            self.assertFalse(lab.file.exists() or lab.api.journal.exists() or lab.publications)
            submitted = lab.api.change(None, CREATE, "portal")
            self.assertEqual(submitted["phase"], "Reconciling")
            self.assertEqual(lab.file.read_bytes(), team_state.DECLARATION.read_bytes())
            self.assertIsNone(lab.env.kube.get("namespaces", "", NS))
            lab.pass_once()
            row = lab.row()
            self.assertTrue(row["coreReady"])
            self.assertEqual(row["phase"], "Reconciling")
            self.assertFalse(row["deletable"])
            lab.pass_once(cells=True)
            ready = lab.row()
            self.assertEqual(ready["phase"], "Ready")
            self.assertTrue(ready["deletable"])
            self.assertEqual(set(ready["cells"]), team_state.ENVIRONMENTS)
            self.assertEqual(lab.api.change(None, CREATE, "cli")["phase"], "Ready")
            self.assertEqual(len(lab.publications), 1)
            self.assertEqual(lab.api.journal.stat().st_mode & 0o777, 0o600)
            lab.restart()
            self.assertEqual(lab.row(), ready)
            intent = removal(ready)
            result = lab.api.change("demo-orbit", {**intent, "dryRun": True}, "portal")
            self.assertIn("--- a/teams/demo-orbit.yaml", result["diff"])
            self.assertTrue(lab.file.exists())
            self.assertEqual(lab.delete()["phase"], "Deleting")
            self.assertFalse(lab.file.exists())
            lab.env.kube.terminating = True
            lab.pass_once()
            self.assertTrue(lab.row()["terminating"])
            self.assertFalse(lab.row()["access"] or lab.row()["group"])
            lab.env.kube.finish_deletions()
            lab.restart()
            self.assertEqual(lab.row()["phase"], "Deleting")
            lab.drop_cells()
            lab.finished = original["controller"]["finishedAt"]
            self.assertEqual(lab.row()["phase"], "Deleting")
            lab.pass_once()
            final = lab.api.listing()
            self.assertEqual(final["hash"], original["hash"])
            self.assertEqual(final["operation"]["phase"], "Deleted")
            self.assertTrue(final["operation"]["cellsGone"])
            self.assertEqual(final["operation"]["namespaceUid"], ready["namespaceUid"])
            self.assertEqual(final["operation"]["cells"], ready["cells"])
            for key in ("name", "identity", "fingerprint"):
                self.assertEqual([t[key] for t in original["teams"]], [t[key] for t in final["teams"]])
            self.assertEqual(lab.api.change("demo-orbit", intent, "portal")["phase"], "Deleted")
            self.assertEqual(len(lab.publications), 2)
            self.assertIn("action=create kind=Namespace name=team-demo-orbit", lab.env.log.getvalue())
            self.assertIn("action=remove kind=Namespace name=team-demo-orbit", lab.env.log.getvalue())
            with self.assertRaisesRegex(changes.Problem, "already been used"):
                lab.api.change(None, CREATE, "cli")
            lab.restart()
            self.assertNotEqual(original["session"], lab.api.session)
            # Removing the portal Group after namespace termination was a write.
            self.assertEqual(final["controller"]["outcome"], "applied")
            self.assertNotIn(NS, lab.env.portal_file())
            lab.pass_once()
            self.assertEqual(lab.api.listing()["controller"]["outcome"], "converged")
            self.assertNotEqual(lab.create()["namespaceUid"], ready["namespaceUid"])
            with self.assertRaisesRegex(changes.Problem, "revision"):
                lab.api.change("demo-orbit", intent, "portal")
            self.assertTrue(lab.file.exists())

    def test_review_is_one_file_and_no_publication(self):
        with Fixture(lab=False) as f:
            original = f.api.listing()
            data = {**CREATE, "displayName": "Orbit: 'Demo' #1", "codeowners": ["u-ways", "123"]}
            first = f.api.change(None, data, "cli")
            self.assertEqual(first["phase"], "Awaiting review")
            self.assertIn("pull request", first["reason"])
            self.assertEqual(tthelp.yaml_docs(f.file), [data])
            f.restart()
            self.assertEqual(f.api.change(None, data, "portal"), first)
            self.assertEqual(f.row()["phase"], "Awaiting review")
            self.assertEqual(f.api.listing()["hash"], original["hash"])
            self.assertFalse(f.publications)
            with self.assertRaisesRegex(changes.Problem, "pending"):
                f.api.change(None, {**CREATE, "name": "second"}, "cli")
            # Simulate the normal reviewer's eventual publication from main.
            source = f.env.kube.get("configmaps", ttlib.NS, "teams-source")
            saved = f.env.kube.put({**source, "data": {"teams.json": ttlib.render_teams(str(f.directory))[1]}})
            saved["metadata"]["annotations"]["oss-platform.dev/source-sha256"] = f.api.op["afterHash"]
            f.api.listing()
            f.pass_once(cells=True)
            ready = f.row()
            self.assertEqual(ready["phase"], "Ready")
            deleted = f.api.change("demo-orbit", removal(ready), "portal")
            self.assertEqual(deleted["phase"], "Awaiting review")
            self.assertEqual(f.api.change("demo-orbit", removal(ready), "cli"), deleted)
            self.assertFalse(f.publications or f.file.exists())
            self.assertIn("demo-orbit", [t.name for t in parse_snapshot(json.loads(saved["data"]["teams.json"]))])
            live = f.delegate("inspect-team-state")
            live["teams"]["demo-orbit"].update(deletable=False, deleteReason="Move the remaining Components.")
            with mock.patch.object(changes, "delegate", return_value=live):
                self.assertEqual(f.row()["phase"], "Held")
                with self.assertRaisesRegex(changes.Problem, "Components"):
                    f.api.change("demo-orbit", removal(ready), "cli")
                live["teams"]["demo-orbit"].update(fingerprint="replaced")
                self.assertEqual(f.row()["phase"], "Failed")
            self.assertEqual(f.row()["phase"], "Awaiting review")
            # A second reviewed publication restores the original hash. An old pass
            # cannot remove the row, even across a restart.
            removed = f.env.kube.put({**saved, "data": {"teams.json": ttlib.render_teams(str(f.directory))[1]}})
            removed["metadata"]["annotations"]["oss-platform.dev/source-sha256"] = original["hash"]
            f.restart()
            self.assertEqual(f.row()["phase"], "Deleting")
            f.pass_once()
            self.assertEqual(f.row()["phase"], "Deleting")
            f.drop_cells()
            f.pass_once()
            final = f.api.listing()
            self.assertEqual(final["hash"], original["hash"])
            self.assertEqual(final["operation"]["phase"], "Deleted")
            self.assertEqual(f.api.change("demo-orbit", removal(ready), "cli")["phase"], "Deleted")
            self.assertFalse(f.publications or f.file.exists())

    def test_bad_inputs_and_file_conflicts_never_edit(self):
        with Fixture(lab=False) as f:
            for patch in ({"name": "../bad"}, {"codeowners": ["@bad"]}, {"codeowners": ["a", "a"]},
                          {"displayName": " "}, {"name": "payments"}, {"quota": {}}, {"dryRun": 1}):
                with self.subTest(patch=patch), self.assertRaises(changes.Problem):
                    f.api.change(None, {**CREATE, **patch}, "cli")
            for name in ("payments", "../bad", "demo-orbit"):
                with self.assertRaises(changes.Problem):
                    f.api.change(name, {"confirm": name, "revision": "bogus"}, "portal")
            f.file.symlink_to(f.directory / "payments.yaml")
            with self.assertRaisesRegex(changes.Problem, "symlinks"):
                f.api.change(None, CREATE, "cli")
            f.file.unlink()
            for filename in (".yaml", ".yml"):
                path = f.directory / filename
                path.touch()
                with self.assertRaises(changes.Problem):
                    f.api.change(None, CREATE, "cli")
                path.unlink()
            with mock.patch.dict(os.environ, {"TT_CHECK_JSONSCHEMA": "/missing-schema-validator"}):
                with self.assertRaisesRegex(changes.Problem, "failed validation"):
                    f.api.change(None, CREATE, "cli")
            self.assertFalse(f.publications or f.file.exists() or f.api.journal.exists())

    def test_conflicting_creates_are_serialised(self):
        with Fixture(lab=False) as f, ThreadPoolExecutor(2) as pool:
            results = [pool.submit(f.api.change, None, {**CREATE, "displayName": caller}, caller) for caller in ("cli", "portal")]
            self.assertEqual(sum(isinstance(job.exception(), changes.Problem) for job in results), 1)
            self.assertEqual(tthelp.yaml_docs(f.file)[0]["displayName"], f.api.op["client"])

    def test_ignored_paths_are_refused_before_preview_or_submission(self):
        git = changes._git
        with Fixture(lab=False) as f, mock.patch.dict(os.environ, {
            "HOME": str(f.home), "GIT_CONFIG_GLOBAL": os.devnull, "GIT_CONFIG_NOSYSTEM": "1", "XDG_CONFIG_HOME": str(f.home),
        }):
            # Isolate personal exclusions and exercise the repository's real credential rule.
            repo = f.home / "rules"
            subprocess.run(["git", "init", "--quiet", str(repo)], check=True)
            (repo / ".gitignore").write_bytes((tthelp.ROOT / ".gitignore").read_bytes())
            with mock.patch.object(changes, "_git", side_effect=lambda root, *args: git(repo, *args)):
                for preview in (True, False):
                    with self.assertRaisesRegex(changes.Problem, "Git ignores"):
                        f.api.change(None, {**CREATE, "name": "kubeconfig", "dryRun": preview}, "portal")
                self.assertFalse(git(repo, "check-ignore", "--no-index", "--", "teams/billing.yaml"))
            self.assertFalse((f.directory / "kubeconfig.yaml").exists() or f.api.journal.exists() or f.publications)

    def test_rejection_rolls_back_only_the_unpublished_edit(self):
        with Fixture() as lab:
            lab.refuse = True
            with self.assertRaisesRegex(changes.Problem, "Concurrent"):
                lab.api.change(None, CREATE, "portal")
            self.assertFalse(lab.file.exists() or lab.publications or lab.api.journal.exists())
            lab.refuse = False
            ready = lab.create()
            lab.refuse = True
            with self.assertRaisesRegex(changes.Problem, "Concurrent"):
                lab.delete()
            self.assertEqual(lab.file.read_bytes(), team_state.DECLARATION.read_bytes())
            self.assertEqual(lab.row(), ready)
            self.assertEqual(len(lab.publications), 1)

    def test_lost_receipt_and_namespace_replacement(self):
        with Fixture() as lab:
            lab.lose_reply = True
            with self.assertRaisesRegex(changes.Problem, "Lost response"):
                lab.api.change(None, CREATE, "portal")
            lab.restart()
            self.assertEqual(lab.row()["phase"], "Reconciling")
            self.assertIsNone(lab.api.listing()["operation"]["publishedAt"])
            lab.pass_once(cells=True)
            self.assertEqual(lab.api.change(None, CREATE, "portal")["phase"], "Ready")
            intent = removal(lab.row())
            lab.env.kube.get("namespaces", "", NS)["metadata"]["uid"] = "replacement"
            self.assertEqual(lab.row()["phase"], "Failed")
            with self.assertRaises(changes.Problem):
                lab.api.change("demo-orbit", intent, "portal")
            self.assertTrue(lab.file.exists())
            self.assertEqual(len(lab.publications), 1)

    def test_lab_preconditions(self):
        with Fixture() as lab:
            with mock.patch.object(team_state, "lab_accepted", return_value=False), self.assertRaisesRegex(changes.Problem, "ADR 017"):
                lab.restart()
            with self.assertRaises(changes.Problem):
                lab.api.change(None, {**CREATE, "displayName": "Similar"}, "portal")
            lab.dirty = " M README.md"
            with self.assertRaisesRegex(changes.Problem, "unrelated"):
                lab.api.change(None, CREATE, "cli")
            lab.dirty = ""
            lab.api.target = "another-cluster"
            with self.assertRaisesRegex(changes.Problem, "target"):
                lab.api.change(None, CREATE, "cli")
            self.assertFalse(lab.file.exists() or lab.publications)

    def test_withdrawn_review_can_be_replaced(self):
        with Fixture(lab=False) as f:
            f.api.change(None, CREATE, "cli")
            f.file.unlink()
            f.restart()
            self.assertIsNone(f.api.listing()["operation"])
            self.assertFalse(f.api.journal.exists())
            f.api.change(None, {**CREATE, "displayName": "A new request"}, "portal")
            self.assertIn("A new request", f.file.read_text())
            self.assertFalse(f.publications)

    def test_interruption_before_dispatch_can_only_resume_the_same_edit(self):
        with Fixture() as lab:
            def interrupt(op):
                if op.get("stage") == "publishing":
                    raise KeyboardInterrupt
                original(op)

            for action in ("create", "delete"):
                original = lab.api._save
                if action == "create":
                    name, fields = None, CREATE
                else:
                    name, fields = "demo-orbit", removal(lab.row())
                with mock.patch.object(lab.api, "_save", side_effect=interrupt), self.assertRaises(KeyboardInterrupt):
                    lab.api.change(name, fields, "portal")
                lab.restart()
                self.assertEqual(lab.row()["phase"], "Failed")
                self.assertIn("Interrupted", lab.row()["reason"])
                self.assertEqual(lab.file.exists(), action == "create")
                with self.assertRaises(changes.Problem):
                    lab.api.change(name, {**fields, "dryRun": True}, "cli")
                with self.assertRaises(changes.Problem):
                    lab.api.change(name, {**fields, "revision": "different"}, "cli")
                self.assertEqual(lab.file.exists(), action == "create")
                self.assertEqual(len(lab.publications), int(action == "delete"))
                lab.api.change(name, fields, "cli")
                lab.pass_once(cells=True)
            self.assertEqual(len(lab.publications), 2)
            self.assertFalse(lab.file.exists())

    def test_ambiguous_dispatch_without_receipt_is_not_replayed_or_undone(self):
        with Fixture() as lab:
            def unavailable(recipe, *args):
                if recipe == "inspect-team-state":
                    return lab.delegate(recipe)
                raise changes.Problem("No response")

            with mock.patch.object(changes, "delegate", side_effect=unavailable), self.assertRaises(changes.Problem):
                lab.api.change(None, CREATE, "cli")
            lab.restart()
            self.assertEqual(lab.row()["phase"], "Failed")
            with self.assertRaisesRegex(changes.Problem, "uncertain"):
                lab.api.change(None, CREATE, "portal")
            self.assertTrue(lab.file.exists())
            self.assertFalse(lab.publications)

    def test_new_main_does_not_strand_an_existing_lab_session(self):
        with Fixture() as lab:
            lab.create()
            def fetch(root, command, *args):
                if command == "rev-parse" and args == ("origin/main",):
                    return "b" * 40
                return lab.git(root, command, *args)

            with mock.patch.object(changes, "_git", side_effect=fetch):
                lab.restart()
                lab.delete()
                lab.pass_once()
                lab.drop_cells()
                self.assertIsNone(lab.row())
                with self.assertRaisesRegex(changes.Problem, "reviewed"):
                    lab.restart()

    def test_held_deletion_and_pending_approval_are_not_successes(self):
        with Fixture() as lab:
            live = lab.delegate("inspect-team-state")
            with mock.patch.object(changes, "delegate", return_value={**live, "approval": True}), self.assertRaises(changes.Problem):
                lab.api.change(None, CREATE, "portal")
            self.assertFalse(lab.file.exists())
            ready = lab.create()
            lab.delete()
            live = lab.delegate("inspect-team-state")
            live["teams"]["demo-orbit"].update(phase="Held", reason="Move the Components.")
            with mock.patch.object(changes, "delegate", return_value=live):
                self.assertEqual(lab.row()["phase"], "Held")
                with self.assertRaisesRegex(changes.Problem, "Components"):
                    lab.api.change("demo-orbit", removal(ready), "portal")
            self.assertEqual(len(lab.publications), 2)

    def test_incomplete_first_inventory_pins_uids_but_allows_a_later_complete_check(self):
        with Fixture() as lab:
            lab.api.change(None, CREATE, "portal")
            lab.pass_once(cells=True)
            live = lab.delegate("inspect-team-state")
            live["teams"]["demo-orbit"].update(deletable=False, fingerprint="incomplete", deleteReason="Check cells.")
            with mock.patch.object(changes, "delegate", return_value=live):
                self.assertEqual(lab.row()["phase"], "Held")
                self.assertFalse(lab.api.op["fingerprint"])
                self.assertTrue(lab.api.op["identity"])
            lab.restart()
            self.assertEqual(lab.row()["phase"], "Ready")
            self.assertEqual(lab.delete()["phase"], "Deleting")

    def test_redirected_or_public_operation_record_is_rejected(self):
        with Fixture(lab=False) as f:
            journal = f.api.journal
            journal.symlink_to(f.directory / "payments.yaml")
            with self.assertRaisesRegex(changes.Problem, "private"):
                f.restart()
            journal.unlink()
            journal.write_text("{}")
            journal.chmod(0o644)
            with self.assertRaisesRegex(changes.Problem, "private"):
                f.restart()


class Delegation(unittest.TestCase):
    def test_server_refusal_and_uncertain_transport_are_distinct(self):
        with mock.patch.object(subprocess, "Popen") as popen:
            child = popen.return_value.__enter__.return_value
            child.returncode = 1
            child.communicate.return_value = ('{"error":"Conflict","unpublished":true}', None)
            with self.assertRaisesRegex(changes.Problem, "Conflict") as rejected:
                changes.delegate("publish-team-lab", "create")
            self.assertTrue(rejected.exception.unpublished)
            child.communicate.return_value = ("provider details", None)
            with self.assertRaisesRegex(changes.Problem, "unavailable"):
                changes.delegate("inspect-team-state")
            child.returncode = 0
            child.communicate.return_value = ('{"version":"10"}', None)
            self.assertEqual(changes.delegate("inspect-team-state"), {"version": "10"})
            child.communicate.side_effect = subprocess.TimeoutExpired("just", 90)
            with mock.patch.object(os, "killpg") as kill, self.assertRaisesRegex(changes.Problem, "uncertain") as ambiguous:
                changes.delegate("publish-team-lab", "create")
            self.assertFalse(ambiguous.exception.unpublished)
            self.assertTrue(popen.call_args.kwargs["start_new_session"])
            kill.assert_called_once_with(child.pid, signal.SIGKILL)
