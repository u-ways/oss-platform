"""Tables, plans and documents (design D9), with golden files for both sample plans."""

import json

from conftest import World
from fakes import FIXTURES

from osp import output
from osp.output import Row, RunReport

GOLDEN = FIXTURES / "golden"


def _create_plan() -> RunReport:
    report = RunReport(
        "Plan for orders-api (team payments, namespace team-payments, project payments):",
        "orders-api",
        "payments",
        "team-payments",
        "payments",
        True,
    )
    report.rows = [
        Row("repository", "+", "create", "repository", "u-ways/orders-api", "from u-ways/fastapi-app-template, public"),
        Row("claim", "+", "set", "topics", "u-ways/orders-api", "oss-platform-app, team-payments"),
        Row(
            "ownership",
            "+",
            "commit",
            "ownership",
            "u-ways/orders-api",
            "owner group:default/payments; CODEOWNERS * @u-ways",
        ),
        Row(
            "component",
            "+",
            "create",
            "component",
            "team-payments/orders-api",
            "deployment/rollout-service, project payments, port 8080",
        ),
        Row(
            "package",
            "!",
            "check",
            "package",
            "ghcr.io/u-ways/orders-api",
            "manual: make the package public after its first publish",
        ),
        Row(
            "workload",
            "+",
            "create",
            "workload",
            "team-payments/orders-api-workload",
            "ghcr.io/u-ways/orders-api:<sha built by CI>",
        ),
    ]
    report.waits = ["bootstrap", "CI image", "development"]
    return report


def _transfer_plan() -> RunReport:
    report = RunReport(
        "Plan for orders-api (team payments -> catalogue):",
        "orders-api",
        "catalogue",
        "team-catalogue",
        "catalogue",
        True,
    )
    report.rows = [
        Row("claim", "!", "set", "topics", "u-ways/orders-api", "team-payments -> team-catalogue"),
        Row("ownership", "!", "commit", "ownership", "u-ways/orders-api", "owner group:default/catalogue"),
        Row(
            "component",
            "+",
            "create",
            "component",
            "team-catalogue/orders-api",
            "deployment/rollout-service, project catalogue",
        ),
        Row(
            "workload",
            "+",
            "create",
            "workload",
            "team-catalogue/orders-api-workload",
            "ghcr.io/u-ways/orders-api:<sha now running>",
        ),
        Row("old-workload", "-", "delete", "workload", "team-payments/orders-api-workload"),
        Row("old-component", "-", "delete", "component", "team-payments/orders-api"),
    ]
    report.waits = ["development"]
    return report


def test_golden_plan_for_a_new_app() -> None:
    assert output.plan_text(_create_plan(), colour=False) == (GOLDEN / "plan-create.txt").read_text()


def test_golden_plan_for_a_transfer() -> None:
    assert output.plan_text(_transfer_plan(), colour=False) == (GOLDEN / "plan-transfer.txt").read_text()


def test_golden_plans_as_json() -> None:
    for report in (_create_plan(), _transfer_plan()):
        doc = json.loads(output.to_json(report.document()))
        assert [s["marker"] for s in doc["steps"]] == [r.marker for r in report.rows]
        assert all(s["result"] is None for s in doc["steps"])


def test_live_plan_matches_the_golden_file(world: World) -> None:
    result = world.run("app", "create", "orders-api", "--team", "payments", "--dry-run")
    assert result.out == (GOLDEN / "plan-create.txt").read_text()


def test_no_changes_and_blocking() -> None:
    report = RunReport("Plan:", "a", "t", "team-t", "t", True)
    assert output.plan_text(report, colour=False) == "Plan:\nNo changes.\n"
    report.blocking = ["nope"]
    assert output.plan_text(report, colour=False) == "Plan:\nBlocked: nope\n"


def test_table_has_no_trailing_spaces() -> None:
    text = output.table(["A", "LONGER"], [["x", ""], ["yy", "z"]])
    assert text == "A   LONGER\nx\nyy  z\n"


def test_result_text_lists_links_and_next_steps() -> None:
    report = RunReport("orders-api:", "orders-api", "payments", "team-payments", "payments", False)
    report.rows = [Row("repository", "+", "create", "repository", "u-ways/orders-api", "", "created")]
    report.links = {"repository": "https://github.com/u-ways/orders-api"}
    report.next_steps = ["run configure-repository"]
    text = output.report_text(report, colour=True)
    assert "repository  u-ways/orders-api  created" in text
    assert text.endswith("repository: https://github.com/u-ways/orders-api\nnext: run configure-repository\n")
