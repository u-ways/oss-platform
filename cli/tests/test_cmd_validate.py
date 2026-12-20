"""`osp validate`: team fields osp reads and an app's descriptors, offline."""

import shutil
from pathlib import Path

from conftest import REPO_ROOT, World
from fakes import FIXTURES


def _app(tmp: Path, owner: str = "payments", codeowners: str | None = None) -> Path:
    app = tmp / "orders-api"
    shutil.copytree(FIXTURES / "app-repo", app)
    catalog = (app / "catalog-info.yaml").read_text().replace("fastapi-app-template", "orders-api")
    (app / "catalog-info.yaml").write_text(catalog.replace("group:default/platform", f"group:default/{owner}"))
    if codeowners is not None:
        (app / ".github" / "CODEOWNERS").write_text(codeowners)
    return app


def test_valid_descriptors(world: World, tmp_path: Path) -> None:
    world.cwd = _app(tmp_path)
    result = world.run("validate")
    assert result.code == 0, result.out
    assert result.out == "No errors or warnings in 3 team(s) and 3 app descriptor(s).\n"


def test_missing_schema(world: World, tmp_path: Path) -> None:
    world.cwd = _app(tmp_path)
    (world.cwd / "docs/api/openapi.json").unlink()
    result = world.run("validate")
    assert result.code == 1
    assert "ERROR workload.yaml" in result.out and "docs/api/openapi.json" in result.out


def test_unreadable_schema(world: World, tmp_path: Path) -> None:
    world.cwd = _app(tmp_path)
    (world.cwd / "docs/api/openapi.json").write_bytes(b"\xff")
    result = world.run("validate")
    assert result.code == 1
    assert "ERROR workload.yaml" in result.out and "UTF-8" in result.out


def test_owner_is_not_a_known_team(world: World, tmp_path: Path) -> None:
    app = _app(tmp_path, owner="billing")
    catalog = app / "catalog-info.yaml"
    catalog.write_text("# The catalogue entity of orders-api.\n" + catalog.read_text())
    assert catalog.read_text().splitlines()[11].strip() == "owner: group:default/billing"
    result = world.run("validate", "--app-dir", str(app))
    assert result.code == 1
    assert "ERROR catalog-info.yaml:12" in result.out and "'billing'" in result.out


def test_duplicate_team_name(world: World) -> None:
    (world.checkout / "teams" / "billing.yaml").write_text(
        "name: payments\ndisplayName: Billing\ncodeowners: [u-ways]\n"
    )
    result = world.run("validate")
    assert result.code == 1
    assert "teams/billing.yaml:1" in result.out and "teams/payments.yaml:" in result.out
    assert result.out.count("declared in") == 2


def test_default_rule_not_first(world: World, tmp_path: Path) -> None:
    app = _app(tmp_path, codeowners="# owners\n/docs/ @docs-writer\n* @u-ways\n")
    result = world.run("validate", "--app-dir", str(app))
    assert result.code == 1 and "ERROR .github/CODEOWNERS:3" in result.out
    (app / ".github" / "CODEOWNERS").write_text("* @u-ways\n/docs/ @docs-writer\n* @other\n")
    second = world.run("validate", "--app-dir", str(app))
    assert second.code == 1 and "ERROR .github/CODEOWNERS:3" in second.out


def test_warnings_alone_pass(world: World, tmp_path: Path) -> None:
    app = _app(tmp_path, codeowners="* @someone-else\n")
    result = world.run("validate", "--app-dir", str(app))
    assert result.code == 0
    assert "WARNING .github/CODEOWNERS:1" in result.out


def test_validate_document(world: World, tmp_path: Path) -> None:
    world.cwd = _app(tmp_path, owner="billing")
    result = world.run("validate", "--format", "json")
    doc = result.json()
    assert set(doc) == {"diagnostics", "teams", "apps", "errors", "warnings"}
    assert set(doc["diagnostics"][0]) == {"severity", "file", "line", "message"}
    assert (doc["teams"], doc["apps"], doc["errors"]) == (3, 3, 1)


def test_repository_teams_are_readable_by_osp(world: World) -> None:
    world.checkout = REPO_ROOT
    result = world.run("validate", "--platform-dir", str(REPO_ROOT))
    assert result.code == 0, result.out
    assert "No errors or warnings" in result.out


def test_invalid_team_fields(world: World) -> None:
    (world.checkout / "teams" / "bad.yaml").write_text("name: Bad_Team\ncodeowners: ['@u-ways']\n")
    result = world.run("validate")
    assert result.code == 1
    assert "teams/bad.yaml:1 name 'Bad_Team'" in result.out
    assert "displayName is required" in result.out and "codeowners entry '@u-ways'" in result.out


def test_workload_descriptor_warnings(world: World, tmp_path: Path) -> None:
    app = _app(tmp_path)
    (app / "workload.yaml").write_text(
        "endpoints: []\nconfigurations:\n  files: [{name: x}]\ndependencies: {endpoints: []}\n"
    )
    result = world.run("validate", "--app-dir", str(app))
    assert result.code == 0
    assert "WARNING workload.yaml:1" in result.out and "files is not supported" in result.out


def test_app_dir_without_catalog(world: World, tmp_path: Path) -> None:
    result = world.run("validate", "--app-dir", str(tmp_path))
    assert result.code == 1 and "no catalog-info.yaml" in result.out
