"""Recorded replies: a MockTransport that answers like the OpenChoreo API did in spike 1.2, and a runner that
answers like `gh` did for the template repository, both from the fixtures."""

import json
from collections.abc import Callable
from typing import Any

import httpx
from fakes import FIXTURES, FakeRunner

from osp.github import Completed

OC = FIXTURES / "openchoreo"
GH = FIXTURES / "github"
GH_TOKEN = "gho_owner-test-token-0001"
TEMPLATE_API = "repos/u-ways/fastapi-app-template"


def recorded_gh(name: str) -> str:
    return (GH / name).read_text()


def github_runner() -> FakeRunner:
    """`gh` as recorded for the owner and the template repository (spike 1.1)."""
    return FakeRunner(
        {
            ("gh", "auth", "token", "--user", "u-ways"): Completed(0, GH_TOKEN + "\n", ""),
            ("gh", "api", "user"): Completed(0, "u-ways\n", ""),
            ("gh", "api", TEMPLATE_API): Completed(0, recorded_gh("repo-template.json"), ""),
            ("gh", "api", f"{TEMPLATE_API}/contents/catalog-info.yaml?ref=main"): Completed(
                0, recorded_gh("contents-catalog-info.json"), ""
            ),
            ("gh", "api", f"{TEMPLATE_API}/contents/absent.yaml?ref=main"): Completed(
                1, "", "gh: Not Found (HTTP 404)"
            ),
            ("gh", "api", f"{TEMPLATE_API}/commits/main"): Completed(0, recorded_gh("commit-main.json"), ""),
            ("gh", "api", f"{TEMPLATE_API}/rules/branches/main"): Completed(0, recorded_gh("rules-main.json"), ""),
            ("gh", "api", "repos/u-ways/absent"): Completed(1, "", "gh: Not Found (HTTP 404)"),
            ("gh", "repo", "create", "u-ways/fastapi-app-template"): Completed(
                1, "", "GraphQL: Name already exists on this account (createRepository)"
            ),
            ("gh", "repo", "list"): Completed(0, recorded_gh("repo-list-topic.json"), ""),
            ("gh", "pr", "checks"): Completed(0, recorded_gh("pr-checks.json"), ""),
            ("gh", "api", "-X", "PUT"): Completed(0, "{}", ""),
        }
    )


def load(name: str) -> Any:
    return json.loads((OC / name).read_text())


class RecordedApi:
    """Serves the recorded replies; `team-catalogue` is forbidden, as it was for the payments demo user."""

    def __init__(self, *, metadata: Any = None, metadata_status: int = 200, token: str = "") -> None:
        self.metadata = load("protected-resource.json") if metadata is None else metadata
        self.metadata_status = metadata_status
        self.token = token
        self.requests: list[httpx.Request] = []
        self.components: dict[tuple[str, str], Any] = {}
        self.pages = 0

    def transport(self) -> httpx.MockTransport:
        return httpx.MockTransport(self.handle)

    def _json(self, status: int, body: Any) -> httpx.Response:
        return httpx.Response(status, json=body)

    def handle(self, request: httpx.Request) -> httpx.Response:
        self.requests.append(request)
        path = request.url.path
        if path == "/.well-known/oauth-protected-resource":
            if isinstance(self.metadata, str):
                return httpx.Response(self.metadata_status, text=self.metadata, headers={"content-type": "text/html"})
            return self._json(self.metadata_status, self.metadata)
        if path in ("/health", "/ready"):
            return httpx.Response(200, text="OK")
        if path == "/version":
            return self._json(200, load("version.json"))
        if self.token and request.headers.get("Authorization") != f"Bearer {self.token}":
            return self._json(401, load("error-missing-token.json"))
        handler: dict[str, Callable[[httpx.Request, list[str]], httpx.Response]] = {
            "authz": self._authz,
            "namespaces": self._namespaced,
            "clustercomponenttypes": self._schema,
        }
        parts = [p for p in path.split("/") if p][2:]
        return handler.get(parts[0], self._missing)(request, parts)

    def _missing(self, request: httpx.Request, parts: list[str]) -> httpx.Response:
        return self._json(404, load("error-not-found.json"))

    def _authz(self, request: httpx.Request, parts: list[str]) -> httpx.Response:
        body = json.loads(request.content)
        return self._json(
            200, [{"decision": item["resource"]["hierarchy"]["namespace"] == "team-payments"} for item in body]
        )

    def _schema(self, request: httpx.Request, parts: list[str]) -> httpx.Response:
        if parts[1] == "rollout-service":
            return self._json(200, load("clustercomponenttype-rollout-service-schema.json"))
        return self._json(404, load("error-not-found.json"))

    def _namespaced(self, request: httpx.Request, parts: list[str]) -> httpx.Response:
        if len(parts) == 1:
            self.pages += 1
            page = load("namespaces-page.json")
            if request.url.params.get("cursor") == "c2":
                page["pagination"] = {}
            return self._json(200, page)
        ns, kind = parts[1], parts[2]
        name = parts[3] if len(parts) > 3 else None
        if ns != "team-payments":
            if request.method == "GET" and name is None:
                return self._json(200, load("list-empty.json"))
            return self._json(403, load("error-forbidden.json"))
        if kind == "projects" and name == "payments":
            return self._json(200, load("project-payments.json"))
        if kind == "projectreleasebindings" and name is None:
            return self._json(200, load("projectreleasebindings-payments.json"))
        if kind == "releasebindings" and name is None:
            return self._json(200, load("releasebindings-progressing.json"))
        if kind == "releasebindings" and len(parts) > 5 and name != "osp-spike-development":
            return self._json(404, load("error-not-found.json"))
        if kind == "releasebindings" and len(parts) > 5 and parts[5] == "tree":
            return self._json(200, load("releasebinding-tree-crashloop.json"))
        if kind == "releasebindings" and len(parts) > 5 and parts[5] == "events":
            return self._json(200, load("releasebinding-events-crashloop.json"))
        if kind == "releasebindings" and name == "osp-spike-development":
            return self._json(200, load("releasebinding-ready.json"))
        if kind == "componentreleases" and name == "osp-spike-cf8464f7d":
            return self._json(200, load("componentrelease.json"))
        if kind in ("components", "workloads"):
            return self._resource(request, kind, name)
        return self._json(404, load("error-not-found.json"))

    def _resource(self, request: httpx.Request, kind: str, name: str | None) -> httpx.Response:
        if request.method == "GET" and name is None:
            items = [v for (k, _), v in self.components.items() if k == kind]
            return self._json(200, {"items": items, "pagination": {}})
        if request.method == "POST":
            body = json.loads(request.content)
            key = (kind, body["metadata"]["name"])
            if key in self.components:
                return self._json(409, {"code": "CONFLICT", "error": "already exists"})
            recorded = load("component-created.json" if kind == "components" else "workload-created.json")
            recorded["metadata"] = {**recorded["metadata"], **body["metadata"]}
            self.components[key] = recorded
            return self._json(201, recorded)
        key = (kind, str(name))
        if key not in self.components:
            return self._json(404, load("error-not-found.json"))
        if request.method == "PUT":
            self.components[key] = json.loads(request.content)
            return self._json(200, self.components[key])
        if request.method == "DELETE":
            del self.components[key]
            return httpx.Response(204)
        return self._json(200, self.components[key])
