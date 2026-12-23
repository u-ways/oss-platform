"""Resolve the two development cells and describe the private receipt example."""

from __future__ import annotations

import base64
from collections.abc import Callable
from dataclasses import dataclass
import os
from pathlib import Path
import re
from typing import Any

ROOT = Path(__file__).resolve().parents[2]
MANAGER = "oss-platform-queue"
BROKER = "receipt-queue"
ROLES = ("broker", "publisher", "worker")
CLIENT_SOURCE = {
    "github.com/project-slug": "u-ways/oss-platform",
    "backstage.io/source-location": "url:https://github.com/u-ways/oss-platform/blob/main/examples/payments-receipts/receipt.py",
}
MANAGED = "app.kubernetes.io/managed-by"
ROLE = "oss-platform.dev/receipt-role"
TEAM = "oss-platform.dev/team"
NS_NAME = "kubernetes.io/metadata.name"
OC = "openchoreo.dev/"
Doc = dict[str, Any]


@dataclass(frozen=True)
class Cells:
    platform: str
    payments: str
    identities: tuple[str, ...] = ()

    @property
    def host(self) -> str:
        return f"{BROKER}.{self.platform}.svc.cluster.local"


def _identity(team: str) -> dict[str, str]:
    return {OC + "namespace": f"team-{team}", OC + "project": team, OC + "environment": "development"}


def discover(get: Callable[[str, str, str], Doc | None], listing: Callable[[str, str], list[Doc]]) -> Cells:
    """Use the binding and the namespace labels independently, including both owner UIDs."""
    namespaces = listing("namespaces", "")
    owners: list[str] = []

    def cell(team: str) -> str:
        cp = f"team-{team}"
        managed = {MANAGED: "oss-platform-teams", TEAM: team}
        (control,) = [n for n in namespaces if n["metadata"]["name"] == cp]
        (target,) = [n for n in namespaces if _identity(team).items() <= n["metadata"].get("labels", {}).items()]
        project = get("projects.openchoreo.dev", cp, team) or {}
        env = get("environments.openchoreo.dev", cp, "development") or {}
        (binding,) = [
            b for b in listing("projectreleasebindings.openchoreo.dev", cp)
            if b["spec"]["owner"]["projectName"] == team and b["spec"]["environment"] == "development"
        ]
        name: str = target["metadata"]["name"]
        marks = target["metadata"]["labels"]
        uids = {OC + "project-uid": project["metadata"]["uid"], OC + "environment-uid": env["metadata"]["uid"]}
        (by_uid,) = [n for n in namespaces if uids.items() <= n["metadata"].get("labels", {}).items()]
        status = binding["status"]
        generation = binding["metadata"]["generation"]
        ready = {c["type"] for c in status["conditions"] if c["status"] == "True" and c.get("observedGeneration") == generation}
        if (
            any(o["metadata"].get("deletionTimestamp") for o in (control, project, env, binding, target))
            or any(n["status"]["phase"] != "Active" for n in (control, target))
            or any(not managed.items() <= o["metadata"]["labels"].items() for o in (control, project, env))
            or any(o["metadata"]["namespace"] != cp for o in (project, env, binding))
            or project["metadata"]["name"] != team or env["metadata"]["name"] != "development"
            or control["metadata"]["labels"][OC + "control-plane"] != "true"
            or project["metadata"]["annotations"]["backstage.io/owner"] != f"group:default/{cp}"
            or project["spec"]["type"] != {"kind": "ClusterProjectType", "name": "team-project"}
            or env["spec"].get("isProduction", False) is not False
            or env["spec"]["dataPlaneRef"] != {"kind": "ClusterDataPlane", "name": "default"}
            or not {"Ready", "ResourcesReady"} <= ready or status["namespace"] != name
            or marks[NS_NAME] != name or marks[TEAM] != team
            or by_uid is not target
        ):
            raise ValueError
        owners.extend([target["metadata"]["uid"], *uids.values()])
        return name

    try:
        platform, payments = cell("platform"), cell("payments")
        if len(set(owners)) != 6 or not all(owners):
            raise ValueError
        return Cells(platform, payments, tuple(owners))
    except (KeyError, TypeError, ValueError, AttributeError) as error:
        raise ValueError("expected one ready, team-owned development cell each for Platform and Payments") from error


def labels(role: str) -> dict[str, str]:
    return {MANAGED: MANAGER, ROLE: role}


def _object(kind: str, namespace: str, name: str, **fields: Any) -> Doc:
    api = {"Deployment": "apps/v1", "NetworkPolicy": "networking.k8s.io/v1", "Component": OC + "v1alpha1", "Workload": OC + "v1alpha1"}
    metadata = {"name": name, "namespace": namespace, "labels": {MANAGED: MANAGER}}
    return {"apiVersion": api.get(kind, "v1"), "kind": kind, "metadata": metadata, **fields}


def grant(cells: Cells) -> Doc:
    peer = {
        "namespaceSelector": {"matchLabels": {NS_NAME: cells.payments, TEAM: "payments", **_identity("payments")}},
        "podSelector": {
            "matchLabels": {MANAGED: MANAGER},
            "matchExpressions": [{"key": ROLE, "operator": "In", "values": ["publisher", "worker"]}],
        },
    }
    return _object("NetworkPolicy", cells.platform, BROKER, spec={
        "podSelector": {"matchLabels": labels("broker")}, "policyTypes": ["Ingress"],
        "ingress": [{"from": [peer], "ports": [{"port": 4222, "protocol": "TCP"}]}],
    })


def _may_select(selector: Doc, pod: dict[str, str]) -> bool:
    # We only need to prove disjointness. The ReplicaSet adds a hash whose
    # value is unknown. Treat more complex selectors conservatively.
    if any(k != "pod-template-hash" and pod.get(k) != v for k, v in selector.get("matchLabels", {}).items()):
        return False
    return not any(e["operator"] in ("In", "Exists") and e["key"] not in pod for e in selector.get("matchExpressions", []))


def check_policies(cells: Cells, policies: list[Doc], clients: list[Doc] | None = None) -> None:
    """Policies add up. Require default deny and rule out overlapping ingress before installing."""
    expected = grant(cells)
    deny = False
    for policy in policies:
        meta, spec = policy["metadata"], policy["spec"]
        name = meta["name"]
        if meta["namespace"] != cells.platform or meta.get("deletionTimestamp"):
            raise ValueError("unexpected or terminating Platform network policy")
        if name == "deny-ingress-by-default":
            deny = spec == {"podSelector": {}, "policyTypes": ["Ingress"]}
        elif name == BROKER:
            if meta.get("labels") != expected["metadata"]["labels"] or spec != expected["spec"]:
                raise ValueError("unexpected receipt queue grant")
        elif spec.get("ingress"):
            if _may_select(spec["podSelector"], {**labels("broker"), "pod-template-hash": ""}):
                raise ValueError("an additional ingress policy may select the broker")
    if not deny:
        raise ValueError("expected deny-ingress-by-default")
    for policy in clients or []:
        spec = policy["spec"]
        if "Egress" in spec["policyTypes"] and any(_may_select(spec["podSelector"], labels(role)) for role in ("publisher", "worker")):
            raise ValueError("an egress policy may prevent the Payments clients reaching DNS or the broker")


def _pod(role: str, cells: Cells) -> Doc:
    broker = role == "broker"
    container: Doc = {
        "name": role, "image": os.environ["NATS_IMAGE" if broker else "TEAMS_CONTROLLER_IMAGE"], "imagePullPolicy": "IfNotPresent",
        "resources": {"requests": {"cpu": "20m", "memory": "64Mi"}, "limits": {"cpu": "500m", "memory": "256Mi"}},
        "securityContext": {"allowPrivilegeEscalation": False, "readOnlyRootFilesystem": True, "capabilities": {"drop": ["ALL"]}},
        "volumeMounts": [
            {"name": "tls", "mountPath": "/tls", "readOnly": True},
            {"name": "config", "mountPath": "/config" if broker else "/app", "readOnly": True},
        ],
    }
    volumes = [
        {"name": "tls", "secret": {"secretName": f"receipt-{role}-tls", "defaultMode": 0o440}},
        {"name": "config", "configMap": {"name": BROKER if broker else "receipt-clients"}},
    ]
    if broker:
        container.update(args=["-c", "/config/nats.conf"], ports=[{"containerPort": 4222, "protocol": "TCP"}])
    else:
        container.update(
            command=["python3", "-B", "/app/receipt.py"],
            args=["publish" if role == "publisher" else "work", "--host", cells.host],
            env=[{"name": "PYTHONPATH", "value": "/app/nats.whl"}],
        )
    if role != "publisher":
        volumes.append({"name": "data", "persistentVolumeClaim": {"claimName": "receipt-queue-data" if broker else "receipt-results"}})
        container["volumeMounts"].append({"name": "data", "mountPath": "/data" if broker else "/results"})
    return {
        "automountServiceAccountToken": False, "enableServiceLinks": False,
        "securityContext": {
            "runAsNonRoot": True, "runAsUser": 65532, "runAsGroup": 65532, "fsGroup": 65532, "seccompProfile": {"type": "RuntimeDefault"},
        },
        "containers": [container], "volumes": volumes,
    }


def client(cells: Cells, role: str, request_id: str | None = None, interrupt: bool = False) -> Doc:
    if role not in ("publisher", "worker") or (interrupt and role != "worker"):
        raise ValueError("expected a receipt publisher or worker")
    spec = {**_pod(role, cells), "restartPolicy": "Never", "activeDeadlineSeconds": 90}
    pod = _object("Pod", cells.payments, f"receipt-{role}", spec=spec)
    pod["metadata"]["labels"] = labels(role)
    args = pod["spec"]["containers"][0]["args"]
    if request_id is not None:
        if role != "publisher" or not re.fullmatch(r"receipt-[0-9a-f]{16}", request_id):
            raise ValueError("invalid receipt ID")
        args.extend(["--id", request_id])
    if interrupt:
        args.append("--interrupt")
    return pod


def _register(cells: Cells, role: str) -> list[Doc]:
    """Describe the actual containers. No OpenChoreo release or binding owns these pods."""
    broker = role == "broker"
    project = "platform" if broker else "payments"
    name = BROKER if broker else f"receipt-{role}"
    cp = f"team-{project}"
    component = _object("Component", cp, name, spec={
        "owner": {"projectName": project}, "autoDeploy": False,
        "componentType": {"kind": "ClusterComponentType", "name": "deployment/service" if broker else "deployment/worker"},
    })
    component["metadata"]["labels"][OC + "project"] = project
    component["metadata"]["annotations"] = {"backstage.io/owner": f"group:default/{cp}", "oss-platform.dev/contract": "payment-receipts"}
    if not broker:
        component["metadata"]["annotations"].update(CLIENT_SOURCE)
    runtime = _pod(role, cells)["containers"][0]
    container = {k: runtime[k] for k in ("image", "command", "args") if k in runtime}
    workload = _object("Workload", cp, f"{name}-workload", spec={
        "owner": {"componentName": name, "projectName": project}, "container": container,
    })
    workload["metadata"]["labels"].update({OC + "component": name, OC + "project": project})
    if broker:
        workload["spec"]["endpoints"] = {"nats": {"type": "TCP", "port": 4222}}
    else:
        container["env"] = [{"key": e["name"], "value": e["value"]} for e in runtime["env"]]
    return [component, workload]


def registrations(cells: Cells) -> list[Doc]:
    return [item for role in ROLES for item in _register(cells, role)]


def render(cells: Cells, credentials: dict[str, dict[str, str]]) -> list[Doc]:
    """The operator supplies base64 files per role, or empty mappings for a preview."""
    app = ROOT / "examples/payments-receipts"
    wheel = (ROOT / ".tools/queue/nats.whl").read_bytes()
    items = [
        grant(cells),
        _object("ConfigMap", cells.platform, BROKER, data={"nats.conf": (ROOT / "platform/queue/nats.conf").read_text()}),
        _object("ConfigMap", cells.payments, "receipt-clients", binaryData={"nats.whl": base64.b64encode(wheel).decode()},
                data={name: (app / name).read_text() for name in ("receipt.py", "contract.py", "asyncapi.yaml")}),
    ]
    for role in ROLES:
        data = credentials[role]
        if data and set(data) != {"ca.crt", f"{role}.crt", f"{role}.key"}:
            raise ValueError("unexpected receipt certificate files")
        ns = cells.platform if role == "broker" else cells.payments
        items.append(_object("Secret", ns, f"receipt-{role}-tls", type="Opaque", data=data))
    for ns, name in ((cells.platform, "receipt-queue-data"), (cells.payments, "receipt-results")):
        items.append(_object("PersistentVolumeClaim", ns, name, spec={
            "accessModes": ["ReadWriteOnce"], "storageClassName": "local-path", "resources": {"requests": {"storage": "128Mi"}},
        }))
    items.append(_object("Service", cells.platform, BROKER, spec={
        "type": "ClusterIP", "selector": labels("broker"), "ports": [{"name": "nats", "port": 4222, "targetPort": 4222, "protocol": "TCP"}],
    }))
    items.append(_object("Deployment", cells.platform, BROKER, spec={
        "replicas": 1, "strategy": {"type": "Recreate"}, "selector": {"matchLabels": labels("broker")},
        "template": {"metadata": {"labels": labels("broker")}, "spec": _pod("broker", cells)},
    }))
    return items + registrations(cells)


RUNNER = "receipt-try-out"
CONTROL = "openchoreo-control-plane"
BACKSTAGE = {
    "app.kubernetes.io/component": "backstage", "app.kubernetes.io/instance": CONTROL,
    "app.kubernetes.io/name": CONTROL, "openchoreo.dev/plane": "controlplane",
}


def runner_policy(cells: Cells) -> Doc:
    return _object("NetworkPolicy", cells.payments, RUNNER, spec={
        "podSelector": {"matchLabels": labels("runner")}, "policyTypes": ["Ingress", "Egress"],
        "ingress": [{
            "from": [{"namespaceSelector": {"matchLabels": {NS_NAME: CONTROL, MANAGED: "oss-platform"}},
                      "podSelector": {"matchLabels": BACKSTAGE}}],
            "ports": [{"port": 8080, "protocol": "TCP"}],
        }],
    })


def check_runner_policies(cells: Cells, policies: list[Doc]) -> None:
    expected = runner_policy(cells)
    pod = {**labels("runner"), "pod-template-hash": ""}
    default_deny = False
    for policy in policies:
        meta, spec = policy["metadata"], policy["spec"]
        if meta["namespace"] != cells.payments or meta.get("deletionTimestamp"):
            raise ValueError("unexpected or terminating Payments network policy")
        if meta["name"] == "deny-ingress-by-default":
            default_deny = spec == {"podSelector": {}, "policyTypes": ["Ingress"]}
        elif meta["name"] == RUNNER:
            if meta.get("labels") != expected["metadata"]["labels"] or spec != expected["spec"]:
                raise ValueError("unexpected receipt runner policy")
        elif (spec.get("ingress") or spec.get("egress")) and _may_select(spec["podSelector"], pod):
            raise ValueError("an additional policy may grant access to or from the receipt runner")
    if not default_deny:
        raise ValueError("expected deny-ingress-by-default in Payments")


def runner(cells: Cells) -> list[Doc]:
    """Keep Try Out off the shared channel and the application volume, even on restart."""
    app = ROOT / "examples/payments-receipts"
    data = {name: (app / name).read_text() for name in ("receipt.py", "contract.py", "asyncapi.yaml")}
    data.update({name: (ROOT / "platform/queue" / name).read_text() for name in ("try_out.py", "try-out.conf")})
    binary = {"nats.whl": base64.b64encode((ROOT / ".tools/queue/nats.whl").read_bytes()).decode("ascii")}
    ns = cells.payments
    selector = labels("runner")
    port = {"name": "http", "port": 8080, "targetPort": 8080, "protocol": "TCP"}
    common = {
        "imagePullPolicy": "IfNotPresent",
        "resources": {"requests": {"cpu": "20m", "memory": "64Mi"}, "limits": {"cpu": "500m", "memory": "256Mi"}},
        "securityContext": {"allowPrivilegeEscalation": False, "readOnlyRootFilesystem": True, "capabilities": {"drop": ["ALL"]}},
        "volumeMounts": [{"name": "app", "mountPath": "/app", "readOnly": True}, {"name": "scratch", "mountPath": "/tmp"}],
    }
    pod = {
        "automountServiceAccountToken": False, "enableServiceLinks": False,
        "securityContext": {
            "runAsNonRoot": True, "runAsUser": 65532, "runAsGroup": 65532, "fsGroup": 65532, "seccompProfile": {"type": "RuntimeDefault"},
        },
        "volumes": [{"name": "app", "configMap": {"name": RUNNER}},
                    {"name": "scratch", "emptyDir": {"medium": "Memory", "sizeLimit": "16Mi"}}],
        "containers": [
            {**common, "name": "nats", "image": os.environ["NATS_IMAGE"], "args": ["-c", "/app/try-out.conf"]},
            {**common, "name": "adapter", "image": os.environ["TEAMS_CONTROLLER_IMAGE"],
             "command": ["python3", "-B", "/app/try_out.py"], "env": [{"name": "PYTHONPATH", "value": "/app/nats.whl"}],
             "ports": [{"containerPort": 8080, "name": "http", "protocol": "TCP"}],
             "readinessProbe": {"httpGet": {"path": "/health", "port": 8080}, "periodSeconds": 5, "timeoutSeconds": 3}},
        ],
    }
    return [
        runner_policy(cells),
        _object("ConfigMap", ns, RUNNER, data=data, binaryData=binary, immutable=True),
        _object("Deployment", ns, RUNNER, spec={
            "replicas": 1, "strategy": {"type": "Recreate"}, "selector": {"matchLabels": selector},
            "template": {"metadata": {"labels": selector}, "spec": pod},
        }),
        _object("Service", ns, RUNNER, spec={"type": "ClusterIP", "selector": selector, "ports": [port]}),
        _object("Service", CONTROL, RUNNER, spec={
            "type": "ExternalName", "externalName": f"{RUNNER}.{ns}.svc.cluster.local", "ports": [port],
        }),
    ]
