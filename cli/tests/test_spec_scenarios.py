"""Every scenario of the osp-cli specification has a test named after it."""

import re
from pathlib import Path

from conftest import REPO_ROOT

TESTS = Path(__file__).parent
SPECS = [
    REPO_ROOT / "openspec" / "specs" / "osp-cli" / "spec.md",
    REPO_ROOT / "openspec" / "changes" / "add-osp-cli" / "specs" / "osp-cli" / "spec.md",
]


def spec_text() -> str:
    for path in SPECS:
        if path.is_file():
            return path.read_text()
    raise AssertionError("no osp-cli specification found")


def test_name(scenario: str) -> str:
    """`Resume after bootstrap with the template's default owner` -> test_resume_after_..._templates_default_owner."""
    words = re.sub(r"[^a-z0-9]+", "_", scenario.lower().replace("'", "")).strip("_")
    return f"test_{words}"


test_name.__test__ = False  # type: ignore[attr-defined]


def missing(spec: str, sources: str) -> list[str]:
    names = [test_name(m) for m in re.findall(r"^#### Scenario: (.+)$", spec, re.MULTILINE)]
    defined = set(re.findall(r"^def (test_[a-z0-9_]+)\(", sources, re.MULTILINE))
    return [name for name in names if name not in defined]


def test_spec_scenarios_have_tests() -> None:
    sources = "\n".join(p.read_text() for p in sorted(TESTS.glob("test_*.py")))
    assert re.findall(r"^#### Scenario: ", spec_text(), re.MULTILINE)
    assert missing(spec_text(), sources) == []


def test_a_new_scenario_without_a_test_is_reported() -> None:
    spec = spec_text() + "\n#### Scenario: A brand new behaviour\n"
    sources = "\n".join(p.read_text() for p in sorted(TESTS.glob("test_*.py")))
    assert missing(spec, sources) == ["test_a_brand_new_behaviour"]
    assert test_name("Resume after bootstrap with the template's default owner") == (
        "test_resume_after_bootstrap_with_the_templates_default_owner"
    )
