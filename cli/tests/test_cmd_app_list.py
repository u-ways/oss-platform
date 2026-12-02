"""`osp app list`: repositories by topic merged with osp-managed Components."""

from conftest import World


def test_registered_app(world: World) -> None:
    assert world.create_app().code == 0
    result = world.run("app", "list")
    assert result.code == 0, result.err
    header, row = result.out.splitlines()
    assert header.split() == ["APP", "TEAM", "NAMESPACE", "PROJECT", "REGISTERED", "DEPLOYED", "REPOSITORY"]
    assert row.split() == [
        "orders-api",
        "payments",
        "team-payments",
        "payments",
        "yes",
        "development",
        "https://github.com/u-ways/orders-api",
    ]


def test_half_created_app_is_visible(world: World) -> None:
    world.github.create_repo("orders-api", visibility="public", description="")
    world.github.set_topics("orders-api", ["oss-platform-app", "team-payments"])
    result = world.run("app", "list", "--format", "json")
    assert result.code == 0
    assert result.json()[0]["registered"] is False
    assert " no " in world.run("app", "list").out


def test_filter_by_team(world: World) -> None:
    assert world.create_app("orders-api", "payments").code == 0
    assert world.create_app("search-api", "catalogue").code == 0
    result = world.run("app", "list", "--team", "catalogue", "--format", "json")
    assert [row["app"] for row in result.json()] == ["search-api"]


def test_unreadable_namespace_is_a_warning(world: World) -> None:
    assert world.create_app("orders-api", "payments").code == 0
    assert world.create_app("search-api", "catalogue").code == 0
    world.oc.revoke("team-catalogue")
    result = world.run("app", "list", "--format", "json")
    assert result.code == 0
    rows = {row["app"]: row for row in result.json()}
    assert rows["orders-api"]["registered"] is True
    assert rows["search-api"]["registered"] is None
    warnings = [r for r in result.records() if r["level"] == "warning"]
    assert any("team-catalogue" in r["message"] for r in warnings)
    assert "unknown" in world.run("app", "list").out


def test_app_list_document(world: World) -> None:
    assert world.create_app().code == 0
    result = world.run("app", "list", "--format", "json")
    (row,) = result.json()
    assert set(row) == {
        "app",
        "team",
        "namespace",
        "project",
        "componentType",
        "repository",
        "registered",
        "environments",
    }
    assert row["environments"] == ["development"]
    assert row["componentType"] == "deployment/rollout-service"


def test_plain_table_when_piped(world: World) -> None:
    assert world.create_app().code == 0
    world.env["FORCE_COLOR"] = ""
    result = world.run("app", "list")
    assert "\x1b[" not in result.out
    assert result.out.splitlines()[0].startswith("APP")
    assert len(result.out.splitlines()) == 2


def test_unknown_filter_team(world: World) -> None:
    assert world.run("app", "list", "--team", "billing").code == 1
