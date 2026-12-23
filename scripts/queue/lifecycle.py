"""Install, inspect, exercise or withdraw only the private development receipt example."""

from __future__ import annotations

import base64
import hashlib
import json
import os
from pathlib import Path
import re
import secrets
import subprocess
import sys
import tempfile

import certificates
from cluster import BUNDLE, SOURCE, Cluster, Refused, key, wait_for
import contract
from credentials import derived_files
import manifests as m

MARK = "oss-platform.dev/receipt-installation"
POLICIES = "networkpolicies.networking.k8s.io"
PVC = "PersistentVolumeClaim"
APP = "receipt-clients"


def encode(raw):
    return base64.b64encode(raw).decode("ascii")


def credentials(cells):
    with tempfile.TemporaryDirectory() as work:
        directory = Path(work)
        certificates.generate(directory, cells.host)
        return {"host": cells.host, "identities": cells.identities, "files": {p.name: encode(p.read_bytes()) for p in directory.iterdir()}}


def contains(actual, expected):
    """Ignore server defaults. Do not ignore extra containers, mounts, ports or policy peers."""
    if isinstance(expected, dict):
        return isinstance(actual, dict) and all(k in actual and contains(actual[k], v) for k, v in expected.items())
    if isinstance(expected, list):
        return isinstance(actual, list) and len(expected) == len(actual) and all(
            contains(a, b) for a, b in zip(actual, expected, strict=True)
        )
    return type(actual) is type(expected) and actual == expected


def reconcile_action(actual, desired):
    """Allow the client code update or missing client source links. Reject other drift."""
    resource, namespace, name = key(desired)
    meta = actual["metadata"]
    required = desired["metadata"]
    annotations = required.get("annotations", {})
    missing = [k for k in m.CLIENT_SOURCE if k in annotations and k not in meta.get("annotations", {})]
    if missing:
        required = {**required, "annotations": {k: v for k, v in annotations.items() if k not in missing}}
    if (meta.get("deletionTimestamp") or meta.get("ownerReferences") or not contains(actual, {
        "apiVersion": desired["apiVersion"], "kind": desired["kind"], "metadata": required,
    })):
        raise Refused(f"conflicting {resource} {namespace}/{name}")
    kind, spec = desired["kind"], actual.get("spec", {})
    valid = True
    if kind in ("Secret", "ConfigMap"):
        valid = all(actual.get(k) == desired.get(k) for k in ("data", "binaryData", "type"))
        if not valid and kind == "ConfigMap" and name == APP and not actual.get("immutable"):
            return "update"
    elif kind in ("Component", "Workload"):
        live = dict(spec)
        if kind == "Component":
            live.setdefault("autoDeploy", False)
        valid = live == desired["spec"]
    else:
        valid = contains(spec, desired["spec"])
        if kind == "Service":
            valid = valid and not spec.get("externalIPs") and spec["selector"] == desired["spec"]["selector"]
        if kind == "Deployment":
            template = spec["template"]
            pod = template["spec"]
            container = pod["containers"][0]
            valid = (valid and template["metadata"]["labels"] == m.labels("broker") and
                     not any(pod.get(k) for k in ("hostNetwork", "hostPID", "hostIPC", "initContainers", "hostAliases")) and
                     not any(container.get(k) for k in ("command", "env", "envFrom", "lifecycle")) and
                     not container["ports"][0].get("hostPort") and
                     container["securityContext"] == desired["spec"]["template"]["spec"]["containers"][0]["securityContext"])
        if kind == "NetworkPolicy":
            valid = spec == desired["spec"]
    if not valid:
        raise Refused(f"unexpected configuration of {resource} {namespace}/{name}")
    return "annotate" if missing else "keep"


def dependants(cluster, cells, withdrawing=None):
    # OpenChoreo's Component finaliser deletes matching children. A release, run
    # or another Workload is outside this example even if its parent is ours.
    for namespace, names in (("team-platform", {m.BROKER}), ("team-payments", {"receipt-publisher", "receipt-worker"})):
        for kind in ("workloads", "componentreleases", "releasebindings", "workflowruns"):
            for row in cluster.listing(f"{kind}.openchoreo.dev", namespace):
                meta, spec = row["metadata"], row["spec"]
                child = (spec.get("owner") or {}).get("componentName")
                if kind == "workflowruns":
                    child = meta.get("labels", {}).get("openchoreo.dev/component")
                if child in names and (child == withdrawing or kind != "workloads" or meta["name"] != f"{child}-workload"):
                    raise Refused(f"unrelated {kind} depend on {namespace}/{child}")
    for pod in cluster.listing("pods", cells.payments):
        meta = pod["metadata"]
        if meta["name"] in ("receipt-publisher", "receipt-worker") or any(
            m.labels(role).items() <= meta.get("labels", {}).items() for role in ("publisher", "worker")
        ):
            raise Refused("a receipt client already exists, wait for it to finish")


def broker_pod(cluster, cells, deployment):
    return managed_pod(cluster, cells.platform, "broker", deployment)


def managed_pod(cluster, namespace, role, deployment):
    def controlled(obj, parent):
        return bool(parent) and any(owner.get("controller") and owner["uid"] == parent["metadata"]["uid"]
                                    for owner in obj["metadata"].get("ownerReferences", []))

    found = []
    for pod in cluster.listing("pods", namespace):
        meta = pod["metadata"]
        if not m.labels(role).items() <= meta.get("labels", {}).items():
            continue
        owners = [o for o in meta.get("ownerReferences", []) if o["kind"] == "ReplicaSet" and o.get("controller")]
        rs = cluster.get("replicasets.apps", namespace, owners[0]["name"]) if len(owners) == 1 else None
        if (not controlled(pod, rs) or not controlled(rs, deployment) or
                set(meta["labels"]) - {*m.labels(role), "pod-template-hash"}):
            raise Refused(f"the {role} Service selects a foreign pod")
        if not meta.get("deletionTimestamp") and any(
            c["type"] == "Ready" and c["status"] == "True" for c in pod.get("status", {}).get("conditions", [])
        ):
            found.append(meta["name"])
    if len(found) > 1:
        raise Refused(f"the {role} Service selects several ready pods")
    return found[0] if found else None


class Queue:
    def __init__(self, cluster):
        self.cluster = cluster
        try:
            self.cells = cells = m.discover(cluster.get, cluster.listing)
            m.check_policies(cells, cluster.listing(POLICIES, cells.platform), cluster.listing(POLICIES, cells.payments))
        except ValueError as problem:
            raise Refused(str(problem)) from problem
        dependants(cluster, cells)
        self.source = source = cluster.get(*SOURCE)
        if not source or source["metadata"]["labels"].get(m.MANAGED) != "oss-platform" or source["metadata"].get("deletionTimestamp"):
            raise Refused("missing or foreign platform credential source")
        bundle = source["data"].get(BUNDLE)
        self.files = {}
        if bundle:
            material = json.loads(base64.b64decode(bundle, validate=True))
            if material["host"] != cells.host or material["identities"] != list(cells.identities):
                raise Refused("credential source belongs to a different development cell")
            self.files = material["files"]
            if not all(self.files.get(k) for k in ("ca.crt", "operator.crt", "operator.key")):
                raise Refused("missing receipt credentials")
        self.current = {}
        self.actions = {}
        self.items = self.render()
        for obj in self.items:
            identity = key(obj)
            previous = cluster.get(*identity)
            if previous is None:
                action = "create"
            else:
                if not self.files:
                    raise Refused(f"cannot adopt {identity[1]}/{identity[2]} without an installation")
                action = reconcile_action(previous, obj)
                self.current[identity] = previous
            self.actions[identity] = action
        self.broker = self.current.get(("deployments.apps", cells.platform, m.BROKER))
        self.pod = broker_pod(cluster, cells, self.broker)
        if self.broker and any(obj["kind"] == PVC and key(obj) not in self.current for obj in self.items):
            raise Refused("the queue or worker has lost its original storage")
        print(f"Development only. Platform {cells.platform}, Payments {cells.payments}.")

    def render(self):
        objects = m.render(self.cells, {role: derived_files(BUNDLE, role, self.files) if self.files else {} for role in m.ROLES})
        if self.files:
            stamp = hashlib.sha256(self.files["ca.crt"].encode()).hexdigest()
            for obj in objects:
                annotations = obj["metadata"].setdefault("annotations", {})
                annotations[MARK] = stamp
                if obj["kind"] == "Secret":
                    annotations["oss-platform.dev/derived-from"] = "/".join(SOURCE[1:])
        return objects

    def install(self, apply):
        if self.cluster.catalogue()["collision"]:
            raise Refused("payment-receipts already belongs to another catalogue source")
        for (resource, namespace, name), action in self.actions.items():
            print(f"{action} {resource} {namespace}/{name}")
        if not apply:
            print("Dry run. No changes made.")
            return
        source_only = set(self.actions.values()) - {"keep"} == {"annotate"}
        if source_only:
            self.status()  # Verify the existing stream and consumer without provisioning either.
        if not self.files:
            material = credentials(self.cells)
            self.cluster.patch(self.source, {"op": "add", "path": f"/data/{BUNDLE}", "value": encode(json.dumps(material).encode())})
            self.files = material["files"]
        for obj in self.render():
            identity = key(obj)
            action = self.actions[identity]
            if action == "create":
                self.cluster.create(obj)
            elif action == "update":
                self.cluster.patch(self.current[identity], *[
                    {"op": "add", "path": f"/{field}", "value": obj[field]} for field in ("data", "binaryData")
                ])
            elif action == "annotate":
                previous = self.current[identity]
                self.cluster.patch(previous, *[
                    {"op": "add", "path": "/metadata/annotations/" + k.replace("/", "~1"), "value": v}
                    for k, v in m.CLIENT_SOURCE.items() if k not in previous["metadata"]["annotations"]
                ])
            if obj["kind"] == "Deployment" and not source_only:
                self.broker = self.cluster.get(*identity)
                self.pod = wait_for("the receipt broker", lambda: broker_pod(self.cluster, self.cells, self.broker))
                wait_for("broker TLS and the exact stream and consumer configuration", self.provision, timeout=30)
        print("Check the next full catalogue import with just verify-queue.")

    def provision(self):
        # A running container can precede a listening TLS socket or JetStream
        # recovery. Provision is idempotent even if the previous reply was lost.
        try:
            return self.status("provision")
        except Refused:
            return None

    def status(self, mode="status"):
        if not self.pod:
            raise Refused("no verified ready broker, stored work is unknown")
        counts = self.cluster.admin(mode, self.cells, self.pod, self.files)
        keys = ("stored", "pending", "unacked", "redelivered")
        if any(type(counts.get(k)) is not int or counts[k] < 0 for k in keys):
            raise Refused("unknown receipt counts")
        print(" ".join(f"{k}={counts[k]}" for k in keys))
        return counts

    def verify(self, catalogue):
        if any(action != "keep" for action in self.actions.values()):
            raise Refused("incomplete or out-of-date installation, preview just install-queue --dry-run")
        for obj in self.current.values():
            if obj["kind"] == "Component" and not any(
                c["type"] == "Ready" and c["status"] == "True" and c.get("observedGeneration") == obj["metadata"]["generation"]
                for c in obj.get("status", {}).get("conditions", [])
            ):
                raise Refused("a receipt Component is not validated by OpenChoreo")
        counts = self.status()
        if catalogue:
            result = self.cluster.catalogue()
            if result["collision"] or result["digest"] != hashlib.sha256(contract.DOCUMENT.read_bytes()).hexdigest():
                raise Refused("receipt API unavailable, stale or conflicting. Check the enhanced portal and its next full import")
            print("Payment receipts matches the application file, owners, provider, consumer and Platform dependency.")
        return counts

    def remove(self, apply, storage):
        if any(self.cluster.get(*key(obj)) for obj in m.runner(self.cells)):
            raise Refused("withdraw the receipt runner before removing the queue")
        active = [obj for obj in self.current.values() if obj["kind"] != PVC]
        if not active:
            if storage and self.current:
                raise Refused("reinstall to verify the retained queue before deleting storage")
            print("No active example. Any retained claims and credentials stay in place.")
            return
        counts = self.status()
        print("Delete both claims and the queue credential set." if storage else "Retain both claims and the queue credential set.")
        if any(counts[k] for k in ("stored", "pending", "unacked")):
            if apply:
                raise Refused("stored work remains, drain it before removal")
            print("Removal blocked by stored work.")
        if not apply:
            print("Dry run. No changes made.")
            return
        grant = self.current.get(key(m.grant(self.cells)))
        if grant:
            self.cluster.delete(grant)
        # The only clients are one-shot Pods. Check again after closing ingress.
        dependants(self.cluster, self.cells)
        counts = self.status()
        if any(counts[k] for k in ("stored", "pending", "unacked")):
            raise Refused("work arrived during removal, reinstall the grant and drain")
        for obj in reversed(active):
            if obj is not grant:
                self.withdraw(obj)
        if storage:
            for obj in self.current.values():
                if obj["kind"] == PVC:
                    self.withdraw(obj)
            self.cluster.patch(self.source, {"op": "remove", "path": f"/data/{BUNDLE}"})
        print("Removed the receipt example. The next full catalogue import withdraws its API.")

    def withdraw(self, previous):
        # Removing a Workload can change its Component status. Check the fresh
        # revision against the original identity and spec before conditional deletion.
        if previous["kind"] == "Component":
            dependants(self.cluster, self.cells, previous["metadata"]["name"])
        current = self.cluster.get(*key(previous))
        if (not current or current["metadata"]["uid"] != previous["metadata"]["uid"] or
                current.get("spec") != previous.get("spec") or current.get("data") != previous.get("data") or
                current.get("binaryData") != previous.get("binaryData")):
            raise Refused("receipt resource changed during removal")
        reconcile_action(current, next(obj for obj in self.items if key(obj) == key(previous)))
        self.cluster.delete(current)

    def publish(self, request_id):
        client = m.client(self.cells, "publisher", request_id)
        print(f"Submitting {request_id}", flush=True)
        try:
            success, output = self.cluster.run(client)
        except (Refused, OSError, subprocess.SubprocessError):
            raise Refused(f"storage unconfirmed for {request_id}") from None
        if not success or not re.fullmatch(rf"(queued|already accepted) {request_id} sequence=[1-9][0-9]*", output):
            reason = "rejected" if output.startswith(f"rejected {request_id} by JetStream") else "storage unconfirmed"
            raise Refused(f"{reason} for {request_id}")
        print(output)

    def work(self, interrupt=False, expected=None):
        success, output = self.cluster.run(m.client(self.cells, "worker", interrupt=interrupt))
        if not success and re.fullmatch(r"invalid receipt sequence=[1-9][0-9]* delivery=[1-3]", output):
            raise Refused(output)
        if not success and output == "no delivery confirmed within five seconds":
            raise Refused(output)
        if interrupt:
            valid = not success and sorted(output.splitlines()) == [
                "interrupted before acknowledgement", f"processed {expected} delivery=1",
            ]
        else:
            valid = success and re.fullmatch(r"(processed|duplicate) (receipt-[0-9a-f]{16}) delivery=[1-3]\nacknowledged \2", output)
            if expected:
                valid = valid and output == f"duplicate {expected} delivery=2\nacknowledged {expected}"
        if not valid:
            raise Refused("worker result unconfirmed, inspect the queue counts")
        print(output)

    def prove(self):
        if self.verify(False)["stored"]:
            raise Refused("the proof requires an empty queue")
        request_id = "receipt-" + secrets.token_hex(8)
        self.publish(request_id)
        counts = self.status()
        if (counts["stored"], counts["pending"], counts["unacked"]) != (1, 1, 0):
            raise Refused("offline-worker delivery unconfirmed")
        self.work(True, request_id)
        self.work(False, request_id)
        counts = self.status()
        if any(counts[k] for k in ("stored", "pending", "unacked")):
            raise Refused("stored work remains after acknowledgement")


def main(args):
    contract.load()
    if args == ["plan"]:
        cells = m.Cells("platform-development", "payments-development")
        print("Offline preview with illustrative cell names. No credentials generated.")
        for obj in m.render(cells, {role: {} for role in m.ROLES}):
            resource, namespace, name = key(obj)
            print(f"{resource} {namespace}/{name}")
        print("TCP 4222 from receipt-publisher and receipt-worker only. Neither client runs until requested.")
        return
    queue = Queue(Cluster())
    if args[0] == "install":
        queue.install("--apply" in args)
    elif args[0] == "remove":
        queue.remove("--apply" in args, "--delete-storage" in args)
    elif args[0] == "verify":
        queue.verify("--broker-only" not in args)
    elif args == ["run", "prove"]:
        queue.prove()
    else:
        queue.verify(False)
        if args[1] == "publish":
            queue.publish(args[2] if len(args) == 3 else "receipt-" + secrets.token_hex(8))
        else:
            queue.work()


if __name__ == "__main__":
    os.umask(0o077)
    try:
        main(sys.argv[1:])
    except Refused as error:
        sys.exit(f"receipt queue refused: {error}")
    except (KeyError, TypeError, AttributeError, OSError, ValueError, subprocess.SubprocessError) as error:
        sys.exit(f"cannot verify receipt configuration or targets ({type(error).__name__})")
