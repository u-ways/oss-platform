"""Reads of the platform the capstone checks, the golden path and the drill share: kubectl against
the platform cluster, HTTP through the loopback ports (the same on the server and, through the
tunnels, on the workstation), ThunderID tokens, PromQL through Grafana and the anonymous GHCR API.

Every credential read here is registered with caplib.add_secret, so no detail can print it.
Standard library only.
"""

from __future__ import annotations

import base64
import dataclasses
import http.client
import json
import os
import re
import urllib.parse
from collections.abc import Callable, Mapping, Sequence
from typing import Any

import caplib
from caplib import CheckFailed

KUBE_CONTEXT = "k3d-oss-platform"
GATEWAY = ("127.0.0.1", 19080)
OPENCHOREO = ("127.0.0.1", 8180)
GRAFANA = ("127.0.0.1", 3000)
ROLLOUTS = ("127.0.0.1", 3100)
ISSUER = "http://thunder.openchoreo.localhost:8180"
THUNDER_HOST = "thunder.openchoreo.localhost:8180"
API_HOST = "api.openchoreo.localhost:8180"
AUTOMATION_CLIENT = "oss-platform-automation"
PROMETHEUS_URL = "http://openchoreo-observability-prometheus.openchoreo-observability-plane.svc.cluster.local:9091"


# --- kubectl -------------------------------------------------------------------------------------


class Kube:
    """kubectl on the platform cluster: the dedicated kubeconfig when the cluster is here, the
    delegated `just run-kubectl` from the workstation (which holds no kubeconfig)."""

    def __init__(self, here: bool, runner: Callable[..., caplib.Result] = caplib.run) -> None:
        self.here = here
        self.runner = runner

    def run(self, *args: str, input: str | None = None, timeout: float = 120) -> caplib.Result:
        if self.here:
            state = os.environ.get("XDG_STATE_HOME") or os.path.expanduser("~/.local/state")
            env = dict(os.environ, KUBECONFIG=os.path.join(state, "oss-platform", "kubeconfig"))
            return self.runner(["kubectl", "--context", KUBE_CONTEXT, *args], input=input, timeout=timeout, env=env)
        return self.runner(["just", "run-kubectl", *args], input=input, timeout=timeout + 120)

    def json(self, *args: str, timeout: float = 120) -> Any:
        result = self.run(*args, "-o", "json", timeout=timeout)
        if not result.ok:
            raise CheckFailed(result.why())
        try:
            return json.loads(result.stdout)
        except json.JSONDecodeError as exc:
            raise CheckFailed(f"kubectl {' '.join(args[:3])} printed no JSON: {exc}") from exc

    def items(self, *args: str) -> list[dict[str, Any]]:
        data = self.json("get", *args)
        return list(data.get("items", [])) if isinstance(data, dict) else []

    def get(self, *args: str) -> dict[str, Any] | None:
        result = self.run("get", *args, "-o", "json", "--ignore-not-found")
        if not result.ok:
            raise CheckFailed(result.why())
        if not result.stdout.strip():
            return None
        data = json.loads(result.stdout)
        return data if isinstance(data, dict) else None

    def secret_value(self, namespace: str, name: str, key: str) -> str:
        result = self.run("-n", namespace, "get", "secret", name, "-o", f"jsonpath={{.data.{key}}}")
        if not result.ok or not result.stdout.strip():
            raise CheckFailed(f"cannot read key {key} of Secret {namespace}/{name}")
        value = base64.b64decode(result.stdout.strip()).decode()
        caplib.add_secret(value)
        return value


def ready(obj: Mapping[str, Any], condition: str = "Ready") -> bool:
    for cond in obj.get("status", {}).get("conditions", []) or []:
        if cond.get("type") == condition:
            return bool(cond.get("status") == "True")
    return False


def condition_message(obj: Mapping[str, Any], condition: str = "Ready") -> str:
    for cond in obj.get("status", {}).get("conditions", []) or []:
        if cond.get("type") == condition:
            return f"{cond.get('reason', '')}: {cond.get('message', '')}".strip(": ")
    return "no Ready condition"


# --- HTTP ------------------------------------------------------------------------------------------


@dataclasses.dataclass
class Response:
    status: int
    body: str
    headers: Mapping[str, str]

    def json(self) -> Any:
        try:
            return json.loads(self.body)
        except json.JSONDecodeError:
            return None


def request(
    address: tuple[str, int],
    method: str,
    path: str,
    host: str | None = None,
    headers: Mapping[str, str] | None = None,
    body: str | bytes | None = None,
    timeout: float = 15,
) -> Response:
    """One request on a new connection (so each one can land on another pod)."""
    conn = http.client.HTTPConnection(address[0], address[1], timeout=timeout)
    try:
        all_headers = dict(headers or {})
        if host:
            all_headers["Host"] = host
        conn.request(method, path, body=body, headers=all_headers)
        resp = conn.getresponse()
        data = resp.read().decode("utf-8", "replace")
        return Response(resp.status, data, {k.lower(): v for k, v in resp.getheaders()})
    except (OSError, http.client.HTTPException) as exc:
        raise CheckFailed(f"{method} http://{host or address[0]}:{address[1]}{path}: {exc}") from exc
    finally:
        conn.close()


def https_get(url: str, headers: Mapping[str, str] | None = None, timeout: float = 20) -> Response:
    parts = urllib.parse.urlsplit(url)
    conn = http.client.HTTPSConnection(parts.netloc, timeout=timeout)
    try:
        conn.request("GET", parts.path + (f"?{parts.query}" if parts.query else ""), headers=dict(headers or {}))
        resp = conn.getresponse()
        data = resp.read().decode("utf-8", "replace")
        return Response(resp.status, data, {k.lower(): v for k, v in resp.getheaders()})
    except (OSError, http.client.HTTPException) as exc:
        raise CheckFailed(f"GET {url}: {exc}") from exc
    finally:
        conn.close()


# --- identity ---------------------------------------------------------------------------------------


def automation_secret(kube: Kube) -> str:
    return kube.secret_value("oss-platform-system", "openchoreo-credentials", "automation-client-secret")


def client_token(secret: str, client_id: str = AUTOMATION_CLIENT) -> str:
    """A client-credentials token from ThunderID (client_secret_post), held in memory only."""
    form = urllib.parse.urlencode({"grant_type": "client_credentials", "client_id": client_id, "client_secret": secret})
    resp = request(
        OPENCHOREO, "POST", "/oauth2/token", host=THUNDER_HOST,
        headers={"Content-Type": "application/x-www-form-urlencoded", "Accept": "application/json"}, body=form,
    )
    data = resp.json() if resp.status == 200 else None
    token = data.get("access_token") if isinstance(data, dict) else None
    if not isinstance(token, str) or not token:
        raise CheckFailed(f"ThunderID gave no token for {client_id} (HTTP {resp.status})")
    caplib.add_secret(token)
    return token


def jwt_claims(token: str) -> dict[str, Any]:
    parts = token.split(".")
    if len(parts) != 3:
        return {}
    payload = parts[1] + "=" * (-len(parts[1]) % 4)
    try:
        data = json.loads(base64.urlsafe_b64decode(payload))
    except ValueError:
        return {}
    return data if isinstance(data, dict) else {}


def forged_token(issuer: str, audience: str, runner: Callable[..., caplib.Result] = caplib.run) -> str:
    """An RS256 JWT with the expected issuer and audience, signed with a throwaway key from
    `openssl genpkey` that is in no key set (the standard library has no RSA)."""
    import tempfile
    import time

    def b64(data: bytes) -> str:
        return base64.urlsafe_b64encode(data).rstrip(b"=").decode()

    now = int(time.time())
    header = b64(json.dumps({"alg": "RS256", "typ": "JWT", "kid": "capstone-forged"}).encode())
    payload = b64(json.dumps({"iss": issuer, "aud": audience, "sub": "forged", "iat": now, "exp": now + 300}).encode())
    with tempfile.TemporaryDirectory(prefix="capstone-forged-") as tmp:
        key = os.path.join(tmp, "key.pem")
        made = runner(["openssl", "genpkey", "-algorithm", "RSA", "-pkeyopt", "rsa_keygen_bits:2048", "-out", key], timeout=60)
        if not made.ok:
            raise CheckFailed(f"openssl genpkey failed: {made.why()}")
        signing_input = f"{header}.{payload}"
        data_file = os.path.join(tmp, "input")
        with open(data_file, "w", encoding="utf-8") as handle:
            handle.write(signing_input)
        sig_file = os.path.join(tmp, "sig")
        signed = runner(["openssl", "dgst", "-sha256", "-sign", key, "-out", sig_file, data_file], timeout=60)
        if not signed.ok:
            raise CheckFailed(f"openssl dgst failed: {signed.why()}")
        with open(sig_file, "rb") as raw:
            signature = raw.read()
    return f"{signing_input}.{b64(signature)}"


# --- PromQL through Grafana -----------------------------------------------------------------------


class Grafana:
    """Instant PromQL queries through Grafana's data source proxy, with the generated admin login."""

    def __init__(self, kube: Kube) -> None:
        self.user = kube.secret_value("monitoring", "grafana-admin", "admin-user")
        self.password = kube.secret_value("monitoring", "grafana-admin", "admin-password")
        auth = base64.b64encode(f"{self.user}:{self.password}".encode()).decode()
        caplib.add_secret(auth)
        self.headers = {"Authorization": f"Basic {auth}", "Accept": "application/json"}

    def query(self, expr: str) -> list[dict[str, Any]]:
        path = "/api/datasources/proxy/uid/prometheus/api/v1/query?" + urllib.parse.urlencode({"query": expr})
        resp = request(GRAFANA, "GET", path, headers=self.headers, timeout=30)
        data = resp.json()
        if resp.status != 200 or not isinstance(data, dict) or data.get("status") != "success":
            raise CheckFailed(f"PromQL through Grafana answered HTTP {resp.status}: {resp.body[:200]}")
        result = data.get("data", {}).get("result", [])
        return list(result) if isinstance(result, list) else []


# --- GHCR --------------------------------------------------------------------------------------------


def ghcr_token(repository: str) -> str | None:
    """An anonymous pull token for ghcr.io/<repository>, or None when the package is private."""
    resp = https_get(f"https://ghcr.io/token?scope=repository:{repository}:pull")
    if resp.status != 200:
        return None
    data = resp.json()
    token = data.get("token") if isinstance(data, dict) else None
    return token if isinstance(token, str) else None


def ghcr_tags(repository: str) -> list[str] | None:
    token = ghcr_token(repository)
    if token is None:
        return None
    resp = https_get(f"https://ghcr.io/v2/{repository}/tags/list?n=1000", headers={"Authorization": f"Bearer {token}"})
    data = resp.json()
    if resp.status != 200 or not isinstance(data, dict):
        raise CheckFailed(f"GHCR tag list for {repository} answered HTTP {resp.status}")
    return [str(t) for t in data.get("tags") or []]


def ghcr_pullable(repository: str, tag: str) -> bool:
    token = ghcr_token(repository)
    if token is None:
        return False
    accept = ", ".join([
        "application/vnd.oci.image.index.v1+json",
        "application/vnd.oci.image.manifest.v1+json",
        "application/vnd.docker.distribution.manifest.list.v2+json",
        "application/vnd.docker.distribution.manifest.v2+json",
    ])
    parts = ("ghcr.io", f"/v2/{repository}/manifests/{tag}")
    conn = http.client.HTTPSConnection(parts[0], timeout=20)
    try:
        conn.request("HEAD", parts[1], headers={"Authorization": f"Bearer {token}", "Accept": accept})
        return conn.getresponse().status == 200
    except (OSError, http.client.HTTPException):
        return False
    finally:
        conn.close()


SHA = re.compile(r"[0-9a-f]{40}")


def commit_tags(tags: Sequence[str]) -> list[str]:
    return [t for t in tags if SHA.fullmatch(t)]


# --- the demo app in the cluster -------------------------------------------------------------------


@dataclasses.dataclass
class AppState:
    """The demo app as OpenChoreo and the data plane hold it."""

    component: dict[str, Any] | None
    rollout: dict[str, Any] | None
    namespace: str  # the production data-plane namespace
    route_host: str
    route_path: str


def production_rollouts(kube: Kube, app: str) -> list[dict[str, Any]]:
    return kube.items(
        "rollouts.argoproj.io", "-A", "-l", f"openchoreo.dev/component={app},openchoreo.dev/environment=production"
    )


def serving_prefix(rules: Sequence[Mapping[str, Any]]) -> str | None:
    """The path prefix of the rule that forwards to the app (it has backends); rules without
    backends, such as the one that keeps /metrics off the external route, are skipped."""
    for rule in rules:
        if not rule.get("backendRefs"):
            continue
        for match in rule.get("matches") or []:
            value = (match.get("path") or {}).get("value")
            if value:
                return str(value)
    return None


def route(kube: Kube, app: str, environment: str) -> tuple[str, str, str]:
    """(namespace, host, path prefix) of the app's HTTPRoute in an environment."""
    routes = kube.items("httproutes.gateway.networking.k8s.io", "-A", "-l",
                        f"openchoreo.dev/component={app},openchoreo.dev/environment={environment}")
    for item in routes:
        hosts = item.get("spec", {}).get("hostnames") or []
        path = serving_prefix(item.get("spec", {}).get("rules") or [])
        if hosts and path is not None:
            return str(item["metadata"]["namespace"]), str(hosts[0]), path.rstrip("/")
    raise CheckFailed(f"no HTTPRoute for {app} in {environment}")


def app_get(host: str, prefix: str, path: str, token: str | None = None) -> Response:
    headers = {"Accept": "application/json"}
    if token:
        headers["Authorization"] = f"Bearer {token}"
    return request(GATEWAY, "GET", f"{prefix}{path}", host=f"{host}:{GATEWAY[1]}", headers=headers)


def pod_ready(pod: Mapping[str, Any]) -> bool:
    return ready(pod) or pod.get("status", {}).get("phase") == "Succeeded"


def waiting_reasons(pod: Mapping[str, Any]) -> list[str]:
    reasons = []
    for status in pod.get("status", {}).get("containerStatuses", []) or []:
        waiting = (status.get("state") or {}).get("waiting") or {}
        if waiting.get("reason"):
            reasons.append(str(waiting["reason"]))
    return reasons
