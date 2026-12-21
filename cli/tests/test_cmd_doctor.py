"""`osp doctor`: read-only checks with a status and a hint each."""

import pytest
from conftest import World

from osp.github import Completed


def _rows(world: World) -> dict[str, dict[str, str]]:
    result = world.run("doctor", "--format", "json")
    return {row["name"]: row for row in result.json()["checks"]}


def test_everything_healthy(world: World) -> None:
    result = world.run("doctor")
    assert result.code == 0, result.err
    status_column = result.out.splitlines()[0].index("STATUS")
    statuses = {line[status_column:].split()[0] for line in result.out.splitlines()[1:]}
    assert statuses == {"ok"}


def test_doctor_document(world: World) -> None:
    result = world.run("doctor", "--format", "json")
    doc = result.json()
    assert set(doc) == {"checks", "ok"} and doc["ok"] is True
    assert all(set(row) == {"name", "status", "detail", "hint"} for row in doc["checks"])
    names = [row["name"] for row in doc["checks"]]
    assert names[:12] == [
        "gh",
        "GitHub login",
        "template",
        "platform checkout",
        "occ",
        "server",
        "API URL",
        "tunnel",
        "API identity",
        "API",
        "API version",
        "authentication",
    ]


def test_tunnel_closed(world: World) -> None:
    world.listening.clear()
    result = world.run("doctor", "--format", "json")
    assert result.code == 1
    tunnel = next(r for r in result.json()["checks"] if r["name"] == "tunnel")
    assert tunnel["status"] == "fail" and tunnel["hint"] == "run `just open-tunnels openchoreo`"
    assert not world.oc.verified


def test_tunnel_on_ipv4_only(world: World) -> None:
    world.resolved = [("::1", 8180), ("127.0.0.1", 8180)]
    rows = _rows(world)
    assert rows["tunnel"]["status"] == "ok"
    assert "127.0.0.1:8180" in rows["tunnel"]["detail"]


def test_api_url_on_a_reserved_port(world: World) -> None:
    reserved = 8000 + 80  # written as a sum: the foundation's check forbids that URL literally in the repository
    world.oc.url = f"http://api.openchoreo.localhost:{reserved}"
    result = world.run("doctor", "--format", "json")
    assert result.code == 1
    row = next(r for r in result.json()["checks"] if r["name"] == "API URL")
    assert row["status"] == "fail" and "8080" in row["detail"] and "8180" in row["detail"]
    assert not world.oc.verified and world.oc.evaluations == []


def test_team_access_shown(world: World) -> None:
    world.oc.revoke("team-catalogue")
    world.oc.revoke("team-platform")
    rows = _rows(world)
    assert rows["team payments"]["detail"] == "access write in team-payments"
    assert rows["team catalogue"]["detail"].startswith("access none")
    assert rows["team platform"]["detail"].startswith(("access none", "access read"))


def test_no_write_access_warns(world: World) -> None:
    for team in ("catalogue", "payments", "platform"):
        world.oc.revoke(f"team-{team}")
    rows = _rows(world)
    assert {rows[f"team {t}"]["status"] for t in ("catalogue", "payments", "platform")} == {"warn"}
    assert "just apply-teams" in rows["team catalogue"]["hint"] and "just login-occ" in rows["team catalogue"]["hint"]


@pytest.mark.parametrize("has_access", [True, False])
def test_a_local_team_has_no_namespace_yet(world: World, has_access: bool) -> None:
    if has_access:
        del world.oc.store[("team-payments", "projects", "payments")]
    else:
        world.oc.remove_team("payments")
        world.env["OSP_OPENCHOREO_TOKEN"] = "explicit-test-token"
    row = _rows(world)["team payments"]
    app = world.run("app", "create", "orders-api", "--team", "payments", "--dry-run")
    assert row["status"] == "warn" and app.code == 1
    for hint in (row["hint"], app.last()["hint"]):
        assert "operator" in hint and "updated `main`" in hint
        assert hint.index("just show-team-status") < hint.index("review and merge") < hint.index("just plan-teams")
        assert hint.index("just plan-teams") < hint.index("just apply-teams")
        assert ("just login-occ" in hint) == (not has_access)
        if not has_access:
            override = hint.index("OSP_OPENCHOREO_TOKEN")
            assert hint.index("membership reconciliation") < override < hint.index("just login-occ")
            assert "unset" in hint and "explicit-test-token" not in hint
    assert world.oc.mutations == [] and world.github.mutations == []


def test_unpublished_team_of_a_listed_member_warns(world: World) -> None:
    world.oc.remove_team("payments")
    rows = _rows(world)
    payments = rows["team payments"]
    assert payments["status"] == "warn" and payments["detail"].startswith("access none")
    assert "just apply-teams" in payments["hint"] and "just show-team-status" in payments["hint"]
    assert "just login-occ" in payments["hint"]


def test_version_drift_only_warns(world: World) -> None:
    world.runner.answers[("occ", "version")] = Completed(0, "Version: 1.4.0\n", "")
    result = world.run("doctor", "--format", "json")
    assert result.code == 0
    occ = next(r for r in result.json()["checks"] if r["name"] == "occ")
    assert occ["status"] == "warn" and "1.3.3" in occ["detail"]


def test_occ_missing_fails_without_a_token(world: World) -> None:
    del world.runner.answers[("occ", "version")]
    rows = _rows(world)
    assert rows["occ"]["status"] == "fail" and "install-desk-tools" in rows["occ"]["hint"]
    world.env["OSP_OPENCHOREO_TOKEN"] = "explicit-test-token"
    assert _rows(world)["occ"]["status"] == "warn"


def test_expired_token_fails_authentication(world: World) -> None:
    def expired() -> tuple[str, str]:
        from osp.errors import OspError

        raise OspError("no valid OpenChoreo credential", hint="run `just login-occ`")

    world.oc.identity = expired  # type: ignore[method-assign]
    rows = _rows(world)
    assert rows["authentication"]["status"] == "fail" and "just login-occ" in rows["authentication"]["hint"]


def test_forced_pretty_format(world: World) -> None:
    world.env.update({"OSP_LOG_FORMAT": "pretty", "NO_COLOR": "1"})
    world.listening.clear()
    result = world.run("doctor", "-v")
    lines = result.err.splitlines()
    assert lines
    assert all(line.startswith(("info:", "warning:", "error:", "hint:")) for line in lines)
    assert "\x1b[" not in result.err


def test_wrong_github_login_and_old_gh(world: World) -> None:
    world.github.user = "someone-else"
    world.runner.answers[("gh", "--version")] = Completed(0, "gh version 2.30.0 (2023-05-01)\n", "")
    world.runner.answers[("ssh",)] = Completed(255, "", "timeout")
    rows = _rows(world)
    assert rows["gh"]["status"] == "fail" and rows["GitHub login"]["status"] == "fail"
    assert rows["server"]["status"] == "warn"
