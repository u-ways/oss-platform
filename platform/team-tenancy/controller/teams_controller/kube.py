"""A small in-cluster Kubernetes REST client (design "Controller design" of add-team-tenancy).

The service-account token is re-read on every request (the kubelet rotates it), the CA bundle
verifies the API server, every request has a timeout, and errors map to a few types: NotFound,
Conflict and KubeError (the rest, including 5xx, timeouts and refused connections, which the
caller treats as "the cluster could not be read").
"""

from __future__ import annotations

import json
import os
import ssl
import urllib.error
import urllib.parse
import urllib.request
from collections.abc import Mapping
from typing import Any

SA_DIR = "/var/run/secrets/kubernetes.io/serviceaccount"
IN_CLUSTER_URL = "https://kubernetes.default.svc"
APPLY_TYPE = "application/apply-patch+yaml"
MERGE_TYPE = "application/merge-patch+json"

# plural, API prefix and whether the kind is namespaced, for every kind the controller touches
KINDS: dict[str, tuple[str, str, bool]] = {
    "Namespace": ("namespaces", "/api/v1", False),
    "ConfigMap": ("configmaps", "/api/v1", True),
    "ResourceQuota": ("resourcequotas", "/api/v1", True),
    "Event": ("events", "/api/v1", True),
    "Environment": ("environments", "/apis/openchoreo.dev/v1alpha1", True),
    "DeploymentPipeline": ("deploymentpipelines", "/apis/openchoreo.dev/v1alpha1", True),
    "Project": ("projects", "/apis/openchoreo.dev/v1alpha1", True),
    "ProjectReleaseBinding": ("projectreleasebindings", "/apis/openchoreo.dev/v1alpha1", True),
    "Component": ("components", "/apis/openchoreo.dev/v1alpha1", True),
    "ClusterAuthzRoleBinding": ("clusterauthzrolebindings", "/apis/openchoreo.dev/v1alpha1", False),
}


class KubeError(Exception):
    def __init__(self, status: int, message: str) -> None:
        super().__init__(f"HTTP {status}: {message}" if status else message)
        self.status = status
        self.message = message


class NotFound(KubeError):
    pass


class Conflict(KubeError):
    pass


def path(kind: str, namespace: str | None = None, name: str | None = None) -> str:
    plural, prefix, namespaced = KINDS[kind]
    out = prefix
    if namespaced and namespace is not None:
        out += f"/namespaces/{urllib.parse.quote(namespace, safe='')}"
    out += f"/{plural}"
    if name is not None:
        out += f"/{urllib.parse.quote(name, safe='')}"
    return out


def object_path(obj: Mapping[str, Any]) -> str:
    meta = obj.get("metadata", {})
    return path(str(obj["kind"]), meta.get("namespace"), str(meta["name"]))


class Kube:
    def __init__(
        self,
        base_url: str = IN_CLUSTER_URL,
        token_file: str | None = f"{SA_DIR}/token",
        ca_file: str | None = f"{SA_DIR}/ca.crt",
        timeout: float = 10.0,
    ) -> None:
        self.base_url = base_url.rstrip("/")
        self.token_file = token_file
        self.timeout = timeout
        self.context: ssl.SSLContext | None = None
        if self.base_url.startswith("https://"):
            self.context = ssl.create_default_context(cafile=ca_file if ca_file and os.path.exists(ca_file) else None)

    def _token(self) -> str | None:
        if not self.token_file:
            return None
        try:
            with open(self.token_file, encoding="utf-8") as f:
                return f.read().strip()
        except OSError as err:
            raise KubeError(0, f"cannot read the service-account token: {err.strerror}") from None

    def request(
        self,
        method: str,
        url_path: str,
        body: object | None = None,
        content_type: str = "application/json",
        query: Mapping[str, str] | None = None,
    ) -> Any:
        url = self.base_url + url_path
        if query:
            url += "?" + urllib.parse.urlencode(query)
        data = json.dumps(body).encode() if body is not None else None
        headers = {"Accept": "application/json"}
        if data is not None:
            headers["Content-Type"] = content_type
        token = self._token()
        if token:
            headers["Authorization"] = f"Bearer {token}"
        req = urllib.request.Request(url, data=data, method=method, headers=headers)
        try:
            with urllib.request.urlopen(req, timeout=self.timeout, context=self.context) as resp:
                raw = resp.read()
        except urllib.error.HTTPError as err:
            message = _status_message(err)
            err.close()
            if err.code == 404:
                raise NotFound(404, message) from None
            if err.code == 409:
                raise Conflict(409, message) from None
            raise KubeError(err.code, message) from None
        except (urllib.error.URLError, TimeoutError, OSError) as err:
            reason = getattr(err, "reason", err)
            raise KubeError(0, f"{method} {url_path}: {reason}") from None
        return json.loads(raw) if raw else {}

    def get(self, url_path: str) -> dict[str, Any]:
        result: dict[str, Any] = self.request("GET", url_path)
        return result

    def list(self, url_path: str, label_selector: str | None = None, limit: int = 500) -> list[dict[str, Any]]:
        items: list[dict[str, Any]] = []
        cont = ""
        while True:
            query = {"limit": str(limit)}
            if label_selector:
                query["labelSelector"] = label_selector
            if cont:
                query["continue"] = cont
            page = self.request("GET", url_path, query=query)
            items.extend(page.get("items") or [])
            cont = (page.get("metadata") or {}).get("continue") or ""
            if not cont:
                return items

    def apply(self, obj: Mapping[str, Any], field_manager: str) -> dict[str, Any]:
        """Server-side apply, forcing our field manager's ownership."""
        result: dict[str, Any] = self.request("PATCH", object_path(obj), obj, APPLY_TYPE, {"fieldManager": field_manager, "force": "true"})
        return result

    def merge_patch(self, url_path: str, patch: Mapping[str, Any], field_manager: str | None = None) -> dict[str, Any]:
        query = {"fieldManager": field_manager} if field_manager else None
        result: dict[str, Any] = self.request("PATCH", url_path, patch, MERGE_TYPE, query)
        return result

    def delete(self, url_path: str) -> None:
        self.request("DELETE", url_path, {"kind": "DeleteOptions", "apiVersion": "v1", "propagationPolicy": "Background"})

    def create(self, url_path: str, obj: Mapping[str, Any]) -> dict[str, Any]:
        result: dict[str, Any] = self.request("POST", url_path, obj)
        return result


def _status_message(err: urllib.error.HTTPError) -> str:
    try:
        body = json.loads(err.read() or b"{}")
    except ValueError:
        return str(err.reason)
    if isinstance(body, dict) and body.get("message"):
        return str(body["message"])
    return str(err.reason)
