"""The OpenChoreo adapter against recorded replies, and the token sources (design D3)."""

import base64
import json
import logging
import os
from pathlib import Path

import pytest
from fakes import FakeRunner
from recorded import RecordedApi, load

from osp import settings as settings_module
from osp.errors import Conflict, OspError
from osp.github import Completed
from osp.logs import Masker
from osp.openchoreo import Authz, HttpOpenChoreo, TokenSource, action_for, claims, expired, read_occ

NOW = 1_800_000_000.0
LOG = logging.getLogger("osp.test")


def jwt(payload: dict[str, object]) -> str:
    def part(data: dict[str, object]) -> str:
        return base64.urlsafe_b64encode(json.dumps(data).encode()).decode().rstrip("=")

    return f"{part({'alg': 'none'})}.{part(payload)}.signature"


def occ_config(home: Path, token: str, secret: str = "") -> Path:
    path = home / ".openchoreo" / "config"
    path.parent.mkdir(parents=True, exist_ok=True)
    credential = f"    token: {token}\n" + (f"    clientSecret: {secret}\n" if secret else "")
    path.write_text(
        "currentContext: default\n"
        "controlplanes:\n  - name: default\n    url: http://api.openchoreo.localhost:8180\n"
        f"credentials:\n  - name: default\n{credential}    refreshToken: refresh-value-0001\n"
        "contexts:\n  - name: default\n    controlplane: default\n    credentials: default\n"
    )
    return path


def adapter(
    tmp_path: Path, api: RecordedApi, env: dict[str, str] | None = None, runner: FakeRunner | None = None
) -> HttpOpenChoreo:
    s = settings_module.load(env or {}, None)
    tokens = TokenSource(s, tmp_path, runner or FakeRunner(), lambda: NOW, Masker(), LOG)
    return HttpOpenChoreo(tokens, LOG, transport=api.transport())


def test_api_url_is_not_openchoreo(tmp_path: Path) -> None:
    for api in (
        RecordedApi(metadata_status=404, metadata={"detail": "Not Found"}),
        RecordedApi(metadata="<html>hello</html>"),
    ):
        oc = adapter(tmp_path, api, {"OSP_OPENCHOREO_TOKEN": "explicit-test-token"})
        with pytest.raises(OspError) as info:
            oc.get("team-payments", "components", "x")
        assert "http://api.openchoreo.localhost:8180" in info.value.message
        assert info.value.hint and "just open-tunnels openchoreo" in info.value.hint
        assert all("Authorization" not in r.headers for r in api.requests)


def test_explicit_token_wins(tmp_path: Path) -> None:
    occ_config(tmp_path, jwt({"sub": "occ-user", "exp": NOW + 3600}))
    api = RecordedApi(token="explicit-test-token")
    oc = adapter(tmp_path, api, {"OSP_OPENCHOREO_TOKEN": "explicit-test-token"})
    assert oc.namespaces(1) == ["team-payments"]
    assert api.requests[-1].headers["Authorization"] == "Bearer explicit-test-token"


def test_occ_login_reused(tmp_path: Path) -> None:
    token = jwt({"sub": "s", "username": "payments-dev@example.org", "exp": NOW + 3600})
    path = occ_config(tmp_path, token)
    before = (path.read_bytes(), os.stat(path).st_mtime_ns)
    api = RecordedApi(token=token)
    oc = adapter(tmp_path, api)
    assert oc.get("team-payments", "projects", "payments") is not None
    assert api.requests[-1].headers["Authorization"] == f"Bearer {token}"
    assert oc.identity()[0] == "payments-dev@example.org"
    assert (path.read_bytes(), os.stat(path).st_mtime_ns) == before


def test_no_credential(tmp_path: Path) -> None:
    api = RecordedApi()
    oc = adapter(tmp_path, api)
    with pytest.raises(OspError, match="no valid OpenChoreo credential") as info:
        oc.create("team-payments", "components", {"metadata": {"name": "x"}})
    assert info.value.hint and "just login-occ" in info.value.hint
    assert not [r for r in api.requests if r.method != "GET"]


def test_expired_token_is_refreshed_through_occ(tmp_path: Path) -> None:
    stale = jwt({"sub": "s", "exp": NOW - 10})
    fresh = jwt({"sub": "s", "exp": NOW + 3600})
    occ_config(tmp_path, stale)
    runner = FakeRunner({("occ", "namespace", "list"): Completed(0, "", "")})

    def refresh(argv: object, **kwargs: object) -> Completed:
        occ_config(tmp_path, fresh)
        return Completed(0, "", "")

    runner.answers.clear()
    api = RecordedApi(token=fresh)
    s = settings_module.load({}, None)
    tokens = TokenSource(s, tmp_path, refresh, lambda: NOW, Masker(), LOG)
    oc = HttpOpenChoreo(tokens, LOG, transport=api.transport())
    assert oc.namespaces(1) == ["team-payments"]
    assert api.requests[-1].headers["Authorization"] == f"Bearer {fresh}"


def test_expired_token_without_refresh_fails(tmp_path: Path) -> None:
    occ_config(tmp_path, jwt({"exp": NOW - 10}))
    runner = FakeRunner({("occ",): Completed(1, "", "expired")})
    oc = adapter(tmp_path, RecordedApi(), runner=runner)
    with pytest.raises(OspError, match="no valid"):
        oc.namespaces(1)
    assert [c.argv for c in runner.calls] == [["occ", "namespace", "list"]]


def test_security_disabled_needs_no_token(tmp_path: Path) -> None:
    metadata = {**load("protected-resource.json"), "openchoreo_security_enabled": False}
    api = RecordedApi(metadata=metadata)
    oc = adapter(tmp_path, api)
    assert oc.evaluate([Authz("component:create", "team-catalogue", "catalogue")]) == [True]
    assert oc.namespaces(1) == ["team-payments"]
    assert "Authorization" not in api.requests[-1].headers
    assert oc.identity() == ("unknown", "unknown")


def test_api_url_resolution(tmp_path: Path) -> None:
    occ_config(tmp_path, "t")
    s = settings_module.load({}, None)
    assert (
        TokenSource(s, tmp_path, FakeRunner(), lambda: NOW, Masker(), LOG).api_url()
        == "http://api.openchoreo.localhost:8180"
    )
    s = settings_module.load({"OSP_OPENCHOREO_URL": "http://other.invalid:9/"}, None)
    assert TokenSource(s, tmp_path, FakeRunner(), lambda: NOW, Masker(), LOG).api_url() == "http://other.invalid:9"
    assert TokenSource(s, tmp_path / "none", FakeRunner(), lambda: NOW, Masker(), LOG).occ is None


def test_occ_file_secrets_are_masked(tmp_path: Path) -> None:
    occ_config(tmp_path, "token-value-0001", secret="client-secret-0001")
    masker = Masker()
    read_occ(tmp_path, masker)
    assert masker.mask("a token-value-0001 b client-secret-0001 c refresh-value-0001") == "a *** b *** c ***"


def test_odd_occ_files(tmp_path: Path) -> None:
    path = tmp_path / ".openchoreo" / "config"
    path.parent.mkdir()
    for text in ("- a\n", "currentContext: missing\ncontexts: []\n", "a: [b\n"):
        path.write_text(text)
        assert read_occ(tmp_path, Masker()) is None


def test_forbidden_maps_to_the_action(tmp_path: Path) -> None:
    oc = adapter(tmp_path, RecordedApi(), {"OSP_OPENCHOREO_TOKEN": "explicit-test-token"})
    with pytest.raises(OspError) as info:
        oc.update("team-catalogue", "workloads", "x-workload", {"metadata": {"name": "x-workload"}})
    assert info.value.message == "permission denied: workload:update in team-catalogue"
    assert info.value.hint and "team-catalogue" in info.value.hint


def test_lists_are_filtered_not_refused(tmp_path: Path) -> None:
    oc = adapter(tmp_path, RecordedApi(), {"OSP_OPENCHOREO_TOKEN": "explicit-test-token"})
    assert oc.list_resources("team-catalogue", "components", label_selector="app.kubernetes.io/managed-by=osp") == []


def test_pagination_follows_the_cursor(tmp_path: Path) -> None:
    api = RecordedApi()
    oc = adapter(tmp_path, api, {"OSP_OPENCHOREO_TOKEN": "explicit-test-token"})
    assert oc.namespaces(1) == ["team-payments"]
    items = oc.list_resources("team-payments", "releasebindings")
    assert items[0]["metadata"]["name"] == "osp-spike-development"


def test_component_lifecycle_against_the_recorded_api(tmp_path: Path) -> None:
    api = RecordedApi()
    oc = adapter(tmp_path, api, {"OSP_OPENCHOREO_TOKEN": "explicit-test-token"})
    body = {"metadata": {"name": "osp-spike", "labels": {"app.kubernetes.io/managed-by": "osp"}}, "spec": {}}
    created = oc.create("team-payments", "components", body)
    assert created["metadata"]["labels"]["app.kubernetes.io/managed-by"] == "osp"
    with pytest.raises(Conflict):
        oc.create("team-payments", "components", body)
    assert oc.update("team-payments", "components", "osp-spike", created)["metadata"]["name"] == "osp-spike"
    oc.delete("team-payments", "components", "osp-spike")
    oc.delete("team-payments", "components", "osp-spike")
    assert oc.get("team-payments", "components", "osp-spike") is None


def test_diagnostics_endpoints(tmp_path: Path) -> None:
    oc = adapter(tmp_path, RecordedApi(), {"OSP_OPENCHOREO_TOKEN": "explicit-test-token"})
    tree = oc.binding_tree("team-payments", "osp-spike-development")
    pods = [n for r in tree["renderedReleases"] for n in r["nodes"] if n["kind"] == "Pod"]
    reasons = [
        c["state"].get("waiting", {}).get("reason")
        for p in pods
        for c in p["object"]["status"].get("containerStatuses", [])
    ]
    assert "CrashLoopBackOff" in reasons
    events = oc.binding_events("team-payments", "osp-spike-development", kind="Pod", name="p", group="", version="v1")
    assert any(e["type"] == "Warning" and e["reason"] == "BackOff" for e in events)
    assert oc.binding_tree("team-payments", "missing") == {}
    assert oc.binding_events("team-payments", "missing", kind="Pod", name="p", group="apps", version="v1") == []


def test_schema_health_and_version(tmp_path: Path) -> None:
    oc = adapter(tmp_path, RecordedApi(), {"OSP_OPENCHOREO_TOKEN": "explicit-test-token"})
    assert "port" not in oc.component_type_schema("deployment/rollout-service")["properties"]
    with pytest.raises(OspError, match="does not exist"):
        oc.component_type_schema("deployment/missing")
    assert (oc.probe("/health"), oc.probe("/ready"), oc.version()) == (200, 200, "1.3.3")


def test_unreachable_api(tmp_path: Path) -> None:
    import httpx

    def refuse(request: httpx.Request) -> httpx.Response:
        raise httpx.ConnectError("refused", request=request)

    s = settings_module.load({}, None)
    oc = HttpOpenChoreo(
        TokenSource(s, tmp_path, FakeRunner(), lambda: NOW, Masker(), LOG), LOG, transport=httpx.MockTransport(refuse)
    )
    with pytest.raises(OspError, match="cannot reach") as info:
        oc.verify()
    assert info.value.hint and "just open-tunnels openchoreo" in info.value.hint


def test_resource_mismatch_is_a_warning(tmp_path: Path, caplog: pytest.LogCaptureFixture) -> None:
    metadata = {**load("protected-resource.json"), "resource": "http://elsewhere.invalid/mcp"}
    oc = adapter(tmp_path, RecordedApi(metadata=metadata))
    with caplog.at_level(logging.WARNING, logger="osp.test"):
        oc.verify()
    assert "elsewhere.invalid" in caplog.text


def test_action_names_and_claims() -> None:
    assert action_for("PUT", "/api/v1/namespaces/team-a/workloads/x") == ("workload:update", "team-a")
    assert action_for("POST", "/api/v1/namespaces/team-a/components") == ("component:create", "team-a")
    assert action_for("GET", "/api/v1/namespaces") == ("namespace:view", "")
    assert claims("not-a-jwt") == {} and claims("a.%%%.c") == {}
    assert (
        expired(jwt({"exp": NOW + 30}), NOW)
        and not expired(jwt({"exp": NOW + 120}), NOW)
        and not expired("opaque", NOW)
    )


def test_error_without_json_body(tmp_path: Path) -> None:
    import httpx

    api = RecordedApi()
    inner = api.handle

    def handle(request: httpx.Request) -> httpx.Response:
        if request.url.path.endswith("/boom"):
            return httpx.Response(500, text="upstream exploded")
        return inner(request)

    s = settings_module.load({"OSP_OPENCHOREO_TOKEN": "explicit-test-token"}, None)
    oc = HttpOpenChoreo(
        TokenSource(s, tmp_path, FakeRunner(), lambda: NOW, Masker(), LOG), LOG, transport=httpx.MockTransport(handle)
    )
    with pytest.raises(OspError, match="answered 500: upstream exploded"):
        oc.get("team-payments", "components", "boom")
    with pytest.raises(OspError, match="rejected the credential"):
        HttpOpenChoreo(
            TokenSource(
                settings_module.load({"OSP_OPENCHOREO_TOKEN": "wrong-token-0001"}, None),
                tmp_path,
                FakeRunner(),
                lambda: NOW,
                Masker(),
                LOG,
            ),
            LOG,
            transport=RecordedApi(token="right-token-0001").transport(),
        ).namespaces(1)
