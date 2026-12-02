"""The published snapshot's checks (task 3.3): each "Hard stop on an unusable source" problem, in
the D6 order, with the first reported when several coexist."""

import json
import unittest

import tthelp
from teams_controller import APPROVAL_ANNOTATION, SOURCE_HASH_ANNOTATION
from teams_controller.config import Config
from teams_controller.model import render_snapshot, sha256
from teams_controller.source import Snapshot, SourceProblem, from_text, read

CFG = tthelp.CFG


def cm(text, digest=None, **annotations):
    meta = {"annotations": {SOURCE_HASH_ANNOTATION: sha256(text) if digest is None else digest, **annotations}}
    return {"metadata": meta, "data": {"teams.json": text}}


class Source(unittest.TestCase):
    def reason(self, config_map):
        result = read(config_map, CFG)
        self.assertIsInstance(result, SourceProblem)
        return result.reason

    def test_missing_config_map(self):
        self.assertEqual(self.reason(None), "source-unavailable")

    def test_missing_key(self):
        self.assertEqual(self.reason({"metadata": {}, "data": {"other": "{}"}}), "source-unavailable")

    def test_not_json(self):
        self.assertEqual(self.reason(cm("{nope")), "source-unreadable")

    def test_hash_mismatch(self):
        text, _ = render_snapshot([tthelp.PAYMENTS])
        self.assertEqual(self.reason(cm(text, digest="0" * 64)), "source-hash-mismatch")
        self.assertEqual(self.reason(cm(text, digest="")), "source-hash-mismatch")

    def test_invalid_team_is_named(self):
        text = json.dumps({"schemaVersion": 1, "teams": [{"name": "payments", "displayName": "P", "codeowners": ["@x"]}]})
        result = read(cm(text), CFG)
        self.assertEqual(result.reason, "source-invalid")
        self.assertIn("team payments: codeowners", result.detail)

    def test_empty(self):
        self.assertEqual(self.reason(cm('{"schemaVersion":1,"teams":[]}')), "source-empty")

    def test_empty_allowed_only_by_configuration(self):
        result = read(cm('{"schemaVersion":1,"teams":[]}'), Config(allow_empty_source=True))
        self.assertIsInstance(result, Snapshot)

    def test_first_problem_in_order_wins(self):
        # not JSON and a wrong hash: unreadable comes first
        self.assertEqual(self.reason(cm("{nope", digest="0" * 64)), "source-unreadable")
        # a wrong hash and an empty, invalid snapshot: the hash comes first
        self.assertEqual(self.reason(cm('{"schemaVersion":2,"teams":[]}', digest="0" * 64)), "source-hash-mismatch")
        # invalid and empty: invalid comes first
        self.assertEqual(self.reason(cm('{"schemaVersion":2,"teams":[]}')), "source-invalid")

    def test_usable_snapshot_and_approval(self):
        text, digest = render_snapshot([tthelp.PAYMENTS, tthelp.CATALOGUE])
        result = read(cm(text, **{APPROVAL_ANNOTATION: digest}), CFG)
        self.assertIsInstance(result, Snapshot)
        self.assertEqual([t.name for t in result.teams], ["catalogue", "payments"])
        self.assertEqual((result.hash, result.approval), (digest, digest))

    def test_from_text_hashes_the_text(self):
        text, digest = render_snapshot([tthelp.PAYMENTS])
        self.assertEqual(from_text(text, CFG).hash, digest)


if __name__ == "__main__":
    unittest.main()
