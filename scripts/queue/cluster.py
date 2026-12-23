"""Narrow kubectl transport. Never echo command output, credentials or submitted manifests."""

from __future__ import annotations

import base64
import json
import os
from pathlib import Path
import re
import selectors
import subprocess
import sys
import tempfile
import time

from manifests import CONTROL, ROOT, RUNNER

SOURCE = ("secrets", "oss-platform-system", "openchoreo-credentials")
BUNDLE = "receipt-queue-tls"
RESOURCES = {
    "NetworkPolicy": "networkpolicies.networking.k8s.io", "ConfigMap": "configmaps", "Secret": "secrets",
    "PersistentVolumeClaim": "persistentvolumeclaims", "Service": "services", "Deployment": "deployments.apps",
    "Component": "components.openchoreo.dev", "Workload": "workloads.openchoreo.dev", "Pod": "pods",
}


class Refused(Exception):
    """Safe to show to the operator."""


def key(obj):
    meta = obj["metadata"]
    return RESOURCES[obj["kind"]], meta["namespace"], meta["name"]


def kubectl(*args, body=None, timeout=60):
    result = subprocess.run(["kubectl", *args], input=json.dumps(body) if body is not None else "",
                            capture_output=True, text=True, timeout=timeout)
    if result.returncode:
        raise Refused(f"kubectl {args[0]} failed, check access and resource versions")
    return result.stdout


def wait_for(what, probe, timeout=180):
    end = time.monotonic() + timeout
    while time.monotonic() < end:
        result = probe()
        if result:
            return result
        time.sleep(1)
    raise Refused(f"timed out waiting for {what}")


class Cluster:
    def get(self, resource, namespace, name):
        raw = kubectl("get", resource, name, "-n", namespace, "-o", "json", "--ignore-not-found")
        return json.loads(raw) if raw.strip() else None

    def listing(self, resource, namespace):
        scope = ["-n", namespace] if namespace else []
        return json.loads(kubectl("get", resource, *scope, "-o", "json"))["items"]

    def create(self, obj):
        return json.loads(kubectl("create", "-f", "-", "-o", "json", body=obj))

    def patch(self, obj, *operations):
        resource, namespace, name = key(obj)
        tests = [{"op": "test", "path": "/metadata/resourceVersion", "value": obj["metadata"]["resourceVersion"]}]
        kubectl("patch", resource, name, "-n", namespace, "--type=json", "--patch-file=/dev/stdin", body=[*tests, *operations])

    def delete(self, obj):
        # The ordinary 'kubectl delete NAME' can race with a replacement. Submit
        # DeleteOptions to the same API with both identity and revision guarded.
        resource, namespace, name = key(obj)
        version = obj["apiVersion"]
        prefix = "api" if version == "v1" else "apis"
        path = f"/{prefix}/{version}/namespaces/{namespace}/{resource.split('.')[0]}/{name}"
        preconditions = {field: obj["metadata"][field] for field in ("uid", "resourceVersion")}
        kubectl("delete", "--raw", path, "-f", "-", body={
            "kind": "DeleteOptions", "apiVersion": "v1", "preconditions": preconditions, "propagationPolicy": "Foreground",
        })
        wait_for(f"removal of {namespace}/{name}", lambda: self.get(*key(obj)) is None)

    def runner_health(self):
        # Check the same private DNS path used by the portal. Do not send a test message.
        url = f"http://{RUNNER}.{CONTROL}.svc.cluster.local:8080/health"
        script = """
fetch(process.argv[1], { redirect: 'error', signal: AbortSignal.timeout(4000) })
  .then(async response => {
    const size = Number(response.headers.get('content-length'))
    if (!response.ok || !Number.isInteger(size) || size < 1 || size > 256 ||
        response.headers.has('content-encoding')) process.exit(1)
    const { environment, digest } = await response.json()
    console.log(JSON.stringify({ environment, digest }))
  }).catch(() => process.exit(1))
"""
        return json.loads(kubectl("exec", "-n", CONTROL, "deployment/backstage", "--", "node", "-e", script, url, timeout=10))

    def catalogue(self):
        # Use the same read-only SQLite path as verify-teams. Return only the
        # ownership checks, relation checks and hash of the reviewed definition.
        query = (Path(__file__).with_name("catalogue.cjs")).read_text()
        query += "\nconsole.log(JSON.stringify(readReceiptCatalogue()))"
        return json.loads(kubectl("exec", "-n", "openchoreo-control-plane", "deployment/backstage", "--", "node", "-e", query))

    def run(self, pod):
        resource, namespace, name = key(pod)
        uid = self.create(pod)["metadata"]["uid"]

        def finished():
            current = self.get(resource, namespace, name)
            if not current or current["metadata"]["uid"] != uid:
                raise Refused(f"{name} disappeared or changed")
            return current if current.get("status", {}).get("phase") in ("Succeeded", "Failed") else None

        try:
            final = wait_for(name, finished, timeout=120)
            output = kubectl("logs", name, "-n", namespace, "--limit-bytes=512")
            return final["status"]["phase"] == "Succeeded", output.strip()
        finally:
            current = self.get(resource, namespace, name)
            if current and current["metadata"]["uid"] == uid:
                try:
                    self.delete(current)
                except Refused:
                    # Kubelet can update terminal status between GET and DELETE.
                    # Retry cleanup only, with both preconditions on the same Pod.
                    fresh = self.get(resource, namespace, name)
                    if fresh and fresh["metadata"]["uid"] == uid:
                        if (fresh.get("status", {}).get("phase") not in ("Succeeded", "Failed") or
                                fresh["metadata"]["resourceVersion"] == current["metadata"]["resourceVersion"]):
                            raise
                        self.delete(fresh)

    def admin(self, mode, cells, pod, files):
        # No admin Secret in either project. Connect only to the previously
        # verified Pod over a short-lived, ephemeral loopback forward.
        with tempfile.TemporaryDirectory() as tls:
            for filename in ("ca.crt", "operator.crt", "operator.key"):
                (Path(tls) / filename).write_bytes(base64.b64decode(files[filename], validate=True))
            command = ["kubectl", "port-forward", "-n", cells.platform, f"pod/{pod}", "--address=127.0.0.1", ":4222"]
            with subprocess.Popen(command, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True) as forward:
                try:
                    with selectors.DefaultSelector() as ready:
                        ready.register(forward.stdout, selectors.EVENT_READ)
                        match = ready.select(timeout=15) and re.fullmatch(
                            r"Forwarding from 127\.0\.0\.1:(\d+) -> 4222", forward.stdout.readline().strip()
                        )
                    if not match:
                        raise Refused("cannot forward to the private broker")
                    command = [sys.executable, "-B", ROOT / "platform/queue/queue_admin.py", mode,
                               "--host", cells.host, "--port", match[1], "--tls", tls]
                    result = subprocess.run(command, capture_output=True, text=True, timeout=20,
                                            env={"PYTHONPATH": os.environ["PYTHONPATH"]})
                    if result.returncode:
                        raise Refused("cannot verify the broker, TLS identity or exact stream and consumer settings")
                    return json.loads(result.stdout)
                finally:
                    forward.terminate()
