"""The document checks of check-capstone (tasks 3.6, 5.4, 7.4, 7.6 and 8.1): demo script,
retrospective, operator guide and the masterplan's structure and stamp, on fixture documents."""

from __future__ import annotations

import pathlib
import tempfile
import unittest

import caphelp  # noqa: F401  (puts scripts/capstone-demo on sys.path)
import caplib
import docs_checks

SCRIPT_ROWS = [
    ("overview", 30, "—"),
    ("verify", 30, "report"),
    ("denials", 55, "evidence"),
    ("falco", 45, "just show-alerts"),
    ("teams", 45, "evidence"),
    ("golden-path", 60, "evidence"),
    ("canary", 60, "get-rollout"),
    ("promote", 65, "x"),
    ("abort", 50, "x"),
    ("auto-abort", 130, "evidence"),
    ("wrap-up", 30, "—"),
]


def script(rows: list[tuple[str, int, str]]) -> str:
    lines = ["| Step | Budget (s) | Command | Show | Fallback |", "| --- | --- | --- | --- | --- |"]
    lines += [f"| `{s}` | {b} | `just run-demo {s}` | what | {f} |" for s, b, f in rows]
    return "\n".join(lines) + "\n"


class DemoScriptTest(unittest.TestCase):
    def check(self, rows: list[tuple[str, int, str]]) -> tuple[str, str]:
        with tempfile.TemporaryDirectory() as tmp:
            path = pathlib.Path(tmp, "demo-script.md")
            path.write_text(script(rows), encoding="utf-8")
            return caphelp.call(lambda: docs_checks.demo_script_consistent(path))

    def test_committed_script(self) -> None:
        self.assertEqual(caphelp.call(docs_checks.demo_script_consistent)[0], "pass")

    def test_valid_rows(self) -> None:
        self.assertEqual(self.check(SCRIPT_ROWS), ("pass", "11 steps, 600 s"))

    def test_renamed_step(self) -> None:
        rows = [("canary-split", 60, "x") if r[0] == "canary" else r for r in SCRIPT_ROWS]
        status, detail = self.check(rows)
        self.assertEqual(status, "fail")
        self.assertIn("step canary-split is not listed by just run-demo", detail)

    def test_live_step_without_fallback(self) -> None:
        rows = [("abort", 50, "—") if r[0] == "abort" else r for r in SCRIPT_ROWS]
        self.assertIn("live step abort has no fallback", self.check(rows)[1])

    def test_over_budget(self) -> None:
        rows = [("auto-abort", 131, "x") if r[0] == "auto-abort" else r for r in SCRIPT_ROWS]
        self.assertIn("601 s, more than 600 s", self.check(rows)[1])


RETRO = """# Retrospective

## Went well

- **Guardrails hold.** Zero violations: `policy-guardrails.audit-clean`.
- **Canaries abort.** See [the analysis](../platform/x.yaml).

## Would change

- **Scanner feed.** See [ADR 016](adr/016-x.md),
  continued on a second line.

## Next steps

- GitOps for applications.
- Admission data from scanner output.
- The OpenChoreo build plane.

## Capstone questions

### Q1. One
Answer.
### Q2. Two
Answer.
### Q3. Three
Answer.
### Q4. Four
Answer.
### Q5. Five
Answer.
### Q6. Six
Answer.

## Known limitations

- Some.
"""


class RetrospectiveTest(unittest.TestCase):
    def check(self, text: str) -> tuple[str, str]:
        with tempfile.TemporaryDirectory() as tmp:
            path = pathlib.Path(tmp, "retrospective.md")
            path.write_text(text, encoding="utf-8")
            return caphelp.call(lambda: docs_checks.retrospective_evidence(path, {"policy-guardrails.audit-clean"}))

    def test_committed_retrospective(self) -> None:
        self.assertEqual(caphelp.call(docs_checks.retrospective_evidence)[0], "pass")

    def test_fixture_passes(self) -> None:
        self.assertEqual(self.check(RETRO)[0], "pass")

    def test_bullet_without_a_link(self) -> None:
        status, detail = self.check(
            RETRO.replace("- **Canaries abort.** See [the analysis](../platform/x.yaml).", "- **Canaries abort.** Trust us.")
        )
        self.assertEqual(status, "fail")
        self.assertIn("Went well bullet without a link", detail)

    def test_unknown_check_id_is_not_evidence(self) -> None:
        status, _ = self.check(RETRO.replace("`policy-guardrails.audit-clean`", "`policy-guardrails.audit-cleanish`"))
        self.assertEqual(status, "fail")

    def test_missing_next_step_and_question(self) -> None:
        status, detail = self.check(RETRO.replace("- GitOps for applications.\n", "").replace("### Q4. Four\nAnswer.\n", ""))
        self.assertEqual(status, "fail")
        self.assertIn("next step missing: GitOps", detail)
        self.assertIn("discussion question Q4", detail)


class OperatorGuideTest(unittest.TestCase):
    def test_committed_guide_names_every_check(self) -> None:
        self.assertEqual(caphelp.call(docs_checks.operator_guide_complete)[0], "pass")

    def test_a_missing_drill_step_is_named(self) -> None:
        text = docs_checks.OPERATOR_GUIDE.read_text(encoding="utf-8").replace("`drill.split-measured`", "the split")
        with tempfile.TemporaryDirectory() as tmp:
            path = pathlib.Path(tmp, "guide.md")
            path.write_text(text, encoding="utf-8")
            status, detail = caphelp.call(lambda: docs_checks.operator_guide_complete(path))
        self.assertEqual(status, "fail")
        self.assertIn("drill.split-measured", detail)


DIAGRAM = """<mxfile><diagram id="page-1" name="1 Golden path"><mxGraphModel><root>
<mxCell id="0"/><mxCell id="1" parent="0"/>
<mxCell id="a" value="osp-smoke-api &lt;b&gt;team payments&lt;/b&gt;" parent="1" vertex="1"/>
<mxCell id="b" value="b" parent="1" vertex="1"/>
<mxCell id="e" edge="1" source="a" target="{target}" parent="1"/>
</root></mxGraphModel></diagram>
<diagram id="platform-planes" name="2 Platform by plane"><mxGraphModel><root><mxCell id="0"/><mxCell id="1" parent="0"/>
<mxCell id="v" value="Argo Rollouts v1.10.2" parent="1" vertex="1"/></root></mxGraphModel></diagram>
<diagram id="build-roadmap" name="3 Build roadmap"><mxGraphModel><root><mxCell id="0"/><mxCell id="1" parent="0"/>
<mxCell id="{dup}" value="add-capstone-demo" parent="1" vertex="1"/>
<mxCell id="c2" value="x" parent="1" vertex="1"/></root></mxGraphModel></diagram>
<diagram id="capstone-proof" name="4 Capstone proof"><mxGraphModel><root><mxCell id="0"/><mxCell id="1" parent="0"/>
<mxCell id="l" value="capstone · drill" parent="1" vertex="1"/></root></mxGraphModel></diagram></mxfile>
"""
EXPECTED = {
    "page-1": ["osp-smoke-api", "team payments"],
    "platform-planes": ["1.10.2"],
    "build-roadmap": ["add-capstone-demo"],
    "capstone-proof": ["capstone", "drill"],
}


class MasterplanTest(unittest.TestCase):
    def setUp(self) -> None:
        self.tmp = tempfile.TemporaryDirectory()
        self.dir = pathlib.Path(self.tmp.name)
        self.diagram = self.dir / "masterplan.drawio"
        self.stamp = self.dir / "masterplan.drawio.sha256"

    def tearDown(self) -> None:
        self.tmp.cleanup()

    def write(
        self, target: str = "b", dup: str = "c1", images: tuple[bytes, ...] = (b"1", b"2", b"3", b"4"), stamp: bool = True
    ) -> list[str]:
        self.diagram.write_text(DIAGRAM.replace("{target}", target).replace("{dup}", dup), encoding="utf-8")
        names = ["1-golden-path", "2-platform-by-plane", "3-build-roadmap", "4-capstone-proof"]
        for name, data in zip(names, images, strict=False):
            (self.dir / f"masterplan-{name}.png").write_bytes(data)
        if stamp:
            self.stamp.write_text(docs_checks.stamp_text(self.diagram), encoding="utf-8")
        return docs_checks.masterplan_problems(self.diagram, self.stamp, EXPECTED)

    def test_valid(self) -> None:
        self.assertEqual(self.write(), [])

    def test_committed_masterplan(self) -> None:
        self.assertEqual(caphelp.call(docs_checks.masterplan_current)[0], "pass")

    def test_edit_without_export_names_the_recipe(self) -> None:
        self.write()
        self.diagram.write_text(self.diagram.read_text(encoding="utf-8").replace("x", "y"), encoding="utf-8")
        problems = docs_checks.masterplan_problems(self.diagram, self.stamp, EXPECTED)
        self.assertTrue(any("run just export-diagrams" in p for p in problems), problems)

    def test_dangling_edge(self) -> None:
        self.assertIn("page page-1: edge e names missing target zz", self.write(target="zz"))

    def test_duplicate_cell(self) -> None:
        self.assertIn("page build-roadmap: duplicate cell ids 1", self.write(dup="1"))

    def test_identical_images_and_a_missing_one(self) -> None:
        problems = self.write(images=(b"1", b"1", b"3", b"4"))
        self.assertTrue(any("identical" in p for p in problems), problems)
        (self.dir / "masterplan-4-capstone-proof.png").unlink()
        problems = docs_checks.masterplan_problems(self.diagram, self.stamp, EXPECTED)
        self.assertTrue(any("images missing" in p for p in problems), problems)

    def test_missing_label_names_the_page(self) -> None:
        self.write()
        expected = dict(EXPECTED, **{"platform-planes": ["1.10.3"]})
        self.assertIn("page platform-planes lacks 1.10.3", docs_checks.masterplan_problems(self.diagram, self.stamp, expected))

    def test_not_xml(self) -> None:
        self.diagram.write_text("<mxfile>", encoding="utf-8")
        self.assertIn("not well-formed", docs_checks.masterplan_problems(self.diagram, self.stamp, EXPECTED)[0])

    def test_change_ids_come_from_openspec(self) -> None:
        ids = docs_checks.change_ids()
        self.assertIn("add-capstone-demo", ids)
        self.assertIn("bootstrap-repository", ids)


class AdrTest(unittest.TestCase):
    def test_adr_present(self) -> None:
        status, detail = caphelp.call(docs_checks.adr_present)
        self.assertEqual(status, "pass", detail)
        self.assertTrue(detail.endswith("-prove-the-platform-with-verify-and-prove.md"))


class LayerTest(unittest.TestCase):
    def test_docs_layer_ids_match_the_registry(self) -> None:
        import registry

        names = [name for name, _ in docs_checks.layer_checks()]
        self.assertEqual(tuple(names), registry.load().get("docs").checks)
        self.assertIsInstance(caplib.ROOT, pathlib.Path)


if __name__ == "__main__":
    unittest.main()
