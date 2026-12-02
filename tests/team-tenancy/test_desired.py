"""Desired objects (task 3.1): the golden files in golden/payments/ are the objects the controller
applies for the reference team payments. Regenerate them deliberately with TT_UPDATE_GOLDEN=1."""

import json
import os
import unittest

import tthelp
from teams_controller import desired

GOLDEN = tthelp.GOLDEN / "payments"
CFG = tthelp.CFG
TEAM = tthelp.PAYMENTS


def objects():
    out = {
        "namespace": desired.namespace(TEAM, CFG),
        "team-objects-quota": desired.objects_quota(TEAM, CFG),
        "pipeline": desired.pipeline(TEAM, CFG, tthelp.REFERENCE),
        "project": desired.project(TEAM, CFG),
        "access-binding": desired.access_binding(TEAM, CFG),
        "binding-production": desired.binding(TEAM, CFG, "payments", "production", "payments-production", "payments-6d675ddbf6"),
        "binding-unpinned": desired.binding(TEAM, CFG, "orders-api", "development", "orders-api-development", None),
        "group-description": desired.group_description(TEAM),
    }
    for env in desired.environments(TEAM, CFG, tthelp.REFERENCE):
        out[f"environment-{env['metadata']['name']}"] = env
    return out


class Golden(unittest.TestCase):
    def test_objects_match_the_golden_files(self):
        found = objects()
        if os.environ.get("TT_UPDATE_GOLDEN"):
            GOLDEN.mkdir(parents=True, exist_ok=True)
            for name, obj in found.items():
                (GOLDEN / f"{name}.json").write_text(json.dumps(obj, indent=2, sort_keys=True) + "\n")
        files = sorted(p.stem for p in GOLDEN.glob("*.json"))
        self.assertEqual(files, sorted(found))
        for name, obj in found.items():
            with self.subTest(object=name):
                self.assertEqual(json.loads((GOLDEN / f"{name}.json").read_text()), obj)


class Rules(unittest.TestCase):
    def test_derived_names(self):
        self.assertEqual(desired.namespace(TEAM, CFG)["metadata"]["name"], "team-payments")
        self.assertEqual(desired.project(TEAM, CFG)["metadata"]["annotations"]["backstage.io/owner"], "group:default/team-payments")
        carb = desired.access_binding(TEAM, CFG)
        self.assertEqual(carb["metadata"]["name"], "team-payments")
        self.assertEqual(carb["spec"]["entitlement"], {"claim": "groups", "value": "team-payments"})

    def test_environments_mirror_the_reference_in_pipeline_order(self):
        envs = desired.environments(TEAM, CFG, tthelp.REFERENCE)
        self.assertEqual([e["metadata"]["name"] for e in envs], ["development", "staging", "production"])
        self.assertEqual(envs[2]["spec"], tthelp.REFERENCE.environments[2]["spec"])
        self.assertIsNot(envs[2]["spec"], tthelp.REFERENCE.environments[2]["spec"])

    def test_pipeline_environments_in_order_of_first_appearance(self):
        pipe = {
            "spec": {
                "promotionPaths": [
                    {"sourceEnvironmentRef": {"name": "dev"}, "targetEnvironmentRefs": [{"name": "qa"}, {"name": "perf"}]},
                    {"sourceEnvironmentRef": {"name": "qa"}, "targetEnvironmentRefs": [{"name": "prod"}]},
                ]
            }
        }
        self.assertEqual(desired.pipeline_environments(pipe), ["dev", "qa", "perf", "prod"])

    def test_binding_carries_the_per_cell_quota_and_pin(self):
        b = desired.binding(TEAM, CFG, "payments", "staging", "payments-staging", "rel-2")
        self.assertEqual(b["spec"]["environmentConfigs"], {"team": "payments", "cpu": "4", "memory": "8Gi", "pods": 40})
        self.assertEqual(b["spec"]["projectRelease"], "rel-2")
        self.assertNotIn("projectRelease", desired.binding(TEAM, CFG, "payments", "staging", "payments-staging", None)["spec"])


if __name__ == "__main__":
    unittest.main()
