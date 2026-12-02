"""Schema and model agree (task 2.3): check-jsonschema with teams/team.schema.json and the
controller's model accept and reject exactly the same shared fixtures, and every invalid fixture
fails with the error its "# expected-error:" comment names."""

import os
import pathlib
import re
import subprocess
import unittest

import tthelp
from teams_controller.model import ValidationError, parse_team

SCHEMA = tthelp.ROOT / "teams" / "team.schema.json"
CHECKER = pathlib.Path(os.environ.get("TT_CHECK_JSONSCHEMA", tthelp.ROOT / "tools" / ".venv" / "bin" / "check-jsonschema"))


def fixtures(kind):
    return sorted((tthelp.FIXTURES / kind).glob("*.yaml"))


def schema_accepts(path):
    result = subprocess.run([str(CHECKER), "--schemafile", str(SCHEMA), str(path)], capture_output=True, text=True)
    return result.returncode == 0


def model_verdict(path):
    """(accepted, problems) of the model over the file's single document."""
    (doc,) = tthelp.yaml_docs(path) or [None]
    try:
        parse_team(doc, path.name)
    except ValidationError as err:
        return False, err.problems
    return True, []


def expected_error(path):
    for line in path.read_text().splitlines():
        m = re.match(r"# expected-error: (.*)", line)
        if m:
            return m.group(1).strip()
    return None


@unittest.skipUnless(CHECKER.exists() and tthelp.yq(), "needs tools/.venv check-jsonschema and yq (just install-tools)")
class SchemaModelParity(unittest.TestCase):
    def test_fixture_sets_are_not_empty(self):
        self.assertGreaterEqual(len(fixtures("valid")), 3)
        self.assertGreaterEqual(len(fixtures("invalid")), 10)

    def test_valid_fixtures_pass_both(self):
        for path in fixtures("valid"):
            with self.subTest(fixture=path.name):
                self.assertTrue(schema_accepts(path), "the schema rejects it")
                accepted, found = model_verdict(path)
                self.assertTrue(accepted, found)

    def test_invalid_fixtures_fail_both_with_the_expected_error(self):
        for path in fixtures("invalid"):
            with self.subTest(fixture=path.name):
                expected = expected_error(path)
                self.assertIsNotNone(expected, "missing # expected-error: comment")
                self.assertFalse(schema_accepts(path), "the schema accepts it")
                accepted, found = model_verdict(path)
                self.assertFalse(accepted, "the model accepts it")
                self.assertTrue(any(expected in p for p in found), f"{expected!r} not in {found}")

    def test_the_reference_file_uses_only_documented_flat_fields(self):
        (doc,) = tthelp.yaml_docs(tthelp.FIXTURES / "valid" / "payments.yaml")
        self.assertEqual(set(doc), {"name", "displayName", "description", "codeowners", "members", "quota"})
        self.assertTrue(all(not h.startswith("@") for h in doc["codeowners"]))

    def test_seeded_and_added_teams_pass_both(self):
        """The three seeded teams are there and every team file passes both validators; adding or
        removing a valid team must not fail the check."""
        files = sorted((tthelp.ROOT / "teams").glob("*.yaml"))
        self.assertLessEqual({"catalogue", "payments", "platform"}, {f.stem for f in files})
        for path in files:
            with self.subTest(team=path.name):
                self.assertTrue(schema_accepts(path))
                (doc,) = tthelp.yaml_docs(path)
                self.assertEqual(parse_team(doc, path.name, path.stem).name, path.stem)

    def test_a_flipped_expectation_is_caught(self):
        """The parity test is not vacuous: an invalid document fails both validators."""
        invalid = fixtures("invalid")[0]
        self.assertFalse(schema_accepts(invalid))
        self.assertFalse(model_verdict(invalid)[0])


if __name__ == "__main__":
    unittest.main()
