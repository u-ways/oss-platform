"""The team model (tasks 2.2 and 2.3): the scenarios of "One file per team" and "Team field rules",
canonical JSON, and hash stability under key and member reordering."""

import json
import re
import unittest

import tthelp
from teams_controller import model
from teams_controller.model import ValidationError, parse_files, parse_snapshot, parse_team, render_snapshot

BASE = {"name": "payments", "displayName": "Payments", "codeowners": ["u-ways"]}


def problems(doc, file="payments.yaml", expected="payments"):
    with unittest.TestCase().assertRaises(ValidationError) as caught:
        parse_team(doc, file, expected)
    return "\n".join(caught.exception.problems)


class OneFilePerTeam(unittest.TestCase):
    def test_complete_file_is_accepted(self):
        doc = dict(
            BASE,
            members=["a@example.org", "b@example.org"],
            quota={"cpu": "4", "memory": "8Gi", "pods": 40, "projects": 10, "components": 20},
        )
        team = parse_team(doc, "payments.yaml", "payments")
        self.assertEqual(team.quota, model.Quota("4", "8Gi", 40, 10, 20))
        self.assertEqual(team.members, ("a@example.org", "b@example.org"))

    def test_minimal_file_gets_default_quota(self):
        team = parse_team(dict(BASE), "payments.yaml", "payments")
        self.assertEqual(team.quota.to_dict(), {"cpu": "8", "memory": "16Gi", "pods": 60, "projects": 10, "components": 20})
        self.assertEqual(team.description, "")
        self.assertEqual(team.members, ())

    def test_name_must_match_file(self):
        text = problems(dict(BASE, name="billing"))
        self.assertIn("payments.yaml: name:", text)
        self.assertIn("expected payments", text)

    def test_unknown_field_is_named(self):
        self.assertIn("owner: unknown field", problems(dict(BASE, owner="someone")))

    def test_duplicate_name_across_files(self):
        entries = [
            {"file": "payments.yaml", "document": dict(BASE)},
            {"file": "teams/payments.yaml", "document": dict(BASE)},
        ]
        with self.assertRaises(ValidationError) as caught:
            parse_files(entries)
        self.assertIn("already declared by payments.yaml", "\n".join(caught.exception.problems))

    def test_yml_extension_is_refused(self):
        with self.assertRaises(ValidationError) as caught:
            parse_files([{"file": "billing.yml", "document": dict(BASE, name="billing")}])
        self.assertIn("team files must end in .yaml", caught.exception.problems[0])

    def test_empty_set_is_valid(self):
        self.assertEqual(parse_files([]), [])

    def test_every_problem_is_reported(self):
        text = problems({"name": "Bad_Name", "codeowners": ["@x"], "quota": {"pods": 0}, "extra": 1})
        for expected in ("name:", "displayName:", "codeowners:", "quota.pods:", "extra: unknown field"):
            self.assertIn(expected, text)


class TeamFieldRules(unittest.TestCase):
    def test_invalid_names_quote_the_rule(self):
        for name in ("Payments_Team", "a", "pay--ments", "payments-", "1payments", "a" * 25):
            with self.subTest(name=name):
                self.assertIn(model.NAME_RULE, problems(dict(BASE, name=name), None, None))

    def test_name_boundaries(self):
        for name in ("ab", "a" * 24, "a1-b2-c3"):
            with self.subTest(name=name):
                self.assertEqual(parse_team(dict(BASE, name=name)).name, name)

    def test_duplicate_member_is_named(self):
        self.assertIn("members: dev@example.org is listed twice", problems(dict(BASE, members=["dev@example.org", "dev@example.org"])))

    def test_codeowners_rules(self):
        cases = {
            "missing": {k: v for k, v in BASE.items() if k != "codeowners"},
            "bad": dict(BASE, codeowners=["-bad-handle-"]),
            "at": dict(BASE, codeowners=["@u-ways"]),
            "empty": dict(BASE, codeowners=[]),
            "eleven": dict(BASE, codeowners=[f"u{i}" for i in range(11)]),
        }
        for label, doc in cases.items():
            with self.subTest(label=label):
                text = problems(doc)
                self.assertIn("codeowners:", text)
                self.assertIn("GitHub handle", text)

    def test_handle_edge_cases(self):
        for handle in ("a", "a-b", "A1", "x" * 39):
            with self.subTest(handle=handle):
                parse_team(dict(BASE, codeowners=[handle]))
        for handle in ("a--b", "x" * 40, "a_b", "-a"):
            with self.subTest(handle=handle):
                self.assertIn("GitHub handle", problems(dict(BASE, codeowners=[handle])))

    def test_invalid_quota_names_field_and_rule(self):
        cases = {
            "memory": ({"memory": "8GB"}, "quota.memory", "whole Mi or Gi"),
            "pods": ({"pods": 0}, "quota.pods", "from 1 to 200"),
            "projects": ({"projects": 51}, "quota.projects", "from 1 to 50"),
            "components": ({"components": 101}, "quota.components", "from 1 to 100"),
            "cpu-number": ({"cpu": 4}, "quota.cpu", "cores"),
            "cpu-text": ({"cpu": "four"}, "quota.cpu", "millicores"),
            "bool": ({"pods": True}, "quota.pods", "whole number"),
        }
        for label, (quota, where, rule) in cases.items():
            with self.subTest(label=label):
                text = problems(dict(BASE, quota=quota))
                self.assertIn(where, text)
                self.assertIn(rule, text)

    def test_valid_quota_formats(self):
        for cpu in ("2", "0.5", "500m", "16"):
            parse_team(dict(BASE, quota={"cpu": cpu}))
        for memory in ("512Mi", "8Gi"):
            parse_team(dict(BASE, quota={"memory": memory}))
        self.assertEqual(parse_team(dict(BASE, quota={"pods": 40.0})).quota.pods, 40)

    def test_display_name_and_description_lengths(self):
        self.assertIn("displayName", problems(dict(BASE, displayName="")))
        self.assertIn("displayName", problems(dict(BASE, displayName="x" * 65)))
        self.assertIn("description", problems(dict(BASE, description="x" * 257)))
        parse_team(dict(BASE, displayName="x" * 64, description="x" * 256))


class CanonicalSnapshot(unittest.TestCase):
    def test_canonical_form(self):
        text, digest = render_snapshot([tthelp.PAYMENTS])
        self.assertEqual(
            text,
            '{"schemaVersion":1,"teams":[{"codeowners":["u-ways"],"description":"Card payments and refunds.",'
            '"displayName":"Payments","members":["payments-dev@example.org"],"name":"payments",'
            '"quota":{"components":20,"cpu":"4","memory":"8Gi","pods":40,"projects":10}}]}',
        )
        self.assertRegex(digest, r"^[0-9a-f]{64}$")
        self.assertEqual(digest, model.sha256(text))

    def test_hash_is_stable_under_reordering(self):
        a = dict(BASE, members=["b@example.org", "a@example.org"], quota={"pods": 40, "cpu": "4"})
        b = {
            "quota": {"cpu": "4", "pods": 40},
            "members": ["a@example.org", "b@example.org"],
            "codeowners": ["u-ways"],
            "displayName": "Payments",
            "name": "payments",
        }
        other = dict(BASE, name="catalogue", displayName="Catalogue")
        first = render_snapshot(parse_files([{"file": "payments.yaml", "document": a}, {"file": "catalogue.yaml", "document": other}]))
        second = render_snapshot(parse_files([{"file": "catalogue.yaml", "document": other}, {"file": "payments.yaml", "document": b}]))
        self.assertEqual(first, second)

    def test_a_changed_field_changes_the_hash(self):
        _, one = render_snapshot([parse_team(dict(BASE))])
        _, two = render_snapshot([parse_team(dict(BASE, quota={"cpu": "2"}))])
        self.assertNotEqual(one, two)

    def test_snapshot_round_trip(self):
        text, _ = render_snapshot([tthelp.PAYMENTS, tthelp.CATALOGUE])
        self.assertEqual(parse_snapshot(json.loads(text)), [tthelp.CATALOGUE, tthelp.PAYMENTS])

    def test_snapshot_names_the_invalid_team(self):
        doc = {"schemaVersion": 1, "teams": [dict(BASE, quota={"cpu": "lots"})]}
        with self.assertRaises(ValidationError) as caught:
            parse_snapshot(doc)
        self.assertTrue(re.match(r"team payments: quota\.cpu", caught.exception.problems[0]))

    def test_snapshot_shape(self):
        for doc in ([], {"schemaVersion": 2, "teams": []}, {"schemaVersion": 1}, {"schemaVersion": 1, "teams": [], "x": 1}):
            with self.subTest(doc=doc), self.assertRaises(ValidationError):
                parse_snapshot(doc)


if __name__ == "__main__":
    unittest.main()
