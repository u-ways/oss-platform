"""Naming rules: linear scans, table tests for each rule's edges."""

import pytest

from osp import naming
from osp.errors import UsageError


@pytest.mark.parametrize(
    ("name", "ok"),
    [
        ("orders-api", True),
        ("abc", True),
        ("a" * 40, True),
        ("a1-b2", True),
        ("ab", False),
        ("a" * 41, False),
        ("1abc", False),
        ("abc-", False),
        ("a--b", False),
        ("Orders", False),
        ("orders_api", False),
        ("-abc", False),
        ("ab c", False),
    ],
)
def test_app_name_rule(name: str, ok: bool) -> None:
    assert (naming.app_name_problem(name) is None) is ok


@pytest.mark.parametrize(
    ("name", "ok"),
    [
        ("ab", True),
        ("a" * 24, True),
        ("pay-ments", True),
        ("a", False),
        ("a" * 25, False),
        ("pay--ments", False),
        ("Payments_Team", False),
        ("1team", False),
        ("team-", False),
    ],
)
def test_team_name_rule(name: str, ok: bool) -> None:
    assert (naming.team_name_problem(name) is None) is ok


@pytest.mark.parametrize(
    ("handle", "ok"),
    [
        ("u-ways", True),
        ("U-Ways", True),
        ("a", True),
        ("a" * 39, True),
        ("@u-ways", False),
        ("-bad-handle-", False),
        ("a--b", False),
        ("a" * 40, False),
        ("", False),
        ("bad handle", False),
    ],
)
def test_handle_rule(handle: str, ok: bool) -> None:
    assert (naming.handle_problem(handle) is None) is ok


def test_check_app_name_raises_usage_errors() -> None:
    with pytest.raises(UsageError, match="lower-case"):
        naming.check_app_name("Orders_API", [])
    with pytest.raises(UsageError, match="reserved"):
        naming.check_app_name("fastapi-app-template", [])
    with pytest.raises(UsageError, match="differ from team names"):
        naming.check_app_name("payments", ["payments"])
    naming.check_app_name("orders-api", ["payments"])


def test_description_folding() -> None:
    assert naming.fold_description("  a\n b\t\tc  ") == "a b c"
    assert naming.fold_description(None) == ""
    assert naming.fold_description("x" * 160) == "x" * 160
    with pytest.raises(UsageError, match="160"):
        naming.fold_description("x" * 161)


def test_hex40() -> None:
    assert naming.is_hex40("a" * 40)
    assert not naming.is_hex40("A" * 40) and not naming.is_hex40("a" * 39)
