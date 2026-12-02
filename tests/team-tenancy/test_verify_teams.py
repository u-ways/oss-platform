"""Unit tests of scripts/team-tenancy/verify_teams.py with kubectl, the OpenChoreo API and ThunderID
stubbed: teams-in-sync (the spec scenario "An unpublished team is caught", an extra team and a hash
difference), the quantity helpers, and how main reports a setup failure or an unreadable
fingerprint with one line and one row per wanted check."""

from __future__ import annotations

import contextlib
import io
import json
import os
import tempfile
import unittest
from typing import Any
from unittest import mock

import tthelp
import verify_teams as vt
from teams_controller.idp import Group
from teams_controller.model import Team, render_snapshot

MANAGED = "app.kubernetes.io/managed-by"
SEEDED = [tthelp.CATALOGUE, tthelp.PAYMENTS, tthelp.PLATFORM]
BILLING = Team("billing", "Billing", ("u-ways",), "", ("billing-dev@example.org",))


class FakeIdp:
    def __init__(self, names: list[str]) -> None:
        self.groups = [Group(f"g-{n}", f"team-{n}", "managed-by=oss-platform-teams; team=" + n, "ou") for n in names]
        # a group the platform does not manage is never counted
        self.groups.append(Group("g-x", "team-unmanaged", "made by hand", "ou"))

    def list_groups(self) -> list[Group]:
        return list(self.groups)

    def member_ids(self, group_id: str) -> set[str]:
        return set()


class Cluster:
    """The live side: the published snapshot, team namespaces, access bindings, API and groups."""

    def __init__(self, published: list[Team], names: list[str] | None = None) -> None:
        self.text, self.hash = render_snapshot(published)
        names = [t.name for t in published] if names is None else names
        self.namespaces = list(names)
        self.api = list(names)
        self.carbs = list(names)
        self.groups = list(names)

    def configmap(self) -> dict[str, Any]:
        return {"metadata": {"annotations": {"oss-platform.dev/source-sha256": self.hash}}, "data": {"teams.json": self.text}}

    def klist(self, resource: str, namespace: str | None = None, selector: str | None = None, **_: Any) -> list[dict[str, Any]]:
        if resource == "namespaces":
            return [{"metadata": {"name": f"team-{n}", "labels": {MANAGED: "oss-platform-teams"}}} for n in self.namespaces]
        if resource == "clusterauthzrolebindings.openchoreo.dev":
            return [{"metadata": {"name": f"team-{n}", "labels": {MANAGED: "oss-platform-teams"}}} for n in self.carbs]
        raise AssertionError(f"unexpected list of {resource}")

    def api_get(self, path: str, token: str) -> dict[str, Any]:
        assert path == "/api/v1/namespaces", path
        return {"items": [{"metadata": {"name": f"team-{n}"}} for n in self.api] + [{"metadata": {"name": "default"}}]}


def rendered(teams: list[Team]) -> tuple[str, str]:
    """What ttlib.render_teams returns for a folder of `teams`: the hash, then the text."""
    text, digest = render_snapshot(teams)
    return digest, text


@contextlib.contextmanager
def live(files: list[Team], cluster: Cluster):
    """verify_teams with teams/ rendering to `files` and the cluster stubbed."""
    with contextlib.ExitStack() as stack:
        stack.enter_context(mock.patch.object(vt.ttlib, "render_teams", return_value=rendered(files)))
        stack.enter_context(mock.patch.object(vt.ttlib, "published", return_value=cluster.configmap()))
        stack.enter_context(mock.patch.object(vt.ttlib, "automation_token", return_value="token"))
        stack.enter_context(mock.patch.object(vt.ttlib, "api_get", side_effect=cluster.api_get))
        stack.enter_context(mock.patch.object(vt.ttlib, "idp_client", return_value=FakeIdp(cluster.groups)))
        stack.enter_context(mock.patch.object(vt, "klist", side_effect=cluster.klist))
        yield vt.Verify()


class TeamsInSync(unittest.TestCase):
    def test_in_sync(self):
        with live(SEEDED, Cluster(SEEDED)) as verify:
            self.assertEqual(verify.teams_in_sync(), "3 teams")

    def test_an_unpublished_team_is_caught(self):
        """Spec scenario: a team file that is not published is missing from the snapshot and the
        cluster, and the render hash differs from the published one."""
        with live([*SEEDED, BILLING], Cluster(SEEDED)) as verify:
            with self.assertRaises(vt.Fail) as caught:
                verify.teams_in_sync()
        message = str(caught.exception)
        for where in ("published snapshot", "namespaces", "OpenChoreo API", "access bindings", "ThunderID groups"):
            self.assertIn(f"billing is missing from the {where}", message)
        self.assertIn("the render of teams/", message)
        self.assertIn("differs from the published snapshot", message)
        self.assertNotIn("payments", message)

    def test_an_extra_team_is_caught(self):
        cluster = Cluster(SEEDED)
        cluster.namespaces.append("e2e-x")
        cluster.groups.append("e2e-x")
        with live(SEEDED, cluster) as verify:
            with self.assertRaises(vt.Fail) as caught:
                verify.teams_in_sync()
        message = str(caught.exception)
        self.assertIn("e2e-x is extra in the namespaces", message)
        self.assertIn("e2e-x is extra in the ThunderID groups", message)
        self.assertNotIn("differs from the published snapshot", message)

    def test_a_changed_team_differs_only_in_the_hash(self):
        """Same names, different content (a new quota): only the hash difference is reported."""
        changed = [tthelp.CATALOGUE, tthelp.PAYMENTS, Team("platform", "Platform", ("u-ways",), "Edited.", ("platform-dev@example.org",))]
        with live(changed, Cluster(SEEDED)) as verify:
            with self.assertRaises(vt.Fail) as caught:
                verify.teams_in_sync()
        message = str(caught.exception)
        self.assertNotIn("missing", message)
        self.assertNotIn("extra", message)
        self.assertIn("differs from the published snapshot", message)

    def test_nothing_published(self):
        with live(SEEDED, Cluster(SEEDED)) as verify, mock.patch.object(vt.ttlib, "published", return_value=None):
            with self.assertRaisesRegex(vt.Fail, "no published snapshot"):
                verify.teams_in_sync()


class Quantities(unittest.TestCase):
    def test_millicores(self):
        for value, want in (("500m", 500), ("2", 2000), ("0.5", 500), ("1.25", 1250), (4, 4000)):
            with self.subTest(value=value):
                self.assertEqual(vt.millicores(value), want)

    def test_mebibytes(self):
        for value, want in (("512Mi", 512), ("8Gi", 8192), ("1.5Gi", 1536), ("2048Ki", 2), (str(64 * 1024 * 1024), 64)):
            with self.subTest(value=value):
                self.assertEqual(vt.mebibytes(value), want)


class Main(unittest.TestCase):
    def run_main(self, argv: list[str]) -> tuple[int, str, list[dict[str, Any]]]:
        with tempfile.TemporaryDirectory() as tmp:
            rows = os.path.join(tmp, "rows.jsonl")
            out = io.StringIO()
            with mock.patch.dict(os.environ, {"VERIFY_ROWS": rows}), contextlib.redirect_stdout(out):
                code = vt.main(argv)
            parsed = [json.loads(line) for line in open(rows, encoding="utf-8")] if os.path.exists(rows) else []
        return code, out.getvalue(), parsed

    def test_unknown_check(self):
        with contextlib.redirect_stderr(io.StringIO()):
            self.assertEqual(vt.main(["no-such-check"]), 2)

    def test_a_setup_failure_fails_every_wanted_check_with_a_row(self):
        with mock.patch.object(vt.ttlib, "render_teams", side_effect=vt.Fail("render-source failed: boom")):
            code, out, rows = self.run_main([])
        self.assertEqual(code, 1)
        self.assertEqual([r["check"] for r in rows], vt.VERIFY_IDS)
        self.assertTrue(all(r["status"] == "fail" and "setup failed: render-source failed: boom" in r["detail"] for r in rows))
        self.assertEqual(out.count("FAIL "), len(vt.VERIFY_IDS))
        self.assertIn(f"0 passed, {len(vt.VERIFY_IDS)} failed", out)

    def test_an_empty_setup_error_still_has_a_reason(self):
        with mock.patch.object(vt.ttlib, "render_teams", side_effect=KeyError()):
            _, out, rows = self.run_main(["controller-ready"])
        self.assertEqual(rows[0]["detail"], "setup failed: KeyError")
        self.assertIn("FAIL controller-ready: setup failed: KeyError", out)

    def test_the_fingerprint_is_taken_only_for_unchanged(self):
        with (
            mock.patch.object(vt.ttlib, "render_teams", return_value=rendered(SEEDED)),
            mock.patch.object(vt.Verify, "fingerprint", side_effect=AssertionError("must not be read")),
            mock.patch.object(vt.Verify, "controller_ready", return_value="last pass 3s ago"),
        ):
            code, _, rows = self.run_main(["controller-ready"])
        self.assertEqual(code, 0)
        self.assertEqual([(r["check"], r["status"]) for r in rows], [("controller-ready", "pass")])

    def test_an_unreadable_fingerprint_fails_only_unchanged(self):
        with (
            mock.patch.object(vt.ttlib, "render_teams", return_value=rendered(SEEDED)),
            mock.patch.object(vt.Verify, "fingerprint", side_effect=vt.Fail("ThunderID is unreachable")),
            mock.patch.object(vt.Verify, "controller_ready", return_value=""),
        ):
            code, _, rows = self.run_main(["controller-ready", "unchanged"])
        self.assertEqual(code, 1)
        self.assertEqual([(r["check"], r["status"]) for r in rows], [("controller-ready", "pass"), ("unchanged", "fail")])
        self.assertIn("no fingerprint before the first check: ThunderID is unreachable", rows[1]["detail"])


if __name__ == "__main__":
    unittest.main()
