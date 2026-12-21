"""The proof catalogue, its rubric and the generated capstone map (tasks 6.3 and 6.4)."""

from __future__ import annotations

import copy
import pathlib
import tempfile
import tomllib
import unittest
from typing import Any

import caphelp
import catalogue
import registry
from caplib import Row

DATA: dict[str, Any] = tomllib.loads((caphelp.ROOT / "verify" / "catalogue.toml").read_text(encoding="utf-8"))
REGISTRY = registry.load()
RECIPES = ["verify", "prove-capstone", "drill-capstone", "run-demo"]


def without(item_id: str) -> catalogue.Catalogue:
    data = copy.deepcopy(DATA)
    data["item"] = [i for i in data["item"] if i["id"] != item_id]
    return catalogue.parse(data)


def changed(item_id: str, **changes: Any) -> catalogue.Catalogue:
    data = copy.deepcopy(DATA)
    for item in data["item"]:
        if item["id"] == item_id:
            item.update(changes)
    return catalogue.parse(data)


class ValidateTest(unittest.TestCase):
    def test_committed_catalogue_is_valid(self) -> None:
        cat = catalogue.load()
        self.assertEqual(catalogue.validate(cat, REGISTRY, []), [])
        for required in catalogue.REQUIRED_IDS:
            cat.get(required)

    def test_missing_seeded_and_module_ids(self) -> None:
        self.assertIn("missing required id M8-3", catalogue.validate(without("M8-3"), REGISTRY, []))
        self.assertIn("missing required id MOD-M6", catalogue.validate(without("MOD-M6"), REGISTRY, []))

    def test_selected_verify_layers_replay_the_required_team_evidence(self) -> None:
        for item in catalogue.load().items:
            if item.recipe.startswith("just verify ") and any(
                check.startswith(("team-lifecycle.", "evidence.teams-")) for check in item.checks
            ):
                self.assertIn("evidence", item.recipe.split()[2:], item.id)

    def test_check_removed_from_the_registry(self) -> None:
        problems = catalogue.validate(changed("M8-4", checks=["policy-guardrails.deny-rollout-sans-strategy"]), REGISTRY, [])
        self.assertIn("M8-4: check policy-guardrails.deny-rollout-sans-strategy is not declared in verify/layers.toml", problems)

    def test_missing_path_and_recipe(self) -> None:
        problems = catalogue.validate(changed("GRD-1", code=["policies/nope/"], recipe="just verify-nothing"), REGISTRY, RECIPES)
        self.assertIn("GRD-1: code path policies/nope/ does not exist", problems)
        self.assertIn("GRD-1: recipe verify-nothing is not in the justfile", problems)

    def test_rubric_totals(self) -> None:
        problems = catalogue.validate(changed("RUB-T5", points=6), REGISTRY, [])
        self.assertIn("rubric technical totals 51 points, want 50", problems)


class RubricTest(unittest.TestCase):
    def setUp(self) -> None:
        self.cat = catalogue.load()

    def line(self, rows: list[Row], item_id: str) -> catalogue.RubricLine:
        return next(line for line in catalogue.rubric(self.cat, REGISTRY, rows) if line.id == item_id)

    def rows_for(self, item_id: str, status: str = "pass", detail: str = "") -> list[Row]:
        item = self.cat.get(item_id)
        checks = [c for ref in item.checks for c in catalogue.expand(ref, REGISTRY)]
        return [Row(c.split(".", 1)[0], c, status, 0.0, detail) for c in checks]

    def test_pass_fail_and_not_proven(self) -> None:
        rows = self.rows_for("RUB-T2")
        self.assertEqual(self.line(rows, "RUB-T2").status, "PASS")
        rows[0].status = "fail"
        self.assertEqual(self.line(rows, "RUB-T2").status, "FAIL")
        rows[0].status = "skip"
        self.assertEqual(self.line(rows, "RUB-T2").status, "NOT PROVEN")
        self.assertEqual(self.line([], "RUB-T2").status, "NOT PROVEN")

    def test_end_to_end_without_proof_names_prove_capstone(self) -> None:
        line = self.line([], "RUB-I1")
        self.assertEqual((line.status, line.note), ("NOT PROVEN", "(run just prove-capstone)"))

    def test_end_to_end_with_a_recent_proof(self) -> None:
        line = self.line(self.rows_for("RUB-I1", detail="proof 2026-12-05 1a2b3c4: ok"), "RUB-I1")
        self.assertEqual((line.status, line.note), ("PASS", "(proof 2026-12-05 1a2b3c4)"))

    def test_presenter_judged_lines_are_manual(self) -> None:
        line = self.line(self.rows_for("RUB-U1"), "RUB-U1")
        self.assertEqual(line.status, "MANUAL")
        self.assertIn("docs.matrix-current PASS", line.note)
        self.assertEqual(self.line([], "RUB-U2").status, "MANUAL")


class MatrixTest(unittest.TestCase):
    def test_render_keeps_the_columns_check_docs_reads(self) -> None:
        text = catalogue.render_matrix(catalogue.load())
        self.assertIn("| ID | Capstone item | Source | Delivered by |", text)
        self.assertNotIn("Status", text)
        self.assertIn("| M8-3 |", text)

    def test_hand_edited_map_is_drift(self) -> None:
        cat = catalogue.load()
        with tempfile.TemporaryDirectory() as tmp:
            doc = pathlib.Path(tmp, "capstone.md")
            doc.write_text("# Map\n\n" + catalogue.render_matrix(cat) + "\n", encoding="utf-8")
            self.assertIsNone(catalogue.matrix_drift(cat, doc))
            doc.write_text(doc.read_text(encoding="utf-8").replace("| M8-3 |", "| M8-3 | edited by hand |"), encoding="utf-8")
            self.assertIn("run just render-capstone", catalogue.matrix_drift(cat, doc) or "")
            doc.write_text("# no markers\n", encoding="utf-8")
            self.assertIn("BEGIN GENERATED", catalogue.matrix_drift(cat, doc) or "")


if __name__ == "__main__":
    unittest.main()
