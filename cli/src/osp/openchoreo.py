"""The OpenChoreo API over the ssh tunnel, with the caller's own `occ login` (designs D2, D3 and D14).

A token is sent only after the URL has identified itself as an OpenChoreo API through its RFC 9728
protected-resource metadata; osp stores no credential and only reads the occ configuration file.
"""

import base64
import json
import logging
import time
from collections.abc import Callable, Mapping, Sequence
from dataclasses import dataclass
from pathlib import Path
from typing import Any, Protocol
from urllib.parse import urlsplit

import httpx
from ruamel.yaml import YAML
from ruamel.yaml.error import YAMLError

from osp.errors import Conflict, NotFound, OspError
from osp.github import Runner
from osp.logs import Masker, event
from osp.settings import LOGIN_RECIPE, OCC_REFRESH_TIMEOUT, TOKEN_MARGIN, TUNNEL_RECIPE, Settings

METADATA_PATH = "/.well-known/oauth-protected-resource"
METADATA_KEYS = ("resource", "authorization_servers", "openchoreo_security_enabled")
KINDS = {
    "projects": "project",
    "projectreleasebindings": "projectreleasebinding",
    "components": "component",
    "workloads": "workload",
    "componentreleases": "componentrelease",
    "releasebindings": "releasebinding",
}
VERBS = {"GET": "view", "POST": "create", "PUT": "update", "DELETE": "delete"}
PAGE_LIMIT = 100


@dataclass(frozen=True)
class Authz:
    """One action to evaluate for the caller in a namespace and project."""

    action: str
    namespace: str
    project: str

    def request(self) -> dict[str, Any]:
        kind = self.action.split(":", 1)[0]
        return {
            "resource": {"type": kind, "hierarchy": {"namespace": self.namespace, "project": self.project}},
            "action": self.action,
        }


class OpenChoreo(Protocol):
    url: str

    def verify(self) -> Mapping[str, Any]: ...
    def probe(self, path: str) -> int: ...
    def version(self) -> str: ...
    def identity(self) -> tuple[str, str]: ...
    def namespaces(self, limit: int = 1) -> list[str]: ...
    def evaluate(self, requests: Sequence[Authz]) -> list[bool]: ...
    def get(self, namespace: str, kind: str, name: str) -> dict[str, Any] | None: ...
    def list_resources(
        self, namespace: str, kind: str, *, label_selector: str | None = None, **query: str
    ) -> list[dict[str, Any]]: ...
    def create(self, namespace: str, kind: str, body: Mapping[str, Any]) -> dict[str, Any]: ...
    def update(self, namespace: str, kind: str, name: str, body: Mapping[str, Any]) -> dict[str, Any]: ...
    def delete(self, namespace: str, kind: str, name: str) -> None: ...
    def component_type_schema(self, ref: str) -> dict[str, Any]: ...
    def binding_tree(self, namespace: str, binding: str) -> dict[str, Any]: ...
    def binding_events(
        self, namespace: str, binding: str, *, kind: str, name: str, group: str, version: str
    ) -> list[dict[str, Any]]: ...


# --- credentials ------------------------------------------------------------------------------------------------


@dataclass(frozen=True)
class OccContext:
    url: str | None
    token: str | None


def occ_config_path(home: Path) -> Path:
    return home / ".openchoreo" / "config"


def read_occ(home: Path, masker: Masker) -> OccContext | None:
    """The current context of ~/.openchoreo/config, read only; every secret in the file is registered for masking."""
    path = occ_config_path(home)
    try:
        data = YAML(typ="safe").load(path.read_text(encoding="utf-8"))
    except OSError, YAMLError:
        return None
    if not isinstance(data, Mapping):
        return None
    for entry in data.get("credentials") or []:
        if isinstance(entry, Mapping):
            for key in ("token", "refreshToken", "clientSecret"):
                masker.add(str(entry.get(key) or ""))
    current = data.get("currentContext")
    context = next((c for c in data.get("contexts") or [] if isinstance(c, Mapping) and c.get("name") == current), None)
    if context is None:
        return None
    planes: list[Any] = data.get("controlplanes") or []
    credentials: list[Any] = data.get("credentials") or []
    plane: Mapping[str, Any] = next((p for p in planes if p.get("name") == context.get("controlplane")), {})
    credential: Mapping[str, Any] = next((c for c in credentials if c.get("name") == context.get("credentials")), {})
    return OccContext(url=plane.get("url") or None, token=credential.get("token") or None)


def claims(token: str) -> dict[str, Any]:
    """The payload of a JWT, decoded without verification (only to read `exp` and `sub`)."""
    parts = token.split(".")
    if len(parts) != 3:
        return {}
    try:
        payload = json.loads(base64.urlsafe_b64decode(parts[1] + "=" * (-len(parts[1]) % 4)))
    except ValueError, UnicodeDecodeError:
        return {}
    return payload if isinstance(payload, dict) else {}


def expired(token: str, now: float) -> bool:
    exp = claims(token).get("exp")
    return isinstance(exp, int | float) and exp - TOKEN_MARGIN <= now


class TokenSource:
    """OSP_OPENCHOREO_TOKEN, else the current occ context's token, refreshed once through occ when expired."""

    def __init__(
        self,
        settings: Settings,
        home: Path,
        runner: Runner,
        now: Callable[[], float],
        masker: Masker,
        log: logging.Logger,
    ) -> None:
        self.settings = settings
        self.home = home
        self.runner = runner
        self.now = now
        self.masker = masker
        self.log = log
        self.occ = read_occ(home, masker)
        masker.add(settings.openchoreo_token)

    def api_url(self) -> str:
        url = self.settings.openchoreo_url or (self.occ.url if self.occ else None) or self.settings.default_api_url
        return url.rstrip("/")

    def token(self) -> str:
        if self.settings.openchoreo_token:
            return self.settings.openchoreo_token
        token = self.occ.token if self.occ else None
        if token and expired(token, self.now()):
            event(
                self.log, logging.INFO, "openchoreo.token.refresh", "the occ token has expired; letting occ refresh it"
            )
            self.runner(["occ", "namespace", "list"], timeout=OCC_REFRESH_TIMEOUT)
            self.occ = read_occ(self.home, self.masker)
            token = self.occ.token if self.occ else None
        if not token or expired(token, self.now()):
            raise OspError(
                "no valid OpenChoreo credential: set OSP_OPENCHOREO_TOKEN or sign in with occ",
                hint=f"run `{LOGIN_RECIPE}` (with `{TUNNEL_RECIPE}` open)",
            )
        return token


# --- the HTTP adapter -------------------------------------------------------------------------------------------


def _origin(url: str) -> tuple[str, str, int | None]:
    parts = urlsplit(url)
    return parts.scheme, parts.hostname or "", parts.port


def action_for(method: str, path: str) -> tuple[str, str]:
    """The permission an API call needs, and its namespace: `PUT .../workloads/x` is `workload:update`."""
    segments = [s for s in path.split("/") if s]
    namespace = segments[3] if len(segments) > 3 and segments[2] == "namespaces" else ""
    kind = KINDS.get(segments[4], segments[4].rstrip("s")) if len(segments) > 4 else "namespace"
    return f"{kind}:{VERBS.get(method, method.lower())}", namespace


def denied_hint(actions: Sequence[str], namespace: str) -> str:
    """The fix for denied actions, naming them and the namespace (design D14)."""
    where = namespace or "the cluster"
    group = namespace or "team-<team>"
    verb = "needs" if len(actions) == 1 else "need"
    return f"{', '.join(actions)} in {where} {verb} membership of the group {group} (the developer role there)"


class HttpOpenChoreo:
    def __init__(
        self,
        tokens: TokenSource,
        log: logging.Logger,
        transport: httpx.BaseTransport | None = None,
        timeout: float = 15.0,
    ) -> None:
        self.tokens = tokens
        self.log = log
        self.url = tokens.api_url()
        self.client = httpx.Client(base_url=self.url, transport=transport, timeout=timeout)
        self._metadata: dict[str, Any] | None = None

    def _send(self, method: str, path: str, **kwargs: Any) -> httpx.Response:
        try:
            return self.client.request(method, path, **kwargs)
        except httpx.HTTPError as exc:
            raise OspError(
                f"cannot reach the OpenChoreo API at {self.url}: {exc.__class__.__name__}",
                hint=f"open the tunnel with `{TUNNEL_RECIPE}`, then check `osp doctor`",
            ) from exc

    def verify(self) -> Mapping[str, Any]:
        """Fetch the protected-resource metadata without credentials and check its OpenChoreo shape."""
        if self._metadata is not None:
            return self._metadata
        reply = self._send("GET", METADATA_PATH)
        data: Any = None
        if reply.status_code == 200:
            try:
                data = reply.json()
            except ValueError:
                data = None
        if not isinstance(data, dict) or any(key not in data for key in METADATA_KEYS):
            raise OspError(
                f"{self.url} does not identify itself as an OpenChoreo API ({METADATA_PATH} answered "
                f"{reply.status_code} {reply.headers.get('content-type', '')}); no token was sent",
                hint=f"open the API tunnel with `{TUNNEL_RECIPE}`, or fix OSP_OPENCHOREO_URL",
            )
        if _origin(str(data["resource"])) != _origin(self.url):
            event(
                self.log,
                logging.WARNING,
                "openchoreo.metadata.resource",
                f"the API metadata names the resource {data['resource']}, not {self.url}",
            )
        self._metadata = data
        return data

    def security_enabled(self) -> bool:
        return bool(self.verify().get("openchoreo_security_enabled"))

    def _headers(self) -> dict[str, str]:
        headers = {"Accept": "application/json"}
        if self.security_enabled():
            headers["Authorization"] = f"Bearer {self.tokens.token()}"
        return headers

    def _call(self, method: str, path: str, *, params: Mapping[str, str] | None = None, body: Any = None) -> Any:
        reply = self._send(method, path, params=params, json=body, headers=self._headers())
        event(self.log, logging.DEBUG, "openchoreo.request", f"{method} {path}", status=reply.status_code)
        if reply.status_code < 300:
            return reply.json() if reply.content else None
        try:
            message = str(reply.json().get("error") or reply.json().get("message") or reply.text)
        except ValueError, AttributeError:
            message = reply.text[:200]
        if reply.status_code == 401:
            raise OspError(f"the OpenChoreo API rejected the credential: {message}", hint=f"run `{LOGIN_RECIPE}`")
        if reply.status_code == 403:
            action, namespace = action_for(method, path)
            raise OspError(
                f"permission denied: {action} in {namespace or 'the cluster'}", hint=denied_hint([action], namespace)
            )
        if reply.status_code == 404:
            raise NotFound(f"{method} {path}: {message}")
        if reply.status_code == 409:
            raise Conflict(f"{method} {path}: {message}")
        raise OspError(f"{method} {path} answered {reply.status_code}: {message}")

    def probe(self, path: str) -> int:
        return self._send("GET", path).status_code

    def version(self) -> str:
        reply = self._send("GET", "/version")
        try:
            return str(reply.json().get("version", ""))
        except ValueError:
            return ""

    def identity(self) -> tuple[str, str]:
        """(subject, expiry) of the credential in use; never the token."""
        token = self.tokens.token() if self.security_enabled() else ""
        payload = claims(token)
        subject = str(payload.get("username") or payload.get("sub") or "unknown")
        exp = payload.get("exp")
        expiry = time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(exp)) if isinstance(exp, int | float) else "unknown"
        return subject, expiry

    def namespaces(self, limit: int = 1) -> list[str]:
        data = self._call("GET", "/api/v1/namespaces", params={"limit": str(limit)})
        return [str(item["metadata"]["name"]) for item in (data or {}).get("items", [])]

    def evaluate(self, requests: Sequence[Authz]) -> list[bool]:
        if not requests:
            return []
        if not self.security_enabled():
            return [True] * len(requests)
        data = self._call("POST", "/api/v1/authz/evaluates", body=[r.request() for r in requests])
        return [bool(item.get("decision")) for item in data]

    def get(self, namespace: str, kind: str, name: str) -> dict[str, Any] | None:
        try:
            data = self._call("GET", f"/api/v1/namespaces/{namespace}/{kind}/{name}")
        except NotFound:
            return None
        return dict(data)

    def list_resources(
        self, namespace: str, kind: str, *, label_selector: str | None = None, **query: str
    ) -> list[dict[str, Any]]:
        params = {"limit": str(PAGE_LIMIT), **query}
        if label_selector:
            params["labelSelector"] = label_selector
        items: list[dict[str, Any]] = []
        while True:
            try:
                data = self._call("GET", f"/api/v1/namespaces/{namespace}/{kind}", params=params)
            except NotFound:
                return items
            items.extend(data.get("items", []))
            cursor = (data.get("pagination") or {}).get("nextCursor")
            if not cursor:
                return items
            params["cursor"] = str(cursor)

    def create(self, namespace: str, kind: str, body: Mapping[str, Any]) -> dict[str, Any]:
        return dict(self._call("POST", f"/api/v1/namespaces/{namespace}/{kind}", body=dict(body)))

    def update(self, namespace: str, kind: str, name: str, body: Mapping[str, Any]) -> dict[str, Any]:
        return dict(self._call("PUT", f"/api/v1/namespaces/{namespace}/{kind}/{name}", body=dict(body)))

    def delete(self, namespace: str, kind: str, name: str) -> None:
        try:
            self._call("DELETE", f"/api/v1/namespaces/{namespace}/{kind}/{name}")
        except NotFound:
            return

    def component_type_schema(self, ref: str) -> dict[str, Any]:
        """The parameter schema of a ClusterComponentType `<workloadType>/<name>`."""
        name = ref.split("/", 1)[-1]
        try:
            return dict(self._call("GET", f"/api/v1/clustercomponenttypes/{name}/schema") or {})
        except NotFound:
            raise OspError(
                f"the component type {ref} does not exist on the platform",
                hint="check OSP_COMPONENT_TYPE, or install the golden-path type (just install-progressive-delivery)",
            ) from None

    def binding_tree(self, namespace: str, binding: str) -> dict[str, Any]:
        try:
            return dict(
                self._call("GET", f"/api/v1/namespaces/{namespace}/releasebindings/{binding}/k8sresources/tree")
            )
        except NotFound:
            return {}

    def binding_events(
        self, namespace: str, binding: str, *, kind: str, name: str, group: str, version: str
    ) -> list[dict[str, Any]]:
        params = {"kind": kind, "name": name, "version": version}
        if group:
            params["group"] = group
        path = f"/api/v1/namespaces/{namespace}/releasebindings/{binding}/k8sresources/events"
        try:
            data = self._call("GET", path, params=params)
        except NotFound:
            return []
        return list((data or {}).get("events", []))
