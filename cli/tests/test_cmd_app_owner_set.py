"""`osp app owner set`: transfers as moves between team namespaces."""

from conftest import World


def _created(world: World) -> None:
    result = world.create_app()
    assert result.code == 0, result.err


def test_transfer_between_teams(world: World) -> None:
    _created(world)
    result = world.run("app", "owner", "set", "orders-api", "--team", "catalogue", "--format", "json")
    assert result.code == 0, result.err
    repo = world.github.repo("orders-api")
    assert repo.topics == ["oss-platform-app", "team-catalogue"]
    assert "owner: group:default/catalogue" in repo.head().files["catalog-info.yaml"]
    component = world.oc.store[("team-catalogue", "components", "orders-api")]
    assert component["spec"]["owner"] == {"projectName": "catalogue"}
    assert component["metadata"]["annotations"]["backstage.io/owner"] == "group:default/team-catalogue"
    assert ("team-payments", "components", "orders-api") not in world.oc.store
    assert ("team-payments", "workloads", "orders-api-workload") not in world.oc.store
    old_image = world.oc.store[("team-catalogue", "workloads", "orders-api-workload")]["spec"]["container"]["image"]
    assert old_image.startswith("ghcr.io/u-ways/orders-api:")
    deletes = [m for m in world.oc.mutations if m[0] == "delete"]
    assert deletes == [
        ("delete", "team-payments", "workloads", "orders-api-workload"),
        ("delete", "team-payments", "components", "orders-api"),
    ]


def test_transfer_is_idempotent(world: World) -> None:
    _created(world)
    assert world.run("app", "owner", "set", "orders-api", "--team", "catalogue").code == 0
    before = (len(world.github.mutations), len(world.oc.mutations))
    again = world.run("app", "owner", "set", "orders-api", "--team", "catalogue", "--format", "json")
    assert again.code == 0, again.err
    assert all(step["result"] == "unchanged" for step in again.json()["steps"])
    assert (len(world.github.mutations), len(world.oc.mutations)) == before
    plan = world.run("app", "owner", "set", "orders-api", "--team", "catalogue", "--dry-run")
    assert plan.out.splitlines()[-1] == "No changes."


def test_transfer_and_back(world: World) -> None:
    _created(world)
    assert world.run("app", "owner", "set", "orders-api", "--team", "catalogue").code == 0
    back = world.run("app", "owner", "set", "orders-api", "--team", "payments")
    assert back.code == 0, back.err
    assert ("team-payments", "components", "orders-api") in world.oc.store
    assert ("team-catalogue", "components", "orders-api") not in world.oc.store


def test_old_registration_kept_until_the_new_one_is_ready(world: World) -> None:
    _created(world)
    world.oc.ready_delay = 10_000.0
    result = world.run("app", "owner", "set", "orders-api", "--team", "catalogue", "--timeout", "120")
    assert result.code == 1 and result.last()["step"] == "development"
    assert ("team-payments", "components", "orders-api") in world.oc.store
    assert ("team-payments", "workloads", "orders-api-workload") in world.oc.store
    world.oc.ready_delay = 30.0
    world.clock.sleep(10_000)
    resumed = world.run("app", "owner", "set", "orders-api", "--team", "catalogue", "--format", "json")
    assert resumed.code == 0, resumed.err
    results = {s["kind"]: s["result"] for s in resumed.json()["steps"]}
    assert results["topics"] == "unchanged" and results["ownership"] == "unchanged"
    assert ("team-payments", "components", "orders-api") not in world.oc.store


def test_promoted_app_refused(world: World) -> None:
    _created(world)
    world.oc.store[("team-payments", "releasebindings", "orders-api-staging")] = {
        "metadata": {"name": "orders-api-staging"},
        "spec": {"environment": "staging", "owner": {"projectName": "payments", "componentName": "orders-api"}},
    }
    before = (len(world.github.mutations), len(world.oc.mutations))
    result = world.run("app", "owner", "set", "orders-api", "--team", "catalogue")
    assert result.code == 1
    assert "staging" in result.last()["message"] and "migration" in result.last()["hint"]
    assert (len(world.github.mutations), len(world.oc.mutations)) == before


def test_transfer_denied_by_permissions(world: World) -> None:
    _created(world)
    world.oc.revoke("team-catalogue")
    before = (len(world.github.mutations), len(world.oc.mutations))
    result = world.run("app", "owner", "set", "orders-api", "--team", "catalogue")
    assert result.code == 1
    assert "component:create" in result.last()["message"] and "team-catalogue" in result.last()["message"]
    assert "component:create" in result.last()["hint"] and "in team-catalogue" in result.last()["hint"]
    assert (len(world.github.mutations), len(world.oc.mutations)) == before


def test_plan_for_a_transfer(world: World) -> None:
    _created(world)
    before = (len(world.github.mutations), len(world.oc.mutations))
    result = world.run("app", "owner", "set", "orders-api", "--team", "catalogue", "--dry-run")
    assert result.code == 0, result.err
    lines = result.out.splitlines()
    assert lines[0] == "Plan for orders-api (team payments -> catalogue):"
    rows = [(line[0], line.split()[1], line.split()[2], line.split()[3]) for line in lines[1:-1]]
    assert rows == [
        ("!", "set", "topics", "u-ways/orders-api"),
        ("!", "commit", "ownership", "u-ways/orders-api"),
        ("+", "create", "component", "team-catalogue/orders-api"),
        ("+", "create", "workload", "team-catalogue/orders-api-workload"),
        ("-", "delete", "workload", "team-payments/orders-api-workload"),
        ("-", "delete", "component", "team-payments/orders-api"),
    ]
    assert "team-payments -> team-catalogue" in lines[1]
    assert lines[-1] == "Plan: 2 to create, 2 to change, 2 to delete. Waits: development."
    assert (len(world.github.mutations), len(world.oc.mutations)) == before


def test_unregistered_app_cannot_move(world: World) -> None:
    world.github.create_repo("orders-api", visibility="public", description="")
    world.clock.sleep(30)
    result = world.run("app", "owner", "set", "orders-api", "--team", "catalogue")
    assert result.code == 1 and "osp app create" in result.last()["hint"]


def test_missing_repository_cannot_move(world: World) -> None:
    result = world.run("app", "owner", "set", "orders-api", "--team", "catalogue")
    assert result.code == 1 and "does not exist" in result.last()["message"]
