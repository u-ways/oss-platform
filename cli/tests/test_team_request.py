"""Offline contract checks for both live team commands and their shared list."""

import hashlib
import json
import os
import socket
import tempfile
from collections.abc import Callable
from pathlib import Path

import httpx
import pytest
from conftest import World

from osp.commands import team_request

CREATE = ("team", "create", "orbit", "--display-name", "Orbit", "--codeowner", "u-ways", "--codeowner", "other")
DELETE = ("team", "delete", "orbit", "--confirm", "orbit")
ROW = {"name": "orbit", "namespace": "team-orbit", "phase": "Ready", "reason": "", "revision": "abc"}
RESULT = {
    **ROW,
    "diff": "+name: orbit\n",
    "dryRun": False,
    "phase": "Awaiting review",
    "reason": "Open a pull request.",
}
LIVE = {
    "mode": "review",
    "session": "session",
    "target": "target",
    "revision": "commit",
    "hash": "source",
    "version": "1",
    "observedAt": 1_800_000_000,
    "controller": {},
    "teams": [ROW],
    "operation": None,
}


def serve(monkeypatch: pytest.MonkeyPatch, handler: Callable[[httpx.Request], httpx.Response]) -> None:
    transport = httpx.MockTransport(handler)
    monkeypatch.setattr(
        team_request, "_client", lambda inv: httpx.Client(transport=transport, base_url="http://localhost")
    )


def test_live_team_list_document(world: World, monkeypatch: pytest.MonkeyPatch) -> None:
    def handler(request: httpx.Request) -> httpx.Response:
        assert request.method == "GET" and request.url.path == "/api/teams"
        assert "authorization" not in request.headers and not request.content
        return httpx.Response(200, json=LIVE)

    serve(monkeypatch, handler)
    world.env.update(GH_TOKEN="test-gh", OSP_OPENCHOREO_TOKEN="test-oc")
    assert world.run("team", "list", "--live", "--format", "json").json() == LIVE
    assert "team-orbit  Ready" in world.run("team", "list", "--live").out


def test_live_list_is_unavailable(world: World, monkeypatch: pytest.MonkeyPatch) -> None:
    result = world.run("team", "list", "--live")
    assert result.code == 1 and result.out == "" and "just serve-teams" in result.last()["hint"]

    def broken(request: httpx.Request) -> httpx.Response:
        raise httpx.ConnectError("unavailable")

    serve(monkeypatch, broken)
    assert world.run(*CREATE).code == 1
    serve(monkeypatch, lambda req: httpx.Response(200, text="no JSON"))
    assert world.run("team", "list", "--live").code == 1
    assert world.run("team", "list").code == 0


def test_team_write_document(world: World, monkeypatch: pytest.MonkeyPatch) -> None:
    def handler(request: httpx.Request) -> httpx.Response:
        assert request.method == "POST" and request.url.path == "/api/teams"
        assert json.loads(request.content) == {
            "name": "orbit",
            "displayName": "Orbit",
            "codeowners": ["u-ways", "other"],
            "dryRun": False,
        }
        return httpx.Response(200, json=RESULT)

    serve(monkeypatch, handler)
    assert world.run(*CREATE, "--format", "json").json() == RESULT
    result = world.run(*CREATE)
    assert "Awaiting review" in result.out and "+name: orbit" in result.out


def test_both_clients_see_the_same_creation(world: World, monkeypatch: pytest.MonkeyPatch) -> None:
    rows: list[dict[str, object]] = []

    def handler(request: httpx.Request) -> httpx.Response:
        if request.method == "POST":
            rows.append({**ROW, "phase": RESULT["phase"]})
            return httpx.Response(200, json=RESULT)
        return httpx.Response(200, json={**LIVE, "teams": rows})

    serve(monkeypatch, handler)
    assert world.run(*CREATE).code == 0
    assert world.run("team", "list", "--live", "--format", "json").json()["teams"] == rows
    assert rows[0]["phase"] == "Awaiting review"


def test_confirmed_deletion(world: World, monkeypatch: pytest.MonkeyPatch) -> None:
    calls = []

    def handler(request: httpx.Request) -> httpx.Response:
        calls.append(request.method)
        if request.method == "GET":
            return httpx.Response(200, json=LIVE)
        assert request.method == "DELETE" and request.url.path == "/api/teams/orbit"
        assert json.loads(request.content) == {"confirm": "orbit", "revision": "abc", "dryRun": False}
        return httpx.Response(200, json={**RESULT, "phase": "Deleting"})

    serve(monkeypatch, handler)
    assert world.run(*DELETE[:-2]).code == 2
    assert world.run(*DELETE[:-1], "other").code == 2
    assert world.run("team", "delete", "../other", "--confirm", "../other").code == 2
    assert world.run(*CREATE[:-1], "@invalid").code == 2
    assert world.run(*CREATE[:2], "Bad", *CREATE[3:]).code == 2
    assert not calls
    assert world.run(*DELETE, "--format", "json").json()["phase"] == "Deleting"
    assert calls == ["GET", "DELETE"]


@pytest.mark.parametrize("command", [CREATE, DELETE])
def test_preview_and_rejection(world: World, monkeypatch: pytest.MonkeyPatch, command: tuple[str, ...]) -> None:
    def handler(request: httpx.Request) -> httpx.Response:
        if request.method == "GET":
            return httpx.Response(200, json=LIVE)
        if json.loads(request.content)["dryRun"]:
            return httpx.Response(200, json={**RESULT, "dryRun": True, "phase": "Preview"})
        return httpx.Response(409, json={"error": "Inventory changed", "hint": "Refresh the team."})

    serve(monkeypatch, handler)
    assert "Preview" in world.run(*command, "--dry-run").out
    result = world.run(*command)
    assert result.code == 1 and result.out == ""
    assert result.last()["step"] == "teams" and "Refresh" in result.last()["hint"]


def test_retry_after_deletion(world: World, monkeypatch: pytest.MonkeyPatch) -> None:
    operation: dict[str, str] = {}
    rows: list[dict[str, str]] = []

    def handler(request: httpx.Request) -> httpx.Response:
        if request.method == "GET":
            return httpx.Response(200, json={**LIVE, "teams": rows, "operation": operation})
        assert json.loads(request.content)["revision"] == "original"
        return httpx.Response(200, json={**RESULT, "phase": "Deleted", "diff": ""})

    serve(monkeypatch, handler)
    assert world.run(*DELETE).code == 1
    operation.update(action="delete", name="orbit", revision="original")
    assert "Deleted" in world.run(*DELETE).out
    rows.append({**ROW, "revision": "replacement"})
    assert "Deleted" in world.run(*DELETE).out


@pytest.mark.parametrize(
    "response",
    [
        {"teams": []},
        {**LIVE, "observedAt": 1},
        {**LIVE, "teams": [{**ROW, "phase": None}]},
        {**LIVE, "operation": "invalid"},
        {**LIVE, "version": ""},
    ],
)
def test_invalid_live_document(world: World, monkeypatch: pytest.MonkeyPatch, response: dict[str, object]) -> None:
    serve(monkeypatch, lambda req: httpx.Response(200, json=response))
    result = world.run("team", "list", "--live")
    assert result.code == 1 and not result.out and "Invalid Teams API" in result.last()["message"]


def test_private_socket_required(world: World, monkeypatch: pytest.MonkeyPatch) -> None:
    # Exercise the socket discovery and transport without allowing a network connection.
    with (
        tempfile.TemporaryDirectory(dir=tempfile.gettempdir()) as folder,
        socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as sock,
    ):
        world.home = Path(folder)
        key = hashlib.sha256(os.fsencode(world.checkout.resolve())).hexdigest()[:16]
        path = world.home / ".local/state/oss-platform/teams" / key / "api.sock"
        path.parent.mkdir(parents=True, mode=0o700)
        path.touch()
        assert "not private" in world.run(*CREATE).last()["message"]
        path.unlink()
        sock.bind(str(path))
        path.chmod(0o600)
        monkeypatch.setattr(httpx.Client, "request", lambda *args, **kwargs: httpx.Response(200, json=LIVE))
        assert world.run("team", "list", "--live", "--format", "json").json() == LIVE
