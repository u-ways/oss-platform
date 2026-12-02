"""One contract suite, run against FakeOpenChoreo and against the HTTP adapter on recorded replies,
so the fakes the scenario tests use cannot drift from what the real API answered in spike 1.2."""

import logging
from collections.abc import Callable
from pathlib import Path

import pytest
from fakes import FakeClock, FakeOpenChoreo
from recorded import RecordedApi

from osp import settings as settings_module
from osp.errors import Conflict, NotFound, OspError
from osp.github import Completed
from osp.logs import Masker
from osp.openchoreo import Authz, HttpOpenChoreo, OpenChoreo, TokenSource

BODY = {
    "metadata": {"name": "osp-spike", "labels": {"app.kubernetes.io/managed-by": "osp"}},
    "spec": {"autoDeploy": True},
}


def fake(tmp_path: Path) -> OpenChoreo:
    oc = FakeOpenChoreo(FakeClock())
    oc.revoke("team-catalogue")
    oc.revoke("team-platform")
    return oc


def http(tmp_path: Path) -> OpenChoreo:
    s = settings_module.load({"OSP_OPENCHOREO_TOKEN": "explicit-test-token"}, None)
    tokens = TokenSource(
        s, tmp_path, lambda *a, **k: Completed(0, "", ""), lambda: 0.0, Masker(), logging.getLogger("t")
    )
    return HttpOpenChoreo(tokens, logging.getLogger("t"), transport=RecordedApi().transport())


IMPLEMENTATIONS: list[Callable[[Path], OpenChoreo]] = [fake, http]


@pytest.fixture(params=IMPLEMENTATIONS, ids=["fake", "http"])
def oc(request: pytest.FixtureRequest, tmp_path: Path) -> OpenChoreo:
    factory: Callable[[Path], OpenChoreo] = request.param
    return factory(tmp_path)


def test_missing_resource_reads_as_none(oc: OpenChoreo) -> None:
    assert oc.get("team-payments", "components", "absent") is None


def test_create_update_delete(oc: OpenChoreo) -> None:
    created = oc.create("team-payments", "components", BODY)
    assert created["metadata"]["name"] == "osp-spike"
    assert created["metadata"]["labels"]["app.kubernetes.io/managed-by"] == "osp"
    with pytest.raises(Conflict):
        oc.create("team-payments", "components", BODY)
    assert oc.update("team-payments", "components", "osp-spike", created)["metadata"]["name"] == "osp-spike"
    oc.delete("team-payments", "components", "osp-spike")
    oc.delete("team-payments", "components", "osp-spike")
    assert oc.get("team-payments", "components", "osp-spike") is None
    with pytest.raises(NotFound):
        oc.update("team-payments", "components", "osp-spike", created)


def test_forbidden_write_names_the_action(oc: OpenChoreo) -> None:
    with pytest.raises(OspError) as info:
        oc.create("team-catalogue", "components", BODY)
    assert info.value.message == "permission denied: component:create in team-catalogue"


def test_list_in_an_unreadable_namespace_is_empty(oc: OpenChoreo) -> None:
    assert oc.list_resources("team-catalogue", "components", label_selector="app.kubernetes.io/managed-by=osp") == []


def test_evaluate_keeps_the_order(oc: OpenChoreo) -> None:
    decisions = oc.evaluate(
        [
            Authz("component:create", "team-payments", "payments"),
            Authz("component:create", "team-catalogue", "catalogue"),
        ]
    )
    assert decisions == [True, False]


def test_team_project_and_bindings(oc: OpenChoreo) -> None:
    project = oc.get("team-payments", "projects", "payments")
    assert project is not None and project["spec"]["type"]["name"] == "team-project"
    bindings = oc.list_resources("team-payments", "projectreleasebindings")
    assert {(b["spec"]["owner"]["projectName"], b["spec"]["environment"]) for b in bindings} >= {
        ("payments", "development")
    }


def test_golden_path_type_has_no_port(oc: OpenChoreo) -> None:
    assert "port" not in oc.component_type_schema("deployment/rollout-service").get("properties", {})


def test_metadata_shape(oc: OpenChoreo) -> None:
    metadata = oc.verify()
    assert {"resource", "authorization_servers", "openchoreo_security_enabled"} <= set(metadata)
