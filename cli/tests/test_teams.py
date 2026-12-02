"""Teams from the checkout and the names derived from them (team-tenancy contract)."""

from pathlib import Path

import pytest
from conftest import REPO_ROOT
from fakes import FIXTURES

from osp import teams
from osp.errors import OspError


def test_names_for_the_payments_team() -> None:
    team, problems = teams.parse_team(FIXTURES / "platform" / "teams" / "payments.yaml", "teams/payments.yaml")
    assert problems == [] and team is not None
    assert teams.namespace(team.name) == "team-payments"
    assert teams.project(team.name) == "payments"
    assert teams.portal_owner(team.name) == "group:default/team-payments"
    assert teams.catalog_owner(team.name) == "group:default/payments"
    assert teams.codeowner_handles(team) == ["@u-ways"]
    assert (teams.PROJECT_TYPE, teams.PIPELINE, teams.topic("payments")) == ("team-project", "default", "team-payments")


def test_fixtures_are_copies_of_the_seeded_teams() -> None:
    for name in ("platform", "payments", "catalogue"):
        assert (FIXTURES / "platform" / "teams" / f"{name}.yaml").read_text() == (
            REPO_ROOT / "teams" / f"{name}.yaml"
        ).read_text()


def test_repository_teams_parse() -> None:
    known, diagnostics = teams.load_teams(REPO_ROOT)
    assert diagnostics == []
    assert [t.name for t in known] == ["catalogue", "payments", "platform"]


def test_reference_team_file_parses() -> None:
    reference = REPO_ROOT / "tests" / "team-tenancy" / "fixtures" / "valid" / "payments.yaml"
    team, problems = teams.parse_team(reference, "payments.yaml")
    assert problems == [] and team is not None and team.codeowners


def test_find_checkout_order(checkout: Path, tmp_path: Path) -> None:
    other = tmp_path / "other"
    (other / "teams").mkdir(parents=True)
    assert teams.find_checkout(str(other), {"OSP_PLATFORM_DIR": str(checkout)}, tmp_path) == other.resolve()
    assert teams.find_checkout(None, {"OSP_PLATFORM_DIR": str(checkout)}, tmp_path) == checkout.resolve()
    assert teams.find_checkout(None, {}, checkout / "docs") == checkout
    with pytest.raises(OspError, match="OSP_PLATFORM_DIR"):
        teams.find_checkout(None, {"OSP_PLATFORM_DIR": str(tmp_path / "missing")}, tmp_path)


def test_unreadable_and_odd_team_files(tmp_path: Path) -> None:
    (tmp_path / "teams").mkdir()
    (tmp_path / "teams" / "a.yaml").write_text("- a list\n")
    (tmp_path / "teams" / "b.yaml").write_text("name: [unclosed\n")
    (tmp_path / "teams" / "c.yaml").write_text("displayName: C\n")
    known, diagnostics = teams.load_teams(tmp_path)
    assert known == []
    assert [d.file for d in diagnostics] == ["teams/a.yaml", "teams/b.yaml", "teams/c.yaml"]
    with pytest.raises(OspError, match="team files are invalid"):
        teams.require_teams(tmp_path)


def test_topic_helpers() -> None:
    assert teams.team_from_topic("team-payments") == "payments"
    assert teams.team_from_topic("team-") is None and teams.team_from_topic("oss-platform-app") is None
    assert teams.team_from_namespace("team-catalogue") == "catalogue"
