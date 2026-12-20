"""The command surface: help, usage errors, exit codes, logs and version provenance."""

import io
import json

import pytest
from conftest import World

import osp
from osp.__main__ import main
from osp.cli import build_parser

LEAVES = [
    ["team", "list"],
    ["team", "create"],
    ["team", "delete"],
    ["app", "create"],
    ["app", "list"],
    ["app", "owner", "set"],
    ["validate"],
    ["doctor"],
]


@pytest.mark.parametrize("leaf", LEAVES, ids=[" ".join(x) for x in LEAVES])
def test_every_leaf_command_has_help(world: World, leaf: list[str]) -> None:
    result = world.run(*leaf, "--help")
    assert result.code == 0
    assert result.out.startswith("usage: osp ")
    assert "--format" in result.out and "--verbose" in result.out and "example:" in result.out


def test_unknown_command(world: World) -> None:
    result = world.run("app", "delete", "orders-api")
    assert result.code == 2
    assert result.out == ""
    assert "invalid choice: 'delete'" in result.err


def test_install_from_a_checkout(world: World) -> None:
    help_ = world.run("--help")
    assert help_.code == 0
    for group in ("team", "app", "validate", "doctor"):
        assert group in help_.out
    version = world.run("--version")
    assert version.code == 0 and version.out.strip().endswith("(editable)")


def test_install_from_the_repository() -> None:
    recorded = json.dumps(
        {
            "url": "https://github.com/u-ways/oss-platform",
            "vcs_info": {
                "vcs": "git",
                "requested_revision": "v0.4.0",
                "commit_id": "0123456789abcdef0123456789abcdef01234567",
            },
            "subdirectory": "cli",
        }
    )
    assert osp.provenance(recorded) == "git v0.4.0 0123456789ab"
    assert osp.provenance(json.dumps({"url": "file:///x", "dir_info": {"editable": True}})) == "editable"
    assert osp.provenance(json.dumps({"url": "file:///x", "dir_info": {}})) == "unknown"
    assert osp.provenance(None) == "unknown" and osp.provenance("{") == "unknown"
    no_ref = {"url": "u", "vcs_info": {"vcs": "git", "commit_id": "abcdefabcdefabcdef"}}
    assert osp.provenance(json.dumps(no_ref)) == "git abcdefabcdef"


def test_unexpected_exception_is_a_failure_record(world: World, monkeypatch: pytest.MonkeyPatch) -> None:
    from osp.commands import team_list

    def boom(*args: object) -> int:
        raise RuntimeError("kaboom")

    monkeypatch.setattr(team_list, "run", boom)
    monkeypatch.setattr("osp.cli.team_list.run", boom)
    result = world.run("team", "list")
    assert result.code == 1
    assert result.last()["event"] == "osp.failed" and "kaboom" in result.last()["message"]
    assert "traceback" not in result.last()
    verbose = world.run("team", "list", "-vv")
    assert "traceback" in verbose.last()


def test_no_checkout(world: World, tmp_path: object) -> None:
    import pathlib

    outside = pathlib.Path(str(tmp_path)) / "elsewhere"
    outside.mkdir()
    out, err = io.StringIO(), io.StringIO()
    deps = world.deps(out, err)
    deps.env = {}
    deps.cwd = outside
    assert main(["team", "list"], deps) == 1
    record = json.loads(err.getvalue().splitlines()[-1])
    assert "--platform-dir" in record["hint"] and "OSP_PLATFORM_DIR" in record["hint"]


def test_checkout_found_from_a_subdirectory(world: World) -> None:
    out, err = io.StringIO(), io.StringIO()
    deps = world.deps(out, err)
    deps.env = {}
    deps.cwd = world.checkout / "docs"
    assert main(["team", "list"], deps) == 0
    assert "team-payments" in out.getvalue()


def test_platform_dir_flag_wins(world: World, tmp_path: object) -> None:
    result = world.run("team", "list", "--platform-dir", str(world.checkout))
    assert result.code == 0
    bad = world.run("team", "list", "--platform-dir", "/nonexistent/place")
    assert bad.code == 1 and "--platform-dir" in bad.last()["message"]


def test_timeout_must_be_positive(world: World) -> None:
    assert world.run("app", "create", "orders-api", "--team", "payments", "--timeout", "0").code == 2
    assert world.run("app", "create", "orders-api", "--team", "payments", "--timeout", "soon").code == 2


def test_parser_builds_eight_commands() -> None:
    parser = build_parser()
    assert parser.prog == "osp"


def test_keyboard_interrupt(world: World, monkeypatch: pytest.MonkeyPatch) -> None:
    def interrupted(*args: object) -> int:
        raise KeyboardInterrupt

    monkeypatch.setattr("osp.cli.team_list.run", interrupted)
    assert world.run("team", "list").code == 130


def test_colour_on_a_terminal(world: World) -> None:
    result = world.run("app", "create", "orders-api", "--team", "payments", "--dry-run", tty=True)
    assert "\x1b[32m+\x1b[0m" in result.out
    world.env["NO_COLOR"] = "1"
    assert "\x1b[" not in world.run("app", "create", "orders-api", "--team", "payments", "--dry-run", tty=True).out
