"""The ThunderID adapter (task 4.3): requests and answers replay the spike 1.6 fixtures in
fixtures/idp/; tokens are cached, refreshed 60 s before expiry and on 401; the secret file is
read again for every mint; lists page through offset and limit; errors are typed."""

import json
import os
import tempfile
import unittest
import urllib.parse
from unittest import mock

import fakes
import tthelp
from teams_controller.config import IdpConfig
from teams_controller.idp import Group, Idp, IdpError, IdpUnavailable

FIXTURES = tthelp.FIXTURES / "idp"


def fixture(name):
    return json.loads(next(FIXTURES.glob(f"*-{name}.json")).read_text())


class Replay(fakes._Server):
    """Answers each request with the fixture whose method and path match, and records bodies."""

    def __init__(self, secret="s3cret"):
        self.secret = secret
        self.routes = {}
        self.tokens = 0
        super().__init__()

    def route(self, name, path=None):
        f = fixture(name)
        self.routes[(f["request"]["method"], path or f["request"]["path"].split("?")[0])] = f

    def handle(self, req):
        if req["path"] == "/oauth2/token":
            form = dict(urllib.parse.parse_qsl(req["raw"].decode()))
            if form.get("client_secret") != self.secret:
                return 401, {"error": "invalid_client"}, "application/json"
            self.tokens += 1
            return 200, {"access_token": f"t{self.tokens}", "expires_in": 3600}, "application/json"
        f = self.routes.get((req["method"], req["path"]))
        if f is None:
            return 404, {"code": "X"}, "application/json"
        return f["response"]["status"], f["response"]["body"], "application/json"


class Fixtures(unittest.TestCase):
    def setUp(self):
        self.server = Replay()
        secret = tempfile.NamedTemporaryFile("w", delete=False)
        secret.write("s3cret\n")
        secret.close()
        self.secret = secret.name
        self.now = [1000.0]
        cfg = IdpConfig(base_url=self.server.url, client_secret_file=secret.name, timeout_seconds=1)
        self.idp = Idp(cfg, clock=lambda: self.now[0])

    def tearDown(self):
        self.server.close()
        os.unlink(self.secret)

    def body(self, method, path):
        req = [r for r in self.server.requests if r["method"] == method and r["path"] == path][-1]
        return json.loads(req["raw"]) if req["raw"] else None

    def test_every_fixture_has_a_request_and_a_status(self):
        files = sorted(FIXTURES.glob("*.json"))
        self.assertGreaterEqual(len(files), 15)
        for path in files:
            data = json.loads(path.read_text())
            self.assertIn(data["request"]["method"], {"GET", "POST", "PUT", "DELETE"})
            self.assertIsInstance(data["response"]["status"], int)
            self.assertNotIn("secret", json.dumps(data["request"]).lower())

    def test_group_lifecycle_matches_the_recorded_calls(self):
        created = fixture("groups-tree-create")
        gid = created["response"]["body"]["id"]
        self.server.route("groups-tree-list", "/groups/tree/default")
        groups = self.idp.list_groups()
        self.assertIn("developers", [g.name for g in groups])
        self.server.route("groups-tree-create", "/groups/tree/default")
        group = self.idp.create_group("team-spike", created["request"]["body"]["description"])
        self.assertEqual(self.body("POST", "/groups/tree/default"), created["request"]["body"])
        self.assertEqual(group.id, gid)
        self.server.route("group-put")
        self.idp.update_group(group, "managed-by=oss-platform-teams; team=spike; Spike team")
        self.assertEqual(self.body("PUT", f"/groups/{gid}"), fixture("group-put")["request"]["body"])
        user = fixture("users-tree-create")["response"]["body"]["id"]
        self.server.route("group-members-add")
        self.idp.add_members(gid, [user])
        self.assertEqual(self.body("POST", f"/groups/{gid}/members/add"), fixture("group-members-add")["request"]["body"])
        self.server.route("group-members-list", f"/groups/{gid}/members")
        self.assertEqual(self.idp.member_ids(gid), {user})
        self.server.route("group-members-remove")
        self.idp.remove_members(gid, [user])
        self.assertEqual(self.body("POST", f"/groups/{gid}/members/remove"), fixture("group-members-remove")["request"]["body"])
        self.server.route("group-delete")
        self.idp.delete_group(gid)

    def test_deleting_a_missing_group_is_not_an_error(self):
        f = fixture("group-delete-missing")
        self.server.route("group-delete-missing")
        self.idp.delete_group(f["request"]["path"].rsplit("/", 1)[1])

    def test_duplicate_group_is_a_typed_error(self):
        self.server.route("groups-tree-create-duplicate", "/groups/tree/default")
        with self.assertRaises(IdpError) as caught:
            self.idp.create_group("team-spike", "x")
        self.assertEqual((caught.exception.status, caught.exception.code), (409, "GRP-1004"))

    def test_user_lookup(self):
        self.server.route("users-filter-username", "/users")
        self.assertEqual(self.idp.find_user("spike-dev@example.org"), fixture("users-tree-create")["response"]["body"]["id"])
        self.assertIsNone(self.idp.find_user("someone-else@example.org"))
        query = urllib.parse.parse_qs(
            urllib.parse.urlsplit("?" + "&".join(f"{k}={v}" for k, v in self.server.requests[-1]["query"].items())).query
        )
        self.assertEqual(query["filter"], ['username eq "someone-else@example.org"'])

    def test_user_creation(self):
        f = fixture("users-tree-create")
        self.server.route("users-tree-create", "/users/tree/default")
        attributes = dict(f["request"]["body"]["attributes"], password="generated-in-test")
        self.assertEqual(self.idp.create_user("openchoreo-user", attributes), f["response"]["body"]["id"])
        self.assertEqual(self.body("POST", "/users/tree/default")["type"], "openchoreo-user")


class Tokens(unittest.TestCase):
    def setUp(self):
        self.server = fakes.FakeIdp(secret="one")
        secret = tempfile.NamedTemporaryFile("w", delete=False)
        secret.write("one")
        secret.close()
        self.secret = secret.name
        self.now = [0.0]
        self.cfg = IdpConfig(base_url=self.server.url, client_secret_file=secret.name, timeout_seconds=1)
        self.idp = Idp(self.cfg, clock=lambda: self.now[0])

    def tearDown(self):
        self.server.close()
        os.unlink(self.secret)

    def test_token_cached_until_60_s_before_expiry(self):
        self.idp.list_groups()
        self.idp.list_groups()
        self.assertEqual(self.server.tokens, 1)
        self.now[0] = 3600 - 61
        self.idp.list_groups()
        self.assertEqual(self.server.tokens, 1)
        self.now[0] = 3600 - 59
        self.idp.list_groups()
        self.assertEqual(self.server.tokens, 2)

    def test_token_form_uses_client_secret_post(self):
        self.idp.list_groups()
        form = dict(urllib.parse.parse_qsl(self.server.requests[0]["raw"].decode()))
        self.assertEqual(form["scope"], "system")
        self.assertEqual(form["resource"], self.cfg.token_resource)
        self.assertEqual(form["client_id"], "openchoreo-system-app")
        self.assertNotIn("authorization", self.server.requests[0]["headers"])

    def test_refresh_on_401(self):
        self.idp.list_groups()
        self.server.reject_token.add("token-1")
        self.idp.list_groups()
        self.assertEqual(self.server.tokens, 2)

    def test_a_changed_secret_file_is_used_on_the_next_mint(self):
        self.idp.list_groups()
        self.server.secret = "two"
        with open(self.secret, "w") as f:
            f.write("two\n")
        self.server.reject_token.add("token-1")
        self.idp.list_groups()
        self.assertEqual(self.server.tokens, 2)

    def test_paging_at_100(self):
        for i in range(230):
            self.server.add_group(f"g{i:03d}", "")
        self.assertEqual(len(self.idp.list_groups()), 230)
        pages = [r["query"] for r in self.server.requests if r["path"] == "/groups/tree/default"]
        self.assertEqual([(q["offset"], q["limit"]) for q in pages], [("0", "100"), ("100", "100"), ("200", "100")])

    def test_incomplete_pages_do_not_prove_absence(self):
        first = {"totalResults": 2, "members": [{"id": "a", "type": "user"}]}
        for bad in (
            {"members": []},
            {"totalResults": 2, "members": []},
            {"totalResults": 3, "members": [{"id": "b", "type": "user"}]},
            {"totalResults": 2, "members": [{"id": "b", "type": "user"}], "startIndex": 1},
            first,
        ):
            with self.subTest(page=bad), mock.patch.object(self.idp, "_ok", side_effect=[first, bad]):
                with self.assertRaises(IdpUnavailable):
                    self.idp.group_members("g1")

    def test_unavailable_and_bad_secret(self):
        self.server.down = True
        with self.assertRaises(IdpUnavailable):
            self.idp.list_groups()
        self.server.down = False
        with open(self.secret, "w") as f:
            f.write("wrong")
        with self.assertRaises(IdpUnavailable):
            Idp(self.cfg).list_groups()
        with self.assertRaises(IdpUnavailable):
            Idp(IdpConfig(base_url="http://127.0.0.1:9", client_secret_file=self.secret, timeout_seconds=0.5)).list_groups()

    def test_group_members_are_users_only(self):
        gid = self.server.add_group("team-a", "", {"u1"})
        original = self.server.handle

        def mixed(req):
            if req["path"] == f"/groups/{gid}/members":
                return (
                    200,
                    {"totalResults": 2, "members": [{"id": "u1", "type": "user"}, {"id": "g9", "type": "group"}]},
                    "application/json",
                )
            return original(req)

        self.server.handle = mixed
        self.assertEqual({m["id"] for m in self.idp.group_members(gid)}, {"u1", "g9"})
        self.assertEqual(self.idp.member_ids(gid), {"u1"})
        self.assertIsInstance(Group("i", "n", "d", "o"), Group)


if __name__ == "__main__":
    unittest.main()
