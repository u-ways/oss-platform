"""Reconcile only the isolated Try Out adapter, its loopback broker and private route."""

from __future__ import annotations

import hashlib
import json
import os
import subprocess
import sys

from cluster import Cluster, Refused, key, wait_for
import contract
from lifecycle import MARK, POLICIES, Queue, contains, managed_pod
import manifests as m


def check_object(current, desired):
    kind = desired["kind"]
    meta = current["metadata"]
    if meta.get("deletionTimestamp") or meta.get("ownerReferences") or not contains(current, desired):
        raise Refused(f"conflicting runner {kind} in {desired['metadata']['namespace']}")
    if kind == "NetworkPolicy" and current["spec"] != desired["spec"]:
        raise Refused("unexpected runner network policy")
    if kind == "Service":
        spec = current["spec"]
        if (spec.get("selector") != desired["spec"].get("selector") or spec.get("externalIPs") or
                spec.get("externalName") != desired["spec"].get("externalName") or spec["ports"][0].get("nodePort")):
            raise Refused("unexpected runner service")
    if kind == "ConfigMap" and any(current.get(k) != desired[k] for k in ("data", "binaryData")):
        raise Refused("unexpected runner source")
    if kind == "Deployment":
        template = current["spec"]["template"]
        pod = template["spec"]
        expected = desired["spec"]["template"]["spec"]["containers"]
        if (template["metadata"]["labels"] != m.labels("runner") or
                any(pod.get(k) for k in ("hostNetwork", "hostPID", "hostIPC", "initContainers", "hostAliases"))):
            raise Refused("unexpected runner pod")
        for container, original in zip(pod["containers"], expected, strict=True):
            if (any(container.get(k) != original.get(k) for k in ("command", "args", "env", "envFrom", "lifecycle", "securityContext"))
                    or any(port.get("hostPort") for port in container.get("ports", []))):
                raise Refused("unexpected runner container")


class Runner:
    def __init__(self, cluster):
        self.cluster = cluster
        try:
            self.cells = cells = m.discover(cluster.get, cluster.listing)
            m.check_runner_policies(cells, cluster.listing(POLICIES, cells.payments))
        except ValueError as problem:
            raise Refused(str(problem)) from problem
        stamp = hashlib.sha256(json.dumps(cells.identities).encode()).hexdigest()
        self.items = m.runner(cells)
        self.current = {}
        for obj in self.items:
            obj["metadata"]["annotations"] = {MARK: stamp}
            previous = cluster.get(*key(obj))
            if previous:
                check_object(previous, obj)
                self.current[key(obj)] = previous
        self.deployment = self.current.get(("deployments.apps", cells.payments, m.RUNNER))
        self.pod()
        print(f"Development only. Private runner in {cells.payments}.")

    def pod(self):
        return managed_pod(self.cluster, self.cells.payments, "runner", self.deployment)

    def preflight(self):
        namespace = self.cluster.get("namespaces", "", m.CONTROL)
        portal = self.cluster.get("deployments.apps", m.CONTROL, "backstage")
        if (not namespace or namespace["metadata"].get("deletionTimestamp") or not portal or
                portal["metadata"].get("deletionTimestamp") or
                not contains(namespace["metadata"]["labels"], {m.NS_NAME: m.CONTROL, m.MANAGED: "oss-platform"}) or
                not contains(portal["spec"]["template"]["metadata"]["labels"], m.BACKSTAGE)):
            raise Refused("expected the platform Backstage deployment and namespace")
        queue = Queue(self.cluster)
        if queue.cells != self.cells:
            raise Refused("development cells changed during verification")
        queue.verify(True)

    def check_health(self):
        try:
            return self.cluster.runner_health() == {
                "environment": "development", "digest": hashlib.sha256(contract.DOCUMENT.read_bytes()).hexdigest(),
            }
        except Refused:
            return False

    def install(self, apply):
        self.preflight()
        for obj in self.items:
            action = "keep" if key(obj) in self.current else "create"
            print(action, *key(obj))
            if apply:
                if action == "create":
                    self.current[key(obj)] = self.cluster.create(obj)
                    check_object(self.current[key(obj)], obj)
                if obj["kind"] == "Deployment":
                    self.deployment = self.current[key(obj)]
                    wait_for("the isolated receipt runner", self.pod)
        if not apply:
            print("Dry run. No changes made.")
            return
        wait_for("private Backstage connection to the receipt runner", self.check_health, timeout=45)
        print("Receipt runner ready in Payments development.")

    def verify(self):
        self.preflight()
        if len(self.current) != len(self.items) or not self.pod() or not self.check_health():
            raise Refused("receipt runner incomplete, unhealthy or unreachable from Backstage")
        print("Verified development target, network policy, private broker and contract digest.")

    def remove(self, apply):
        # Withdraw the alias first. The restrictive policy stays until the Pod is gone.
        for obj in reversed(self.current.values()):
            print("remove", *key(obj))
            if apply:
                self.cluster.delete(obj)
        print("Receipt runner withdrawn." if apply else "Dry run. No changes made.")


if __name__ == "__main__":
    os.umask(0o077)
    try:
        contract.load()
        runner = Runner(Cluster())
        if sys.argv[1] == "runner-install":
            runner.install(sys.argv[2] == "--apply")
        elif sys.argv[1] == "runner-remove":
            runner.remove(sys.argv[2] == "--apply")
        elif sys.argv[1:] == ["runner-verify"]:
            runner.verify()
        else:
            raise Refused("unknown receipt runner command")
    except Refused as error:
        sys.exit(f"receipt runner refused: {error}")
    except (KeyError, TypeError, AttributeError, OSError, ValueError, subprocess.SubprocessError) as error:
        sys.exit(f"cannot verify receipt runner or targets ({type(error).__name__})")
