"""Standard-library fakes of the Kubernetes API and ThunderID for the controller tests.

FakeKube keeps objects in memory and answers the calls kube.Kube makes: GET of an object, paged
lists, server-side apply (a deep merge that creates when missing), JSON merge patch, DELETE and
POST of Events. FakeIdp answers the ThunderID calls idp.Idp makes, with the shapes recorded in
fixtures/idp/. Both record every request and can be told to fail.
"""

from __future__ import annotations

import copy
import json
import threading
import time
import urllib.parse
import uuid
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from typing import Any

WRITES = ("PATCH", "POST", "PUT", "DELETE")


def deep_merge(base: Any, patch: Any) -> Any:
    if isinstance(base, dict) and isinstance(patch, dict):
        out = dict(base)
        for k, v in patch.items():
            out[k] = deep_merge(base.get(k), v) if k in base else copy.deepcopy(v)
        return out
    return copy.deepcopy(patch)


def merge_patch(base: Any, patch: Any) -> Any:
    if not isinstance(patch, dict):
        return copy.deepcopy(patch)
    out = dict(base) if isinstance(base, dict) else {}
    for k, v in patch.items():
        if v is None:
            out.pop(k, None)
        else:
            out[k] = merge_patch(out.get(k), v)
    return out


class _Server:
    def __init__(self) -> None:
        self.requests: list[dict[str, Any]] = []
        self.lock = threading.Lock()
        outer = self

        class Handler(BaseHTTPRequestHandler):
            def _do(self) -> None:
                length = int(self.headers.get("Content-Length") or 0)
                raw = self.rfile.read(length) if length else b""
                url = urllib.parse.urlsplit(self.path)
                req = {
                    "method": self.command,
                    "path": url.path,
                    "query": dict(urllib.parse.parse_qsl(url.query)),
                    "headers": {k.lower(): v for k, v in self.headers.items()},
                    "raw": raw,
                }
                with outer.lock:
                    outer.requests.append(req)
                    code, body, ctype = outer.handle(req)
                data = body if isinstance(body, bytes) else (json.dumps(body).encode() if body is not None else b"")
                self.send_response(code)
                self.send_header("Content-Type", ctype)
                self.send_header("Content-Length", str(len(data)))
                self.end_headers()
                try:
                    self.wfile.write(data)
                except BrokenPipeError:  # the client gave up (the timeout tests)
                    pass

            do_GET = do_POST = do_PUT = do_PATCH = do_DELETE = _do  # noqa: N815

            def log_message(self, format: str, *args: Any) -> None:  # noqa: A002
                return

        self.server = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
        self.url = f"http://127.0.0.1:{self.server.server_address[1]}"
        threading.Thread(target=self.server.serve_forever, kwargs={"poll_interval": 0.02}, daemon=True).start()

    def handle(self, req: dict[str, Any]) -> tuple[int, Any, str]:
        raise NotImplementedError

    def close(self) -> None:
        self.server.shutdown()
        self.server.server_close()

    def writes(self, prefix: str = "") -> list[dict[str, Any]]:
        return [r for r in self.requests if r["method"] in WRITES and r["path"].startswith(prefix)]


class FakeKube(_Server):
    """Objects by (plural, namespace or "", name). Namespaces delete at once unless
    `terminating` is set, when they stay Terminating until finish_deletions() runs."""

    def __init__(self) -> None:
        self.objects: dict[tuple[str, str, str], dict[str, Any]] = {}
        self.events: list[dict[str, Any]] = []
        self.fail: dict[tuple[str, str], tuple[int, str]] = {}  # (method, path prefix) -> (status, message)
        self.delay: dict[tuple[str, str], float] = {}
        self.terminating = False
        self.rv = 0
        super().__init__()

    # --- object helpers ---------------------------------------------------------------------

    @staticmethod
    def parse(path: str) -> tuple[str, str, str] | None:
        """(plural, namespace, name or "") of an API path."""
        parts = [p for p in path.split("/") if p]
        if parts[:2] == ["api", "v1"]:
            rest = parts[2:]
        elif parts[:1] == ["apis"] and len(parts) >= 3:
            rest = parts[3:]
        else:
            return None
        if rest[:1] == ["namespaces"] and len(rest) >= 3:
            ns, plural, name = rest[1], rest[2], rest[3] if len(rest) > 3 else ""
            return plural, ns, name
        if not rest:
            return None
        return rest[0], "", rest[1] if len(rest) > 1 else ""

    def put(self, obj: dict[str, Any]) -> dict[str, Any]:
        kind = obj["kind"]
        plural = {"Namespace": "namespaces", "ConfigMap": "configmaps", "ResourceQuota": "resourcequotas"}.get(kind, kind.lower() + "s")
        if kind == "DeploymentPipeline":
            plural = "deploymentpipelines"
        if kind == "ProjectReleaseBinding":
            plural = "projectreleasebindings"
        if kind == "ClusterAuthzRoleBinding":
            plural = "clusterauthzrolebindings"
        meta = obj["metadata"]
        stored = copy.deepcopy(obj)
        self.stamp(stored)
        self.objects[(plural, meta.get("namespace", ""), meta["name"])] = stored
        return stored

    def get(self, plural: str, ns: str, name: str) -> dict[str, Any] | None:
        return self.objects.get((plural, ns, name))

    def stamp(self, obj: dict[str, Any]) -> None:
        self.rv += 1
        meta = obj.setdefault("metadata", {})
        meta.setdefault("uid", str(uuid.uuid4()))
        meta.setdefault("creationTimestamp", "2026-12-01T10:00:00Z")
        meta["resourceVersion"] = str(self.rv)
        if obj.get("kind") == "Namespace":
            meta.setdefault("labels", {})["kubernetes.io/metadata.name"] = meta["name"]
            obj.setdefault("status", {"phase": "Active"})

    def finish_deletions(self) -> None:
        for key, obj in list(self.objects.items()):
            if key[0] == "namespaces" and obj["metadata"].get("deletionTimestamp"):
                self.drop_namespace(key[2])

    def drop_namespace(self, name: str) -> None:
        for key in [k for k in self.objects if k[1] == name or (k[0] == "namespaces" and k[2] == name)]:
            del self.objects[key]

    # --- HTTP -------------------------------------------------------------------------------

    def handle(self, req: dict[str, Any]) -> tuple[int, Any, str]:
        method, path = req["method"], req["path"]
        for (m, prefix), seconds in self.delay.items():
            if m == method and path.startswith(prefix):
                time.sleep(seconds)
        for (m, prefix), (status, message) in self.fail.items():
            if m == method and path.startswith(prefix):
                return status, {"kind": "Status", "message": message, "code": status}, "application/json"
        parsed = self.parse(path)
        if parsed is None:
            return 404, {"message": f"no route {path}"}, "application/json"
        plural, ns, name = parsed
        body = json.loads(req["raw"]) if req["raw"] else None
        if method == "GET" and not name:
            # like the API server, list items carry no kind or apiVersion
            items = [
                {k: v for k, v in copy.deepcopy(o).items() if k not in ("kind", "apiVersion")}
                for (p, n, _), o in sorted(self.objects.items())
                if p == plural and (not ns or n == ns)
            ]
            selector = req["query"].get("labelSelector")
            if selector:
                k, _, v = selector.partition("=")
                items = [o for o in items if (o["metadata"].get("labels") or {}).get(k) == v]
            return 200, {"kind": "List", "items": items, "metadata": {}}, "application/json"
        key = (plural, ns, name)
        if method == "GET":
            obj = self.objects.get(key)
            return (200, obj, "application/json") if obj else (404, {"message": f'{plural} "{name}" not found'}, "application/json")
        if method == "PATCH":
            ctype = req["headers"].get("content-type", "")
            existing = self.objects.get(key)
            if ctype == "application/apply-patch+yaml":
                if existing and existing["metadata"].get("deletionTimestamp") and plural == "namespaces":
                    return 409, {"message": "namespace is terminating"}, "application/json"
                if ns and plural != "namespaces" and ("namespaces", "", ns) not in self.objects:
                    return 404, {"message": f'namespaces "{ns}" not found'}, "application/json"
                merged = deep_merge(existing or {}, body)
                self.stamp(merged)
                self.objects[key] = merged
                return 200, merged, "application/json"
            if ctype == "application/merge-patch+json":
                if existing is None:
                    return 404, {"message": "not found"}, "application/json"
                merged = merge_patch(existing, body)
                self.stamp(merged)
                self.objects[key] = merged
                return 200, merged, "application/json"
            return 415, {"message": f"unsupported {ctype}"}, "application/json"
        if method == "DELETE":
            existing = self.objects.get(key)
            if existing is None:
                return 404, {"message": "not found"}, "application/json"
            if plural == "namespaces":
                if self.terminating:
                    existing["metadata"]["deletionTimestamp"] = "2026-12-01T10:00:00Z"
                    existing["status"] = {"phase": "Terminating"}
                else:
                    self.drop_namespace(name)
            else:
                del self.objects[key]
            return 200, {"kind": "Status", "status": "Success"}, "application/json"
        if method == "POST" and plural == "events":
            self.events.append(body)
            return 201, body, "application/json"
        if method == "POST":
            obj = deep_merge({}, body)
            self.stamp(obj)
            self.objects[(plural, ns, obj["metadata"]["name"])] = obj
            return 201, obj, "application/json"
        return 405, {"message": "method not allowed"}, "application/json"


class FakeIdp(_Server):
    def __init__(self, users: dict[str, str] | None = None, secret: str = "s3cret-value") -> None:
        self.users = dict(users or {})  # username -> id
        self.groups: dict[str, dict[str, Any]] = {}
        self.members: dict[str, set[str]] = {}
        self.secret = secret
        self.down = False
        self.tokens = 0
        self.expires_in = 3600
        self.reject_token: set[str] = set()
        self.ou = "01900000-0000-7000-8000-000000000001"
        super().__init__()

    def add_group(self, name: str, description: str, members: set[str] | None = None) -> str:
        gid = str(uuid.uuid4())
        self.groups[gid] = {"id": gid, "name": name, "description": description, "ouId": self.ou, "isReadOnly": False}
        self.members[gid] = set(members or set())
        return gid

    def by_name(self, name: str) -> dict[str, Any] | None:
        return next((g for g in self.groups.values() if g["name"] == name), None)

    @staticmethod
    def page(items: list[Any], key: str, query: dict[str, str]) -> dict[str, Any]:
        offset, limit = int(query.get("offset", 0)), int(query.get("limit", 30))
        chunk = items[offset : offset + limit]
        return {"totalResults": len(items), "startIndex": offset + 1, "count": len(chunk), key: chunk, "links": []}

    def handle(self, req: dict[str, Any]) -> tuple[int, Any, str]:
        if self.down:
            return 503, b"upstream connect error", "text/plain"
        method, path, query = req["method"], req["path"], req["query"]
        if path == "/oauth2/token":
            form = dict(urllib.parse.parse_qsl(req["raw"].decode()))
            if form.get("client_secret") != self.secret or form.get("grant_type") != "client_credentials":
                return 401, {"error": "invalid_client"}, "application/json"
            self.tokens += 1
            return (
                200,
                {"access_token": f"token-{self.tokens}", "token_type": "Bearer", "expires_in": self.expires_in, "scope": "system"},
                "application/json",
            )
        auth = req["headers"].get("authorization", "")
        if not auth.startswith("Bearer token-") or auth[len("Bearer ") :] in self.reject_token:
            return 401, {"code": "AUTH-401"}, "application/json"
        body = json.loads(req["raw"]) if req["raw"] else None
        parts = [p for p in path.split("/") if p]
        if parts[:3] == ["groups", "tree", "default"]:
            if method == "GET":
                return 200, self.page(sorted(self.groups.values(), key=lambda g: g["name"]), "groups", query), "application/json"
            if self.by_name(body["name"]):
                return 409, {"code": "GRP-1004", "message": {"defaultValue": "Group name conflict"}}, "application/json"
            gid = self.add_group(body["name"], body.get("description", ""))
            return 201, self.groups[gid], "application/json"
        if parts[:1] == ["groups"] and len(parts) >= 2:
            gid = parts[1]
            if gid not in self.groups:
                return 404, {"code": "GRP-1003", "message": {"defaultValue": "Group not found"}}, "application/json"
            if len(parts) == 2:
                if method == "GET":
                    return 200, self.groups[gid], "application/json"
                if method == "PUT":
                    self.groups[gid].update({"name": body["name"], "description": body.get("description", ""), "ouId": body["ouId"]})
                    return 200, self.groups[gid], "application/json"
                if method == "DELETE":
                    del self.groups[gid]
                    del self.members[gid]
                    return 204, None, "application/json"
            if parts[2:] == ["members"]:
                items = [{"id": m, "type": "user"} for m in sorted(self.members[gid])]
                return 200, self.page(items, "members", query), "application/json"
            if parts[2:] == ["members", "add"]:
                self.members[gid] |= {m["id"] for m in body["members"]}
                return 200, self.groups[gid], "application/json"
            if parts[2:] == ["members", "remove"]:
                self.members[gid] -= {m["id"] for m in body["members"]}
                return 200, self.groups[gid], "application/json"
        if parts == ["users"] and method == "GET":
            flt = query.get("filter", "")
            wanted = flt.split('"')[1] if '"' in flt else ""
            found = [{"id": i, "type": "openchoreo-user", "attributes": {"username": u}} for u, i in self.users.items() if u == wanted]
            return 200, {"totalResults": len(found), "startIndex": 1, "count": len(found), "users": found, "links": []}, "application/json"
        if parts == ["users", "tree", "default"] and method == "POST":
            username = body["attributes"]["username"]
            if username in self.users:
                return 409, {"code": "USR-1014"}, "application/json"
            self.users[username] = str(uuid.uuid4())
            return (
                201,
                {
                    "id": self.users[username],
                    "type": body["type"],
                    "attributes": {k: v for k, v in body["attributes"].items() if k != "password"},
                },
                "application/json",
            )
        return 404, {"message": f"no route {method} {path}"}, "application/json"
