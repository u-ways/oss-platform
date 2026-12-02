"""`osp team list`."""

import json

from conftest import World


def test_three_teams_listed(world: World) -> None:
    result = world.run("team", "list")
    assert result.code == 0
    rows = [line.split() for line in result.out.splitlines()[1:]]
    assert [r[0] for r in rows] == ["catalogue", "payments", "platform"]
    assert [r[2] for r in rows] == ["team-catalogue", "team-payments", "team-platform"]
    assert all(r[-1] == "@u-ways" for r in rows)


def test_json_output_parses(world: World) -> None:
    result = world.run("team", "list", "--format", "json", "-v")
    teams = json.loads(result.out)
    assert len(teams) == 3
    assert all(set(t) == {"name", "displayName", "namespace", "project", "codeowners"} for t in teams)
    assert not any("team-catalogue" in line or "Catalogue" in line for line in result.err.splitlines())


def test_json_log_lines_when_not_a_terminal(world: World) -> None:
    result = world.run("team", "list", "-v")
    records = result.records()
    assert records
    assert all({"level", "event", "run_id"} <= set(r) for r in records)
    assert len({r["run_id"] for r in records}) == 1
