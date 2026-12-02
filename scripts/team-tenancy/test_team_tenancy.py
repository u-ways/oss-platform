#!/usr/bin/env python3
"""Live proof of the team tenancy with throwaway teams (design D16 of add-team-tenancy).

Throwaway teams are named e2e-<letter>-<6 hex> (one run ID per run), so every assertion matches this
run's objects only. Every pod runs as UID 65534 with dropped capabilities, so runtime security
stays quiet. Each step prints PASS or FAIL lines under the stable check ids of TEST_IDS (and a v1
row each with VERIFY_ROWS); a failed step does not stop the run, and steps that depend on it fail
with the reason. The `cleanup` check always runs last: it scales ThunderID back first, deletes the
probe and client pods, the unmarked namespace and every Component labelled oss-platform.dev/e2e,
republishes the canonical snapshot (approving it only when every orphan is an e2e-* team) and
waits until no e2e-* namespace, access binding or group is left. SIGTERM and SIGHUP (a timeout of
the capstone proof's runner, a closed terminal) stop the steps like Ctrl+C, and the clean-up still
runs, with those signals ignored until it ends.

Usage: test_team_tenancy.py [--steps N[,N…]]   (default: steps 1-14)
Environment: TEAMS_PROBE_IMAGE (from versions.env, exported by test-team-tenancy.sh).
Exit codes: 0 every check passed; 1 a check failed; 2 bad usage; 130 interrupted (after the clean-up).
"""

from __future__ import annotations

import argparse
import calendar
import dataclasses
import json
import os
import secrets
import signal
import subprocess
import sys
import time
from collections.abc import Callable
from typing import Any

import ttlib
from ttlib import NS, R_BINDINGS, SA, Fail, Skip, kget, klist, kubectl, wait_for
from teams_controller import APPROVAL_ANNOTATION, SOURCE_HASH_ANNOTATION
from teams_controller.config import Config
from teams_controller.model import Quota, Team, canonical_json, parse_snapshot, render_snapshot, sha256
from teams_controller.report import parse_log_line

TEST_IDS = [
    "team-appears-30s",
    "cells-ready-120s",
    "project-bindings-30s",
    "drift-repaired",
    "binding-tamper-reverted",
    "quota-follows",
    "limitrange-defaults",
    "cell-isolation",
    "scrape-allowed",
    "admission-denials",
    "delete-guard-allows-marked",
    "project-limit",
    "component-limit",
    "held-with-components",
    "team-disappears-30s",
    "removal-rate-limited",
    "mass-removal-blocked",
    "mass-removal-approved",
    "source-outage-stop",
    "idp-outage-isolated",
    "lifecycle-logged",
    "seeded-untouched",
    "single-writer",
    "cleanup",
]

CFG = Config()
RUN = secrets.token_hex(3)
E2E_LABEL = "oss-platform.dev/e2e"
POD_SECURITY = {"runAsNonRoot": True, "runAsUser": 65534, "runAsGroup": 65534, "seccompProfile": {"type": "RuntimeDefault"}}
CONTAINER_SECURITY = {"allowPrivilegeEscalation": False, "capabilities": {"drop": ["ALL"]}}
THUNDER = ("thunder", "thunder-deployment")
CELL_LABELS_GUARD = "protect-cell-environment-labels"
PROBE_HTTPD = 'mkdir -p /tmp/www && echo "probe_up 1" > /tmp/www/metrics && exec httpd -f -p 8080 -h /tmp/www'


def e2e(letter: str, **kw: Any) -> Team:
    return Team(f"e2e-{letter}-{RUN}", f"E2E {letter.upper()} {RUN}", ("u-ways",), "Throwaway team of test-team-tenancy.", **kw)


def now_utc() -> float:
    return time.time()


def parse_ts(value: str) -> float:
    return float(calendar.timegm(time.strptime(value, "%Y-%m-%dT%H:%M:%SZ")))


class Proof:
    def __init__(self) -> None:
        digest, text = ttlib.render_teams()
        self.canonical = parse_snapshot(json.loads(text))
        self.canonical_hash = digest
        self.a = e2e("a", members=("payments-dev@example.org",))
        self.b = e2e("b")
        self.report = ttlib.Report()
        self.done: set[str] = set()
        self.probe_image = os.environ.get("TEAMS_PROBE_IMAGE", "")
        self.seeded_created = {
            t.name: (kget("namespace", CFG.team_namespace(t.name)) or {}).get("metadata", {}).get("creationTimestamp")
            for t in self.canonical
        }
        self.unmarked = f"team-e2e-unmarked-{RUN}"
        self.idp = ttlib.idp_client()
        self.thunder_replicas: int | None = None

    # --- helpers ----------------------------------------------------------------------------

    def check(self, check: str, fn: Callable[[], str | None]) -> bool:
        ok = self.report.run(check, fn)
        if ok:
            self.done.add(check)
        return ok

    def need(self, *checks: str) -> None:
        missing = [c for c in checks if c not in self.done]
        if missing:
            raise Fail(f"needs {', '.join(missing)}")

    def publish(self, teams: list[Team] | None = None, text: str | None = None, digest: str | None = None) -> str:
        if text is None:
            text, digest = render_snapshot(self.canonical + list(teams or []))
        annotations = {SOURCE_HASH_ANNOTATION: digest if digest is not None else sha256(text)}
        cm = {
            "apiVersion": "v1",
            "kind": "ConfigMap",
            "metadata": {
                "name": "teams-source",
                "namespace": NS,
                "labels": {"app.kubernetes.io/part-of": "oss-platform", "app.kubernetes.io/component": "team-tenancy"},
                "annotations": annotations,
            },
            "data": {"teams.json": text},
        }
        # like apply-teams, publishing another snapshot clears a removal approval
        current = ((ttlib.published() or {}).get("metadata") or {}).get("annotations") or {}
        if current.get(APPROVAL_ANNOTATION) and current.get(SOURCE_HASH_ANNOTATION) != annotations[SOURCE_HASH_ANNOTATION]:
            kubectl("-n", NS, "annotate", "configmap", "teams-source", f"{APPROVAL_ANNOTATION}-")
        kubectl(
            "apply", "--server-side", "--field-manager=oss-platform-teams-publisher", "--force-conflicts", "-f", "-", stdin=json.dumps(cm)
        )
        return annotations[SOURCE_HASH_ANNOTATION]

    def status(self) -> dict[str, Any]:
        try:
            return ttlib.status()
        except (Fail, ValueError, KeyError):
            return {}

    def passes(self, count: int, since: float, timeout: float = 60, source: str | None = None) -> list[dict[str, Any]]:
        """The status after each of the next `count` passes that finished after `since` and, with
        `source`, read the snapshot of that SHA-256 ("" when no source could be read). A pass
        that was already running when a step published finishes after `since` but reports the
        source it read before, so a step that changed the source passes its hash here."""
        seen: list[dict[str, Any]] = []
        last = ""
        deadline = time.monotonic() + timeout
        while len(seen) < count:
            if time.monotonic() > deadline:
                which = f" on source {source[:12] or '(none)'}" if source is not None else ""
                raise Fail(f"only {len(seen)} of {count} passes{which} finished within {timeout:g}s")
            doc = self.status()
            finished = (doc.get("pass") or {}).get("finishedAt", "")
            if finished and finished != last and parse_ts(finished) >= since:
                last = finished
                if source is None or (doc.get("source") or {}).get("hash") == source:
                    seen.append(doc)
            time.sleep(1)
        return seen

    def constraint(self, kind: str, name: str) -> bool:
        """Whether the Gatekeeper constraint exists (False, too, when its kind is not installed)."""
        result = kubectl("get", f"{kind}.constraints.gatekeeper.sh", name, "-o", "name", "--ignore-not-found", check=False)
        return result.returncode == 0 and bool(result.stdout.strip())

    def team_state(self, team: Team) -> str:
        return str(((self.status().get("teams") or {}).get(team.name) or {}).get("state", ""))

    def group(self, team: Team) -> Any:
        return next((g for g in self.idp.list_groups() if g.name == CFG.team_namespace(team.name)), None)

    def present(self, team: Team) -> bool:
        ns_name = CFG.team_namespace(team.name)
        ns = kget("namespace", ns_name)
        if not ns or (ns["metadata"].get("labels") or {}).get("app.kubernetes.io/managed-by") != "oss-platform-teams":
            return False
        return bool(
            kget("projects.openchoreo.dev", team.name, ns_name)
            and kget("clusterauthzrolebindings.openchoreo.dev", ns_name)
            and self.group(team)
        )

    def gone_or_going(self, team: Team) -> bool:
        ns_name = CFG.team_namespace(team.name)
        if kget("clusterauthzrolebindings.openchoreo.dev", ns_name) or self.group(team):
            return False
        ns = kget("namespace", ns_name)
        return ns is None or bool(ns["metadata"].get("deletionTimestamp"))

    def bindings(self, team: Team, project: str | None = None) -> list[dict[str, Any]]:
        items = klist(R_BINDINGS, CFG.team_namespace(team.name))
        return [b for b in items if project is None or b["spec"]["owner"]["projectName"] == project]

    def cells_ready(self, team: Team, project: str | None = None) -> bool:
        items = self.bindings(team, project)
        if len(items) < 3:
            return False
        for b in items:
            conds = {c["type"]: c["status"] for c in (b.get("status") or {}).get("conditions") or []}
            cell = (b.get("status") or {}).get("namespace")
            if conds.get("Ready") != "True" or conds.get("ResourcesReady") != "True" or not cell or not kget("namespace", cell):
                return False
        return True

    def cell(self, team: Team, project: str, environment: str) -> str:
        for b in self.bindings(team, project):
            if b["spec"]["environment"] == environment and (b.get("status") or {}).get("namespace"):
                return str(b["status"]["namespace"])
        raise Fail(f"no {environment} cell for {team.name}/{project}")

    def project(self, team: Team, name: str) -> dict[str, Any]:
        return {
            "apiVersion": "openchoreo.dev/v1alpha1",
            "kind": "Project",
            "metadata": {"name": name, "namespace": CFG.team_namespace(team.name), "labels": {E2E_LABEL: "true"}},
            "spec": {"deploymentPipelineRef": {"name": "default"}, "type": {"kind": "ClusterProjectType", "name": "team-project"}},
        }

    def pod(self, name: str, namespace: str, command: list[str], labels: dict[str, str], ready_path: str | None = None) -> dict[str, Any]:
        container: dict[str, Any] = {"name": "main", "image": self.probe_image, "command": command, "securityContext": CONTAINER_SECURITY}
        if ready_path:
            container["ports"] = [{"name": "http", "containerPort": 8080}]
            container["readinessProbe"] = {"httpGet": {"path": ready_path, "port": 8080}, "periodSeconds": 2}
        return {
            "apiVersion": "v1",
            "kind": "Pod",
            "metadata": {"name": name, "namespace": namespace, "labels": {E2E_LABEL: "true", **labels}},
            "spec": {"restartPolicy": "Never" if not ready_path else "Always", "securityContext": POD_SECURITY, "containers": [container]},
        }

    def client(self, namespace: str, ip: str) -> tuple[bool, str]:
        name = f"e2e-client-{secrets.token_hex(2)}"
        pod = self.pod(name, namespace, ["wget", "-T", "3", "-qO-", f"http://{ip}:8080/metrics"], {})
        kubectl("apply", "-f", "-", stdin=json.dumps(pod))

        def finished() -> str:
            phase = str(((kget("pod", name, namespace) or {}).get("status") or {}).get("phase", ""))
            return phase if phase in ("Succeeded", "Failed") else ""

        try:
            phase, _ = wait_for(f"client pod {namespace}/{name}", finished, 60)
            logs = kubectl("-n", namespace, "logs", name, check=False).stdout.strip()
            return phase == "Succeeded", logs
        finally:
            kubectl("-n", namespace, "delete", "pod", name, "--wait=false", "--ignore-not-found", check=False)

    # --- steps ------------------------------------------------------------------------------

    def step1(self) -> None:
        start = now_utc()
        self.publish([self.a, self.b])

        def appears() -> str:
            _, took = wait_for(
                "both throwaway teams with namespace, project, access binding and group",
                lambda: self.present(self.a) and self.present(self.b),
                30,
            )
            return f"{took:.1f}s"

        self.check("team-appears-30s", appears)

        def cells() -> str:
            wait_for(
                "every cell of both teams ready",
                lambda: self.cells_ready(self.a) and self.cells_ready(self.b),
                max(1, 120 - (now_utc() - start)),
                2,
            )
            return f"{now_utc() - start:.1f}s from publishing"

        self.check("cells-ready-120s", cells)

        def project_bindings() -> str:
            self.need("team-appears-30s")
            kubectl("apply", "-f", "-", stdin=json.dumps(self.project(self.a, f"{self.a.name}-other")))
            _, took = wait_for("three bindings for the second project", lambda: len(self.bindings(self.a, f"{self.a.name}-other")) == 3, 30)
            quotas = {json.dumps(b["spec"]["environmentConfigs"], sort_keys=True) for b in self.bindings(self.a, f"{self.a.name}-other")}
            if quotas != {json.dumps({"cpu": "8", "memory": "16Gi", "pods": 60, "team": self.a.name}, sort_keys=True)}:
                raise Fail(f"the bindings carry {quotas}")
            return f"{took:.1f}s"

        self.check("project-bindings-30s", project_bindings)

    def step2(self) -> None:
        ns_name = CFG.team_namespace(self.a.name)

        def drift() -> str:
            self.need("team-appears-30s")
            took = []
            kubectl("delete", "namespace", ns_name, "--wait=false")
            wait_for(f"{ns_name} NotFound", lambda: kget("namespace", ns_name) is None, 120, 1)
            _, t = wait_for(
                f"{ns_name} recreated with its scaffolding",
                lambda: self.present(self.a) and len(self.bindings(self.a, self.a.name)) == 3,
                30,
            )
            took.append(f"namespace {t:.0f}s")
            kubectl("label", "namespace", ns_name, "app.kubernetes.io/managed-by-")
            _, t = wait_for(
                "the managed-by label restored",
                lambda: (
                    ((kget("namespace", ns_name) or {}).get("metadata", {}).get("labels") or {}).get("app.kubernetes.io/managed-by")
                    == "oss-platform-teams"
                ),
                30,
            )
            took.append(f"label {t:.0f}s")
            group = self.group(self.a)
            if not group:
                raise Fail("no group to delete")
            self.idp.delete_group(group.id)
            _, t = wait_for(
                "the group recreated with its member",
                lambda: (g := self.group(self.a)) is not None and len(self.idp.member_ids(g.id)) == 1,
                30,
            )
            took.append(f"group {t:.0f}s")
            group = self.group(self.a)
            self.idp.remove_members(group.id, sorted(self.idp.member_ids(group.id)))
            _, t = wait_for("the removed member added back", lambda: len(self.idp.member_ids(group.id)) == 1, 30)
            took.append(f"member {t:.0f}s")
            wait_for("the recreated cells ready", lambda: self.cells_ready(self.a, self.a.name), 120, 2)
            # the second project went with the namespace; create it again, as osp or occ would
            kubectl("apply", "-f", "-", stdin=json.dumps(self.project(self.a, f"{self.a.name}-other")))
            return ", ".join(took)

        self.check("drift-repaired", drift)

        def tamper() -> str:
            self.need("drift-repaired")
            name = f"{self.a.name}-production"
            cell = self.cell(self.a, self.a.name, "production")
            if self.constraint("protectedcelllabels", CELL_LABELS_GUARD):
                protected = {"spec": {"environmentConfigs": {"namespaceLabels": {"openchoreo.dev/environment": "development"}}}}
                result = kubectl("-n", ns_name, "patch", R_BINDINGS, name, "--type=merge", "-p", json.dumps(protected), check=False)
                answer = (result.stderr + result.stdout).strip()
                if result.returncode == 0:
                    raise Fail(f"the protected label override was accepted although {CELL_LABELS_GUARD} is installed")
                if CELL_LABELS_GUARD not in answer:
                    raise Fail(f"the protected label override was refused, but not by {CELL_LABELS_GUARD}: {answer[:160]}")
                guard = f"the protected label override was denied by {CELL_LABELS_GUARD}"
            else:
                guard = f"the protected label override was not tried: no {CELL_LABELS_GUARD} constraint (policy guardrails not installed)"
            patch = {"spec": {"environmentConfigs": {"cpu": "64", "namespaceLabels": {"e2e-foreign": "x"}}}}
            kubectl("-n", ns_name, "patch", R_BINDINGS, name, "--type=merge", "-p", json.dumps(patch))
            want = {"team": self.a.name, "cpu": self.a.quota.cpu, "memory": self.a.quota.memory, "pods": self.a.quota.pods}
            start = time.monotonic()
            while True:
                env = ((kget("namespace", cell) or {}).get("metadata", {}).get("labels") or {}).get("openchoreo.dev/environment")
                if env != "production":
                    raise Fail(f"the production cell's environment label became {env}")
                configs = (kget(R_BINDINGS, name, ns_name) or {}).get("spec", {}).get("environmentConfigs")
                if configs == want:
                    return f"reverted in {time.monotonic() - start:.0f}s; {guard}"
                if time.monotonic() - start > 30:
                    raise Fail(f"environmentConfigs still {configs} after 30 s")
                time.sleep(1)

        self.check("binding-tamper-reverted", tamper)

    def step3(self) -> None:
        def quota() -> str:
            self.need("team-appears-30s")
            self.a = dataclasses.replace(self.a, quota=Quota(cpu="2"))
            self.publish([self.a, self.b])
            cells = [b["status"]["namespace"] for b in self.bindings(self.a) if (b.get("status") or {}).get("namespace")]

            def follows() -> bool:
                return all(
                    ((kget("resourcequota", "team-quota", c) or {}).get("spec", {}).get("hard") or {}).get("limits.cpu") == "2"
                    for c in cells
                )

            _, took = wait_for(f"limits.cpu 2 in all {len(cells)} cells", follows, 60, 2)
            return f"{took:.0f}s for {len(cells)} cells"

        self.check("quota-follows", quota)

    def step4(self) -> None:
        self.probe_ip = ""

        def limitrange() -> str:
            self.need("cells-ready-120s")
            if not self.probe_image:
                raise Fail("TEAMS_PROBE_IMAGE is not set")
            wait_for("the second project's cells ready", lambda: self.cells_ready(self.a, f"{self.a.name}-other"), 120, 2)
            cell = self.cell(self.a, self.a.name, "development")
            self.probe_cell = cell
            labels = {"openchoreo.dev/component": "e2e-probe", "app": "e2e-probe"}
            pod = self.pod("e2e-probe", cell, ["sh", "-c", PROBE_HTTPD], labels, ready_path="/metrics")
            policy = {
                "apiVersion": "networking.k8s.io/v1",
                "kind": "NetworkPolicy",
                "metadata": {"name": "openchoreo-e2e-probe", "namespace": cell, "labels": {E2E_LABEL: "true"}},
                "spec": {
                    "podSelector": {"matchLabels": {"openchoreo.dev/component": "e2e-probe"}},
                    "policyTypes": ["Ingress"],
                    "ingress": [{"from": [{"podSelector": {}}], "ports": [{"protocol": "TCP", "port": 8080}]}],
                },
            }
            kubectl("apply", "-f", "-", stdin=json.dumps(policy))
            kubectl("apply", "-f", "-", stdin=json.dumps(pod))
            kubectl("-n", cell, "wait", "pod/e2e-probe", "--for=condition=Ready", "--timeout=90s")
            got = kget("pod", "e2e-probe", cell) or {}
            self.probe_ip = got["status"]["podIP"]
            resources = got["spec"]["containers"][0].get("resources") or {}
            want = {"limits": {"cpu": "500m", "memory": "512Mi"}, "requests": {"cpu": "50m", "memory": "128Mi"}}
            if resources != want:
                raise Fail(f"the probe got {resources}, not the LimitRange defaults")
            return "500m/512Mi limits, 50m/128Mi requests"

        self.check("limitrange-defaults", limitrange)

        def isolation() -> str:
            self.need("limitrange-defaults")
            same_ok, out = self.client(self.probe_cell, self.probe_ip)
            if not same_ok or "probe_up 1" not in out:
                raise Fail(f"the same cell got no answer: {out}")
            other = self.cell(self.a, f"{self.a.name}-other", "development")
            other_ok, out_other = self.client(other, self.probe_ip)
            if other_ok:
                raise Fail("another project's cell of the same team reached the project-only endpoint")
            team_b = self.cell(self.b, self.b.name, "development")
            b_ok, out_b = self.client(team_b, self.probe_ip)
            if b_ok:
                raise Fail("another team's cell reached the endpoint")
            first_other = out_other.splitlines()[0] if out_other else "no answer"
            first_b = out_b.splitlines()[0] if out_b else "no answer"
            return f"same cell answers; other project: {first_other}; other team: {first_b}"

        self.check("cell-isolation", isolation)

        def scrape() -> str:
            self.need("limitrange-defaults")
            if subprocess.run(["kubectl", "get", "crd", "podmonitors.monitoring.coreos.com"], capture_output=True).returncode != 0:
                raise Skip("no PodMonitor CRD: the observability layer is not installed")
            monitor = {
                "apiVersion": "monitoring.coreos.com/v1",
                "kind": "PodMonitor",
                "metadata": {"name": "e2e-probe", "namespace": self.probe_cell, "labels": {E2E_LABEL: "true"}},
                "spec": {
                    "selector": {"matchLabels": {"app": "e2e-probe"}},
                    # busybox httpd sends no Content-Type for /metrics (spike 1.4)
                    "fallbackScrapeProtocol": "PrometheusText0.0.4",
                    "podMetricsEndpoints": [{"port": "http", "path": "/metrics", "interval": "10s"}],
                },
            }
            kubectl("apply", "-f", "-", stdin=json.dumps(monitor))
            query = f'up{{namespace="{self.probe_cell}",pod="e2e-probe"}} == 1'
            script = str(ttlib.ROOT / "scripts" / "observability" / "query-prometheus.sh")
            env = dict(os.environ, PROMQL_VIA="apiserver")

            def scraped() -> bool:
                out = subprocess.run([script, query], capture_output=True, text=True, env=env, check=False)
                return out.returncode == 0 and bool(out.stdout.strip())

            _, took = wait_for("up == 1 for the probe in Prometheus", scraped, 150, 5)
            pod = kget("pod", "e2e-probe", self.probe_cell) or {}
            statuses = pod.get("status", {}).get("containerStatuses") or [{}]
            if not statuses[0].get("ready") or statuses[0].get("restartCount", 0) != 0:
                raise Fail("the probe did not stay Ready")
            return f"up == 1 after {took:.0f}s; the probe stayed Ready"

        self.check("scrape-allowed", scrape)

    def step5(self) -> None:
        ns_name = CFG.team_namespace(self.a.name)

        def denied(args: list[str], needle: str, stdin: str | None = None) -> None:
            result = kubectl(*args, "--dry-run=server", stdin=stdin, check=False)
            if result.returncode == 0:
                raise Fail(f"kubectl {' '.join(args[:4])} was allowed")
            if needle not in result.stderr + result.stdout:
                raise Fail(f"kubectl {' '.join(args[:4])} was denied, but not by {needle}: {result.stderr.strip()[:160]}")

        def denials() -> str:
            self.need("team-appears-30s")
            wrong = self.project(self.a, "e2e-wrong-type")
            wrong["spec"]["type"]["name"] = "default"
            denied(["create", "-f", "-"], "team-project", json.dumps(wrong))
            denied(["delete", "namespace", "openchoreo-control-plane", f"--as={SA}"], "oss-platform-teams-scope-guard")
            kubectl("create", "namespace", self.unmarked, check=False)
            try:
                denied(["delete", "namespace", self.unmarked, f"--as={SA}"], "oss-platform-teams-scope-guard")
            finally:
                kubectl("delete", "namespace", self.unmarked, "--wait=false", "--ignore-not-found", check=False)
            denied(
                ["patch", "namespace", "default", "--type=merge", "-p", '{"metadata":{"labels":{"e2e-probe":"x"}}}', f"--as={SA}"],
                "oss-platform-teams-scope-guard",
            )
            done = ["project type", "delete control plane", "delete unmarked", "patch default"]
            payments = "payments" if any(t.name == "payments" for t in self.canonical) else ""
            if payments and self.constraint("k8srequireargorollout", "production-requires-argo-rollouts"):
                cell = next(
                    (
                        b["status"]["namespace"]
                        for b in klist(R_BINDINGS, "team-payments")
                        if b["spec"]["environment"] == "production" and (b.get("status") or {}).get("namespace")
                    ),
                    "",
                )
                if not cell:
                    raise Fail("the payments production cell is missing")
                deployment = {
                    "apiVersion": "apps/v1",
                    "kind": "Deployment",
                    "metadata": {"name": "e2e-plain", "namespace": cell},
                    "spec": {
                        "replicas": 1,
                        "selector": {"matchLabels": {"app": "e2e-plain"}},
                        "template": {
                            "metadata": {"labels": {"app": "e2e-plain"}},
                            "spec": {
                                "securityContext": POD_SECURITY,
                                "containers": [{"name": "main", "image": self.probe_image, "securityContext": CONTAINER_SECURITY}],
                            },
                        },
                    },
                }
                denied(["create", "-f", "-"], "Argo Rollout", json.dumps(deployment))
                done.append("plain Deployment in payments production")
            return ", ".join(done)

        self.check("admission-denials", denials)

        def marked() -> str:
            self.need("team-appears-30s")
            result = kubectl("delete", "namespace", ns_name, f"--as={SA}", "--dry-run=server", check=False)
            if result.returncode != 0:
                raise Fail(f"the controller may not delete its marked {ns_name}: {result.stderr.strip()[:160]}")
            return ""

        self.check("delete-guard-allows-marked", marked)

    def step6(self) -> None:
        ns_name = CFG.team_namespace(self.a.name)

        def quota_ready(key: str, value: str) -> bool:
            status = (kget("resourcequota", "team-objects", ns_name) or {}).get("status") or {}
            return str((status.get("hard") or {}).get(key)) == value

        def projects() -> str:
            self.need("project-bindings-30s")
            self.a = dataclasses.replace(self.a, quota=dataclasses.replace(self.a.quota, projects=2))
            self.publish([self.a, self.b])
            wait_for("team-objects allows 2 projects", lambda: quota_ready("count/projects.openchoreo.dev", "2"), 30)
            result = kubectl("create", "-f", "-", stdin=json.dumps(self.project(self.a, f"{self.a.name}-third")), check=False)
            if result.returncode == 0:
                raise Fail("a third project was created")
            if "exceeded quota" not in result.stderr:
                raise Fail(f"refused, but not by the quota: {result.stderr.strip()[:160]}")
            return "the third project is refused by team-objects"

        self.check("project-limit", projects)

        def components() -> str:
            self.need("team-appears-30s")
            self.a = dataclasses.replace(self.a, quota=dataclasses.replace(self.a.quota, components=1))
            self.publish([self.a, self.b])
            wait_for("team-objects allows 1 component", lambda: quota_ready("count/components.openchoreo.dev", "1"), 30)

            def component(name: str) -> str:
                return json.dumps(
                    {
                        "apiVersion": "openchoreo.dev/v1alpha1",
                        "kind": "Component",
                        "metadata": {"name": name, "namespace": ns_name, "labels": {E2E_LABEL: "true"}},
                        "spec": {
                            "owner": {"projectName": self.a.name},
                            "componentType": {"kind": "ClusterComponentType", "name": "deployment/service"},
                        },
                    }
                )

            kubectl("create", "-f", "-", stdin=component("e2e-one"))
            result = kubectl("create", "-f", "-", stdin=component("e2e-two"), check=False)
            if result.returncode == 0:
                raise Fail("a second component was created")
            if "exceeded quota" not in result.stderr:
                raise Fail(f"refused, but not by the quota: {result.stderr.strip()[:160]}")
            return "the second component is refused by team-objects"

        self.check("component-limit", components)

    def step7(self) -> None:
        def held() -> str:
            self.need("component-limit")
            since = now_utc()
            digest = self.publish([self.b])
            states = [((d.get("teams") or {}).get(self.a.name) or {}).get("state") for d in self.passes(3, since, 60, digest)]
            if states != ["held: 1 component"] * 3:
                raise Fail(f"the states over three passes were {states}")
            if not self.present(self.a):
                raise Fail("something of the held team was removed")
            kubectl("-n", CFG.team_namespace(self.a.name), "delete", "components.openchoreo.dev", "-l", f"{E2E_LABEL}=true", "--wait=false")
            _, took = wait_for("the team removed once its component is gone", lambda: self.gone_or_going(self.a), 30)
            return f"held for three passes; removal started {took:.0f}s after the component was deleted"

        self.check("held-with-components", held)

    def step8(self) -> None:
        def disappears() -> str:
            self.need("team-appears-30s")
            ns_name = CFG.team_namespace(self.b.name)
            start = now_utc()
            self.publish([])
            _, took = wait_for("access binding and group gone and namespace deletion started", lambda: self.gone_or_going(self.b), 30, 0.5)
            wait_for(f"{ns_name} NotFound", lambda: kget("namespace", ns_name) is None, 180, 1)
            gone = now_utc()
            event = next(
                (
                    e
                    for e in klist("events", NS)
                    if e.get("reason") == "TeamRemovalStarted" and f"team {self.b.name}:" in (e.get("message") or "")
                ),
                None,
            )
            from_event = f"{gone - parse_ts(event['firstTimestamp']):.0f}s" if event and event.get("firstTimestamp") else "no Event"
            notfound = f"NotFound {gone - start:.0f}s after publishing, {from_event} after the removal Event"
            return f"removal started {took:.1f}s after publishing; {notfound}"

        self.check("team-disappears-30s", disappears)

    def step9(self) -> None:
        def rate_limited() -> str:
            c, d = e2e("c"), e2e("d")
            self.publish([c, d])
            wait_for("e2e-c and e2e-d", lambda: self.present(c) and self.present(d), 30)
            since = now_utc()
            digest = self.publish([])
            order: list[tuple[str, list[str], list[str]]] = []
            deadline = time.monotonic() + 60
            while not (self.gone_or_going(c) and self.gone_or_going(d)):
                if time.monotonic() > deadline:
                    raise Fail(f"both not removing within 60 s: {order}")
                for doc in self.passes(1, since, 30, digest):
                    removals = doc.get("removals") or {}
                    order.append(
                        (
                            doc["pass"]["finishedAt"],
                            list(removals.get("removed") or []),
                            [x["team"] for x in removals.get("deferred") or []],
                        )
                    )
                    since = parse_ts(doc["pass"]["finishedAt"]) + 1
            started = [r for _, removed, _ in order for r in removed]
            if started[:2] != [c.name, d.name]:
                raise Fail(f"removals started in the order {started}")
            first = next(i for i, (_, removed, _) in enumerate(order) if c.name in removed)
            if d.name not in order[first][2]:
                raise Fail(f"{d.name} was not deferred while {c.name} was removed: {order}")
            return f"{c.name} then {d.name}, one per pass, {d.name} deferred in between"

        self.check("removal-rate-limited", rate_limited)

    def step10(self) -> None:
        teams = [e2e("e"), e2e("f"), e2e("g")]
        names = [t.name for t in teams]
        self.mass_hash = ""

        def blocked() -> str:
            self.publish(teams)
            wait_for("e2e-e, e2e-f and e2e-g", lambda: all(self.present(t) for t in teams), 40)
            since = now_utc()
            self.mass_hash = self.publish([])
            for doc in self.passes(3, since, 60, self.mass_hash):
                block = (doc.get("removals") or {}).get("blocked") or {}
                if sorted(block.get("teams") or []) != names or (doc.get("removals") or {}).get("removed"):
                    raise Fail(f"a pass reported {doc.get('removals')}")
            if not all(self.present(t) for t in teams):
                raise Fail("a blocked team lost a piece")
            events = [
                e for e in klist("events", NS) if e.get("reason") == "TeamRemovalBlocked" and self.mass_hash in (e.get("message") or "")
            ]
            if not events or events[0].get("type") != "Warning":
                raise Fail("no TeamRemovalBlocked warning Event")
            return "blocked for three passes with a warning Event"

        self.check("mass-removal-blocked", blocked)

        def approved() -> str:
            self.need("mass-removal-blocked")
            script = str(ttlib.ROOT / "scripts" / "team-tenancy" / "approve-team-removal.sh")
            wrong = subprocess.run([script, "0" * 64], capture_output=True, text=True, check=False)
            if wrong.returncode == 0 or "refusing" not in wrong.stderr:
                raise Fail(f"a wrong hash was not refused: {wrong.stderr.strip()}")
            since = now_utc()
            ok = subprocess.run([script, self.mass_hash], capture_output=True, text=True, check=False)
            if ok.returncode != 0:
                raise Fail(f"approve-team-removal failed: {ok.stderr.strip()}")
            started: list[str] = []
            deadline = time.monotonic() + 90
            while len(started) < 3:
                if time.monotonic() > deadline:
                    raise Fail(f"only {started} removed within 90 s")
                for doc in self.passes(1, since, 30, self.mass_hash):
                    removed = list((doc.get("removals") or {}).get("removed") or [])
                    if len(removed) > 1:
                        raise Fail(f"a pass started {removed}")
                    started += removed
                    since = parse_ts(doc["pass"]["finishedAt"]) + 1
            if started != names:
                raise Fail(f"removed in the order {started}")
            return "a wrong hash is refused; then one removal per pass"

        self.check("mass-removal-approved", approved)

    def step11(self) -> None:
        def outage() -> str:
            # teams removed by earlier steps finish terminating first, so only the controller
            # could change the inventory below
            wait_for("earlier throwaway teams gone", self.clean, 180, 2)
            before = self.inventory()
            reasons = []
            since = now_utc()
            kubectl("-n", NS, "delete", "configmap", "teams-source")
            for doc in self.passes(3, since, 60, ""):
                if (doc.get("stop") or {}).get("reason") != "source-unavailable":
                    raise Fail(f"a pass without the source reported {doc.get('stop')}")
            reasons.append("source-unavailable x3")
            cases = [
                ("source-empty", '{"schemaVersion":1,"teams":[]}', None),
                ("source-hash-mismatch", render_snapshot(self.canonical)[0], "0" * 64),
                (
                    "source-invalid",
                    canonical_json(
                        {
                            "schemaVersion": 1,
                            "teams": [
                                *(t.to_dict() for t in self.canonical),
                                {"name": "e2e-Invalid", "displayName": "x", "codeowners": ["u-ways"]},
                            ],
                        }
                    ),
                    None,
                ),
            ]
            for reason, text, digest in cases:
                since = now_utc()
                self.publish(text=text, digest=digest)
                # the controller reports the content's actual SHA-256, whatever the annotation says
                (doc,) = self.passes(1, since, 30, sha256(text))
                stop = doc.get("stop") or {}
                if stop.get("reason") != reason:
                    raise Fail(f"expected stopped: {reason}, got {stop}")
                if reason == "source-invalid" and "e2e-Invalid" not in stop.get("detail", ""):
                    raise Fail(f"the invalid team is not named: {stop.get('detail')}")
                reasons.append(reason)
            if self.inventory() != before:
                raise Fail("teams changed while the source was unusable")
            self.publish([])
            return ", ".join(reasons) + "; nothing removed"

        self.check("source-outage-stop", outage)

    def inventory(self) -> dict[str, Any]:
        namespaces = sorted(n["metadata"]["name"] for n in klist("namespaces", selector="app.kubernetes.io/managed-by=oss-platform-teams"))
        carbs = sorted(
            c["metadata"]["name"] for c in klist("clusterauthzrolebindings.openchoreo.dev") if c["metadata"]["name"].startswith("team-")
        )
        groups = sorted(g.name for g in self.idp.list_groups() if g.name.startswith("team-"))
        return {"namespaces": namespaces, "carbs": carbs, "groups": groups}

    def scale_thunder(self, replicas: int) -> None:
        kubectl("-n", THUNDER[0], "scale", f"deployment/{THUNDER[1]}", f"--replicas={replicas}")

    def step12(self) -> None:
        def idp_outage() -> str:
            h, i = e2e("h"), e2e("i")
            self.publish([h, i])
            wait_for("e2e-h and e2e-i", lambda: self.present(h) and self.present(i), 30)
            dep = kget("deployment", THUNDER[1], THUNDER[0])
            if not dep:
                raise Skip("no ThunderID deployment")
            self.thunder_replicas = int(dep["spec"].get("replicas") or 1)
            # one more pass first, so the creations of e2e-h and e2e-i are logged before log_from
            self.passes(1, now_utc() + 1, 30)
            time.sleep(1)
            log_from = time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime())
            self.scale_thunder(0)
            wait_for(
                "ThunderID pods gone",
                lambda: not klist("pods", THUNDER[0], selector="app.kubernetes.io/name=thunderid") and not self.thunder_answers(),
                90,
                2,
            )
            dropped = self.publish([i])
            i_ns = CFG.team_namespace(i.name)
            kubectl("delete", "namespace", i_ns, "--wait=false")
            wait_for(f"{i_ns} NotFound", lambda: kget("namespace", i_ns) is None, 120, 1)
            since = now_utc()
            docs = self.passes(2, since, 40, dropped)
            for doc in docs:
                if doc.get("idp") != "unavailable":
                    raise Fail(f"a pass reported idp {doc.get('idp')}")
                if ((doc.get("teams") or {}).get(h.name) or {}).get("state") != "deferred: idp-unavailable":
                    raise Fail(f"{h.name} is {((doc.get('teams') or {}).get(h.name) or {}).get('state')}")
            h_ns = CFG.team_namespace(h.name)
            if not kget("namespace", h_ns) or not kget("clusterauthzrolebindings.openchoreo.dev", h_ns):
                raise Fail(f"something of {h.name} was removed during the outage")
            wait_for(
                f"{i_ns} recreated while ThunderID is down",
                lambda: (kget("namespace", i_ns) or {}).get("status", {}).get("phase") == "Active",
                30,
            )
            logs = kubectl("-n", NS, "logs", "deployment/teams-controller", f"--since-time={log_from}").stdout.splitlines()
            group_writes = [line for line in logs if "kind=Group" in line and "action=error" not in line]
            if group_writes:
                raise Fail(f"group actions during the outage: {group_writes[:2]}")
            self.scale_thunder(self.thunder_replicas)
            kubectl("-n", THUNDER[0], "rollout", "status", f"deployment/{THUNDER[1]}", "--timeout=180s")
            self.thunder_replicas = None
            wait_for("ThunderID answering", self.thunder_answers, 120, 2)
            _, took = wait_for(f"{h.name} removed after the outage", lambda: self.gone_or_going(h), 60, 1)
            self.publish([])
            wait_for(f"{i.name} removed", lambda: self.gone_or_going(i), 60, 1)
            return f"two passes deferred with idp unavailable; {i_ns} recreated; {h.name} removed {took:.0f}s after ThunderID was back"

        self.check("idp-outage-isolated", idp_outage)

    def thunder_answers(self) -> bool:
        try:
            self.idp._token = None  # noqa: SLF001 (force a fresh token request)
            self.idp.list_groups()
        except Exception:  # noqa: BLE001
            return False
        return True

    def step13(self) -> None:
        """Logged lifecycle and untouched seeded teams first (a restart drops the log), then the
        controller restart."""

        def logged() -> str:
            lines = []
            for line in kubectl("-n", NS, "logs", "deployment/teams-controller").stdout.splitlines():
                try:
                    lines.append(parse_log_line(line))
                except ValueError:
                    continue
            created = {f.get("team") for f in lines if f.get("action") == "create" and f.get("kind") == "Namespace"}
            removed = {f.get("team") for f in lines if f.get("action") == "remove" and f.get("kind") == "Namespace"}
            mine = {t for t in created | removed if t and t.endswith(RUN)}
            missing = [t for t in mine if t not in created or t not in removed]
            if not mine or missing:
                raise Fail(f"teams without both a create and a remove line: {missing or 'no throwaway team logged'}")
            return f"{len(mine)} throwaway teams created and removed"

        self.check("lifecycle-logged", logged)

        def seeded() -> str:
            now = {
                t: (kget("namespace", CFG.team_namespace(t)) or {}).get("metadata", {}).get("creationTimestamp")
                for t in self.seeded_created
            }
            if now != self.seeded_created:
                raise Fail(f"seeded namespaces changed: {self.seeded_created} -> {now}")
            return ", ".join(sorted(now))

        self.check("seeded-untouched", seeded)

        def single_writer() -> str:
            start = now_utc()
            kubectl("-n", NS, "rollout", "restart", "deployment/teams-controller")
            most = 0
            deadline = time.monotonic() + 60
            while time.monotonic() < deadline:
                pods = klist("pods", NS, selector="app.kubernetes.io/name=teams-controller")
                running = [p for p in pods if p.get("status", {}).get("phase") == "Running"]
                most = max(most, len(running))
                if most > 1:
                    raise Fail(f"{len(running)} controller pods running at once")
                fresh = [p for p in running if parse_ts(p["metadata"]["creationTimestamp"]) >= start - 1]
                if fresh and all(c.get("ready") for c in fresh[0].get("status", {}).get("containerStatuses") or [{}]):
                    break
                time.sleep(0.2)
            (doc,) = self.passes(1, start, 30)
            return f"never two running pods; next pass {parse_ts(doc['pass']['finishedAt']) - start:.0f}s after the restart"

        self.check("single-writer", single_writer)

    # --- finally ----------------------------------------------------------------------------

    def cleanup(self) -> None:
        def restore() -> str:
            notes = []
            if self.thunder_replicas is not None:
                self.scale_thunder(self.thunder_replicas)
                kubectl("-n", THUNDER[0], "rollout", "status", f"deployment/{THUNDER[1]}", "--timeout=180s", check=False)
                notes.append(f"ThunderID back to {self.thunder_replicas}")
            for ns in klist("namespaces"):
                name = ns["metadata"]["name"]
                if name.startswith("dp-team-e2e-") or name.startswith("team-e2e-"):
                    kubectl(
                        "-n",
                        name,
                        "delete",
                        "pods,networkpolicies",
                        "-l",
                        f"{E2E_LABEL}=true",
                        "--wait=false",
                        "--ignore-not-found",
                        check=False,
                    )
                    kubectl(
                        "-n",
                        name,
                        "delete",
                        "podmonitors.monitoring.coreos.com",
                        "-l",
                        f"{E2E_LABEL}=true",
                        "--ignore-not-found",
                        check=False,
                    )
                    kubectl(
                        "-n",
                        name,
                        "delete",
                        "components.openchoreo.dev",
                        "-l",
                        f"{E2E_LABEL}=true",
                        "--wait=false",
                        "--ignore-not-found",
                        check=False,
                    )
            kubectl("delete", "namespace", self.unmarked, "--ignore-not-found", "--wait=false", check=False)
            digest = self.publish([])
            time.sleep(1)
            orphans = self.orphans()
            try:
                if orphans and all(o.startswith("e2e-") for o in orphans) and len(orphans) > CFG.mass_removal_threshold:
                    kubectl("-n", NS, "annotate", "--overwrite", "configmap", "teams-source", f"{APPROVAL_ANNOTATION}={digest}")
                    notes.append(f"approved the removal of {len(orphans)} throwaway teams")
                bound = (len(orphans) + 2) * CFG.interval_seconds + 120
                wait_for("no e2e-* namespace, access binding or group left", self.clean, bound, 2)
            finally:
                # never leave the canonical snapshot approved for a mass removal, even on a timeout
                kubectl("-n", NS, "annotate", "configmap", "teams-source", f"{APPROVAL_ANNOTATION}-", check=False)
            published = ttlib.published() or {}
            if published.get("metadata", {}).get("annotations", {}).get(SOURCE_HASH_ANNOTATION) != self.canonical_hash:
                raise Fail("the published snapshot is not the canonical render of teams/")
            notes.append("canonical snapshot republished")
            return "; ".join(notes)

        self.check("cleanup", restore)

    def orphans(self) -> list[str]:
        inv = self.inventory()
        names = {n[5:] for n in inv["namespaces"] + inv["carbs"] + inv["groups"]}
        return sorted(names - {t.name for t in self.canonical})

    def clean(self) -> bool:
        if any(n["metadata"]["name"].startswith("team-e2e-") for n in klist("namespaces")):
            return False
        inv = self.inventory()
        return not any("e2e-" in n for n in inv["carbs"] + inv["groups"])


STOP_SIGNALS = (signal.SIGINT, signal.SIGTERM, signal.SIGHUP)


def interrupt(signum: int, frame: Any) -> None:
    raise KeyboardInterrupt(signal.Signals(signum).name)


def main(argv: list[str]) -> int:
    parser = argparse.ArgumentParser(prog="test_team_tenancy.py")
    parser.add_argument("--steps", default="1-14", help="steps to run, for example 1,2,8 (default 1-14)")
    args = parser.parse_args(argv)
    wanted: set[int] = set()
    for part in args.steps.split(","):
        low, _, high = part.partition("-")
        try:
            wanted |= set(range(int(low), int(high or low) + 1))
        except ValueError:
            parser.error(f"bad step list {args.steps}")
    proof = Proof()
    print(f"run {RUN}: throwaway teams e2e-<letter>-{RUN}", flush=True)
    steps = {n: getattr(proof, f"step{n}") for n in range(1, 14)}
    for signum in (signal.SIGTERM, signal.SIGHUP):
        signal.signal(signum, interrupt)
    interrupted = False
    try:
        for number in sorted(wanted):
            if number == 14:
                continue
            if number in steps:
                steps[number]()
    except KeyboardInterrupt:
        interrupted = True
        print("interrupted: cleaning up before exiting", flush=True)
    finally:
        saved = {signum: signal.signal(signum, signal.SIG_IGN) for signum in STOP_SIGNALS}
        try:
            proof.cleanup()
        finally:
            for signum, handler in saved.items():
                signal.signal(signum, handler)
    status = proof.report.summary()
    return 130 if interrupted else status


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
