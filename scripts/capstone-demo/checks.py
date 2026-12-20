"""The checks of the capstone's own verify layers (add-capstone-demo design D5, D16 and
"Capstone checks"): `capstone` (server), `golden-path` (workstation), `evidence` and `docs` (any).

Each check is a function that returns a detail or raises CheckFailed, CheckSkipped or
CheckManual; RowWriter prints the line and appends the v1 row, exactly like scripts/lib/report.sh.
"""

from __future__ import annotations

import json
import pathlib
import re
import time
from collections.abc import Callable, Mapping, Sequence
from typing import Any

import caplib
import cluster
import policy_data
from caplib import CheckFailed, CheckManual, CheckSkipped, RowWriter, Settings
from cluster import Kube

CheckFn = Callable[[], str]
GOLDEN_PATH_HINT = "run just run-golden-path"
# /health answers sampled while production is paused at step 1: with no traffic router the Service
# spreads them over the canary and stable pods, so one answer cannot name the release.
ENDPOINT_SAMPLES = 30
PROOF_LAYERS = ("golden-path-run", "team-lifecycle", "drill")


def run_checks(writer: RowWriter, checks: Sequence[tuple[str, CheckFn]]) -> int:
    for name, fn in checks:
        start = time.monotonic()
        try:
            detail = fn() or ""
            status = "pass"
        except CheckFailed as exc:
            status, detail = "fail", str(exc)
        except CheckSkipped as exc:
            status, detail = "skip", str(exc)
        except CheckManual as exc:
            status, detail = "manual", str(exc)
        except Exception as exc:  # a broken check is a failed check, never a crash of the layer
            status, detail = "fail", f"{type(exc).__name__}: {exc}"
        writer.record(name, status, time.monotonic() - start, detail)
    return writer.summary()


def poll(fn: Callable[[], str], timeout: float, interval: float = 5, sleep: Callable[[float], None] = time.sleep) -> str:
    """Call fn until it stops raising CheckFailed or the timeout passes (then re-raise)."""
    deadline = time.monotonic() + timeout
    while True:
        try:
            return fn()
        except CheckFailed:
            if time.monotonic() >= deadline:
                raise
        sleep(interval)


# --- release records --------------------------------------------------------------------------------


def recorded_release(settings: Settings, root: pathlib.Path = caplib.ROOT) -> tuple[str, str] | None:
    """(release name, image) recorded in releases/<namespace>/<app>/, or None without a record."""
    folder = root / "releases" / settings.namespace / settings.app
    binding = folder / "production.yaml"
    if not binding.exists():
        return None
    match = re.search(r"^\s*releaseName:\s*(\S+)\s*$", binding.read_text(encoding="utf-8"), re.M)
    if not match:
        return None
    release = match.group(1).strip("'\"")
    snapshot = folder / f"{release}.yaml"
    image = ""
    if snapshot.exists():
        # The snapshot also carries the component type's templates (image: ${workload.container.image}),
        # so take the workload's own value: the last image line that is not a template expression.
        values = re.findall(r"^\s*image:\s*(\S+)\s*$", snapshot.read_text(encoding="utf-8"), re.M)
        literal = [v.strip("'\"") for v in values if "${" not in v]
        image = literal[-1] if literal else ""
    return release, image


def image_tag(image: str) -> str:
    ref = image.split("@", 1)[0]
    return ref.rsplit(":", 1)[1] if ":" in ref.rsplit("/", 1)[-1] else ""


# --- the capstone layer (server) ----------------------------------------------------------------------


class CapstoneChecks:
    def __init__(self, settings: Settings, kube: Kube, sleep: Callable[[float], None] = time.sleep, wait: float = 90) -> None:
        self.s = settings
        self.kube = kube
        self.sleep = sleep
        self.wait = wait  # seconds the metric rows wait for a scrape
        self._grafana: cluster.Grafana | None = None
        self._token: str | None = None
        self._component: dict[str, Any] | None | bool = False
        self._rollout: dict[str, Any] | None = None
        self._route: tuple[str, str, str] | None = None

    # shared state
    def grafana(self) -> cluster.Grafana:
        if self._grafana is None:
            self._grafana = cluster.Grafana(self.kube)
        return self._grafana

    def component(self) -> dict[str, Any] | None:
        if self._component is False:
            self._component = self.kube.get("components.openchoreo.dev", "-n", self.s.namespace, self.s.app)
        return self._component if isinstance(self._component, dict) else None

    def need_app(self) -> None:
        """The demo-app rows SKIP only while the Component does not exist; once it does, anything
        missing is a FAIL (spec: "Demo app checks wait for the golden path")."""
        if self.component() is None:
            raise CheckSkipped(f"{self.s.namespace}/{self.s.app} is not registered yet; {GOLDEN_PATH_HINT}")

    def rollout(self) -> dict[str, Any]:
        self.need_app()
        if self._rollout is None:
            found = cluster.production_rollouts(self.kube, self.s.app)
            if not found:
                raise CheckFailed(f"{self.s.app} is registered but has no production Rollout; {GOLDEN_PATH_HINT}")
            if len(found) > 1:
                raise CheckFailed(f"{len(found)} production Rollouts carry openchoreo.dev/component={self.s.app}")
            self._rollout = found[0]
        return self._rollout

    def route(self) -> tuple[str, str, str]:
        self.need_app()
        if self._route is None:
            try:
                self._route = cluster.route(self.kube, self.s.app, "production")
            except CheckFailed as exc:
                raise CheckFailed(f"{self.s.app} is registered but: {exc}") from exc
        return self._route

    def token(self) -> str:
        if self._token is None:
            self._token = cluster.client_token(cluster.automation_secret(self.kube))
        return self._token

    # platform rows
    def platform_pods_ready(self) -> str:
        problems = []
        count = 0
        for namespace in self.s.platform_namespaces:
            for pod in self.kube.items("pods", "-n", namespace):
                count += 1
                reasons = [r for r in cluster.waiting_reasons(pod) if r in ("CrashLoopBackOff", "ImagePullBackOff", "ErrImagePull")]
                if reasons or not cluster.pod_ready(pod):
                    name = pod["metadata"]["name"]
                    why = ", ".join(reasons) or pod.get("status", {}).get("phase", "not Ready")
                    problems.append(f"{namespace}/{name} ({why})")
        if problems:
            raise CheckFailed(f"{len(problems)} pod(s) not Ready: {'; '.join(problems[:5])}")
        return f"{count} pods Ready in {len(self.s.platform_namespaces)} namespaces"

    def analysis_wiring(self) -> str:
        template = self.kube.get("clusteranalysistemplates.argoproj.io", "success-rate")
        if template is None:
            raise CheckFailed("ClusterAnalysisTemplate success-rate is missing")
        metrics = template.get("spec", {}).get("metrics", [])
        wrong = []
        query = ""
        for metric in metrics:
            prometheus = (metric.get("provider") or {}).get("prometheus") or {}
            address = str(prometheus.get("address", ""))
            if address != cluster.PROMETHEUS_URL:
                wrong.append(f"{metric.get('name')}: {address or '(none)'}")
            if metric.get("name") == "success-rate":
                query = str(prometheus.get("query", ""))
        if wrong:
            raise CheckFailed(f"provider address differs from the observability Prometheus {cluster.PROMETHEUS_URL}: {'; '.join(wrong)}")
        if not query:
            raise CheckFailed("ClusterAnalysisTemplate success-rate has no success-rate metric")
        target = self.s.app
        rollouts = cluster.production_rollouts(self.kube, self.s.app) if self.component() is not None else []
        if not rollouts:
            target = "rollout-drill"
            rollouts = cluster.production_rollouts(self.kube, "rollout-drill")
        if not rollouts:
            raise CheckFailed(f"no production Rollout of {self.s.app} or rollout-drill to take real arguments from")
        rollout = rollouts[0]
        args = {a["name"]: a.get("value", "") for a in template.get("spec", {}).get("args", [])}
        args["namespace"] = rollout["metadata"]["namespace"]
        args["canary-hash"] = str(rollout.get("status", {}).get("stableRS") or rollout.get("status", {}).get("currentPodHash", ""))
        for arg in (rollout.get("spec", {}).get("strategy", {}).get("canary", {}).get("analysis", {}) or {}).get("args", []) or []:
            if "value" in arg:
                args[arg["name"]] = arg["value"]
        expr = re.sub(r"\{\{\s*args\.([a-z-]+)\s*\}\}", lambda m: str(args.get(m.group(1), "")), query)
        result = self.grafana().query(expr)
        if len(result) != 1:
            raise CheckFailed(f"the success-rate query for {target} returned {len(result)} samples, want 1")
        value = result[0].get("value", [None, "?"])[1]
        return f"{cluster.PROMETHEUS_URL}; success-rate of {target} = {value}"

    # demo-app rows
    def production_rollout(self) -> str:
        rollout = self.rollout()
        name, namespace = rollout["metadata"]["name"], rollout["metadata"]["namespace"]
        spec, status = rollout.get("spec", {}), rollout.get("status", {})
        problems = []
        steps = spec.get("strategy", {}).get("canary", {}).get("steps", [])
        if len(steps) < 2 or steps[0] != {"setWeight": 25} or "pause" not in steps[1] or steps[1]["pause"] not in ({}, None):
            problems.append(f"canary steps start {steps[:2]}, want setWeight 25 then pause {{}}")
        phase = status.get("phase")
        paused_first = phase == "Paused" and status.get("currentStepIndex") == 1
        if phase != "Healthy" and not paused_first:
            problems.append(f"phase {phase} at step {status.get('currentStepIndex')}")
        annotations = (spec.get("template", {}).get("metadata", {}).get("annotations") or {}) | (
            rollout.get("metadata", {}).get("annotations") or {}
        )
        ref = spec.get("workloadRef") or {}
        deployment = None
        if ref.get("kind") != "Deployment":
            problems.append("no workloadRef to a Deployment")
        else:
            deployment = self.kube.get("deployments", "-n", namespace, ref.get("name", ""))
            if deployment is None:
                problems.append(f"workloadRef names missing Deployment {ref.get('name')}")
            elif deployment.get("spec", {}).get("replicas") != 0:
                problems.append(f"Deployment {ref.get('name')} has replicas {deployment.get('spec', {}).get('replicas')}, want 0")
            else:
                annotations = (deployment.get("spec", {}).get("template", {}).get("metadata", {}).get("annotations") or {}) | annotations
                annotations = (deployment.get("metadata", {}).get("annotations") or {}) | annotations
        sha = str(annotations.get("commit-sha", ""))
        if not cluster.SHA.fullmatch(sha):
            problems.append(f"commit-sha {sha or '(none)'} is not 40 hex")
        denials = self.denials_since_current_replicaset(namespace, name)
        if denials:
            problems.append(f"Gatekeeper denied in {namespace} after the current ReplicaSet: {denials[0]}")
        if problems:
            raise CheckFailed(f"{namespace}/{name}: " + "; ".join(problems))
        where = "Healthy" if phase == "Healthy" else "paused at step 1"
        return f"{namespace}/{name} {where}, commit-sha {sha[:12]}, workloadRef {ref.get('name')} (replicas 0)"

    def denials_since_current_replicaset(self, namespace: str, rollout: str) -> list[str]:
        replicasets = [
            rs for rs in self.kube.items("replicasets", "-n", namespace)
            if any(o.get("kind") == "Rollout" and o.get("name") == rollout for o in rs["metadata"].get("ownerReferences", []))
        ]
        if not replicasets:
            return []
        newest = max(rs["metadata"]["creationTimestamp"] for rs in replicasets)
        events = self.kube.items("events", "-n", namespace)
        denied = []
        for event in events:
            when = event.get("lastTimestamp") or event.get("eventTime") or event.get("metadata", {}).get("creationTimestamp") or ""
            text = f"{event.get('reason', '')} {event.get('message', '')}"
            source = (event.get("source") or {}).get("component", "") + str(event.get("reportingComponent", ""))
            if "gatekeeper" in source.lower() or "admission webhook" in text and "denied" in text:
                if str(when) > newest:
                    denied.append(str(event.get("message", ""))[:200])
        return denied

    def health(self, host: str, prefix: str) -> dict[str, Any]:
        resp = cluster.app_get(host, prefix, "/health")
        data = resp.json() if resp.status == 200 else None
        if not isinstance(data, dict):
            raise CheckFailed(f"GET {host}{prefix}/health answered HTTP {resp.status}")
        return data

    def replicaset_builds(self, namespace: str, rollout: str) -> dict[str, str]:
        """{pod-template hash: image tag} of the Rollout's ReplicaSets."""
        builds = {}
        for rs in self.kube.items("replicasets", "-n", namespace):
            meta = rs.get("metadata", {})
            if not any(o.get("kind") == "Rollout" and o.get("name") == rollout for o in meta.get("ownerReferences", [])):
                continue
            pod_hash = str((meta.get("labels") or {}).get("rollouts-pod-template-hash", ""))
            containers = rs.get("spec", {}).get("template", {}).get("spec", {}).get("containers") or [{}]
            builds[pod_hash] = image_tag(str(containers[0].get("image", "")))
        return builds

    def production_endpoint(self) -> str:
        rollout = self.rollout()
        _, host, prefix = self.route()
        recorded = recorded_release(self.s)
        if not recorded:
            raise CheckFailed(f"no release recorded in releases/{self.s.namespace}/{self.s.app}/; {GOLDEN_PATH_HINT}")
        release, want = recorded[0], image_tag(recorded[1])
        if rollout.get("status", {}).get("phase") == "Paused":
            return self.paused_endpoint(rollout, host, prefix, release, want)
        data = self.health(host, prefix)
        sha = str((data.get("metadata") or {}).get("buildSha", ""))
        problems = []
        if data.get("status") != "UP":
            problems.append(f"status {data.get('status')}")
        if sha != want:
            problems.append(f"buildSha {sha[:12]} but the recorded release {release} runs {want[:12] or '(unknown)'}")
        if problems:
            raise CheckFailed("; ".join(problems))
        return f"http://{host}:19080{prefix}/health: UP, version {data.get('version')}, buildSha {sha[:12]} = {release}"

    def paused_endpoint(self, rollout: dict[str, Any], host: str, prefix: str, release: str, want: str) -> str:
        """Paused at a canary step, the answers must come only from the stable and the canary
        ReplicaSet's builds, and the recorded release must answer (as either of them)."""
        status = rollout.get("status", {})
        builds = self.replicaset_builds(rollout["metadata"]["namespace"], rollout["metadata"]["name"])
        stable = builds.get(str(status.get("stableRS", "")), "")
        canary = builds.get(str(status.get("currentPodHash", "")), "")
        if want not in (stable, canary):
            raise CheckFailed(f"paused: the recorded release {release} ({want[:12] or 'unknown'}) is neither the stable "
                              f"({stable[:12] or 'unknown'}) nor the canary ({canary[:12] or 'unknown'}) build")
        seen: dict[str, int] = {}
        problems = []
        for _ in range(ENDPOINT_SAMPLES):
            data = self.health(host, prefix)
            sha = str((data.get("metadata") or {}).get("buildSha", ""))
            seen[sha] = seen.get(sha, 0) + 1
            if data.get("status") not in ("UP", "WARN"):  # WARN: a canary marked with FAULT_EVERY
                problems.append(f"status {data.get('status')}")
        stray = sorted(sha[:12] or "(none)" for sha in seen if sha not in (stable, canary))
        if stray:
            problems.append(f"answers from builds that are neither stable nor canary: {', '.join(stray)}")
        if want not in seen:
            problems.append(f"none of {ENDPOINT_SAMPLES} answers came from the recorded release {release} ({want[:12]})")
        if problems:
            raise CheckFailed("; ".join(caplib.unique(problems)))
        counts = ", ".join(f"{n} from {sha[:12]}" for sha, n in sorted(seen.items(), key=lambda kv: -kv[1]))
        return (f"http://{host}:19080{prefix}/health while paused at step 1: {ENDPOINT_SAMPLES} answers ({counts}), "
                f"only stable and canary builds, the recorded release {release} among them")

    def secured_paths(self) -> list[str]:
        _, host, prefix = self.route()
        resp = cluster.app_get(host, prefix, "/openapi.json")
        doc = resp.json() if resp.status == 200 else None
        if not isinstance(doc, dict):
            raise CheckFailed(f"GET {prefix}/openapi.json answered HTTP {resp.status}")
        return secured_routes(doc)

    def rejects_anonymous(self) -> str:
        _, host, prefix = self.route()
        paths = self.secured_paths()
        if not paths:
            raise CheckFailed("no route of the OpenAPI document declares security, so nothing proves token validation")
        wrong = []
        for path in paths:
            resp = cluster.app_get(host, prefix, path)
            if resp.status != 401:
                wrong.append(f"{path} {resp.status}")
        if wrong:
            raise CheckFailed(f"without a token: {', '.join(wrong)} (want 401)")
        return f"401 without a token on {len(paths)} secured route(s): {', '.join(paths)}"

    def rejects_forged_token(self) -> str:
        _, host, prefix = self.route()
        token = cluster.forged_token(cluster.ISSUER, self.s.oidc_audience or self.s.app)
        resp = cluster.app_get(host, prefix, self.s.sample_route, token=token)
        if resp.status != 401:
            raise CheckFailed(f"GET {self.s.sample_route} with a forged RS256 token answered {resp.status}, want 401")
        return f"forged RS256 token (iss {cluster.ISSUER}, throwaway key) refused with 401"

    def accepts_platform_token(self) -> str:
        _, host, prefix = self.route()
        resp = cluster.app_get(host, prefix, self.s.sample_route, token=self.token())
        if resp.status != 200:
            raise CheckFailed(f"GET {self.s.sample_route} with the automation client's token answered {resp.status}, want 200")
        return f"GET {self.s.sample_route} with a {cluster.AUTOMATION_CLIENT} token: 200"

    def app_request_series(self) -> str:
        rollout = self.rollout()
        namespace = rollout["metadata"]["namespace"]
        _, host, prefix = self.route()
        cluster.app_get(host, prefix, self.s.sample_route, token=self.token())
        expr = f'http_requests_total{{namespace="{namespace}"}}'

        def probe() -> str:
            series = self.grafana().query(expr)
            if not series:
                raise CheckFailed(f"no {expr} series; check the rollout-service PodMonitor's scrape configuration")
            missing = [s for s in series if not s.get("metric", {}).get("rollouts_pod_template_hash")]
            if missing:
                raise CheckFailed(
                    f"{len(missing)} of {len(series)} series lack rollouts_pod_template_hash; "
                    "check the rollout-service PodMonitor's relabelling (monitoring/rollout-service)"
                )
            return f"{len(series)} series in {namespace}, each with rollouts_pod_template_hash"

        return poll(probe, self.wait, sleep=self.sleep)

    def dashboard_lists_rollout(self) -> str:
        rollout = self.rollout()
        name, namespace = rollout["metadata"]["name"], rollout["metadata"]["namespace"]
        resp = cluster.request(cluster.ROLLOUTS, "GET", f"/rollouts/api/v1/rollouts/{namespace}/info")
        data = resp.json()
        if resp.status != 200 or not isinstance(data, dict):
            raise CheckFailed(f"the dashboard API answered HTTP {resp.status}")
        for item in data.get("rollouts", []) or []:
            if (item.get("objectMeta") or {}).get("name") == name:
                strategy, status = item.get("strategy"), item.get("status")
                if strategy != "Canary" or status not in ("Healthy", "Paused"):
                    raise CheckFailed(f"the dashboard lists {name} with strategy {strategy} and status {status}")
                return f"{namespace}/{name}: {status}, strategy {strategy}"
        raise CheckFailed(f"the dashboard API does not list {namespace}/{name}")

    def grafana_shows_rollout(self) -> str:
        rollout = self.rollout()
        name, namespace = rollout["metadata"]["name"], rollout["metadata"]["namespace"]
        want = int(rollout.get("status", {}).get("readyReplicas") or 0)
        pods_expr = f'count(kube_pod_status_phase{{namespace="{namespace}",pod=~"{name}-[a-z0-9]+-[a-z0-9]+",phase="Running"}} == 1)'
        info_expr = f'rollout_info{{namespace="{namespace}",name="{name}",strategy="canary"}}'

        def probe() -> str:
            pods = self.grafana().query(pods_expr)
            got = int(float(pods[0]["value"][1])) if pods else 0
            info = self.grafana().query(info_expr)
            if got != want:
                raise CheckFailed(f"Grafana shows {got} running pods of {name}, the Rollout has {want} ready")
            if len(info) != 1:
                raise CheckFailed(f"{len(info)} rollout_info series for {namespace}/{name} with strategy canary, want 1")
            return f"{got} running pods = {want} ready replicas; rollout_info strategy canary"

        return poll(probe, self.wait, sleep=self.sleep)

    def image_tags(self) -> str:
        self.need_app()
        repository = f"{self.s.owner}/{self.s.app}"
        tags = cluster.ghcr_tags(repository)
        if tags is None:
            raise CheckManual(f"package private: tags of ghcr.io/{repository} cannot be listed anonymously")
        commits = cluster.commit_tags(tags)
        if len(commits) < 2:
            raise CheckFailed(f"ghcr.io/{repository} has {len(commits)} commit tag(s), want at least 2")
        versions = [t for t in tags if re.fullmatch(r"\d+\.\d+\.\d+", t)]
        return f"ghcr.io/{repository}: {len(commits)} commit tags, versions {', '.join(sorted(versions)[-3:]) or 'none'}"

    def all(self) -> list[tuple[str, CheckFn]]:
        return [
            ("platform-pods-ready", self.platform_pods_ready),
            ("analysis-wiring", self.analysis_wiring),
            ("production-rollout", self.production_rollout),
            ("production-endpoint", self.production_endpoint),
            ("rejects-anonymous", self.rejects_anonymous),
            ("rejects-forged-token", self.rejects_forged_token),
            ("accepts-platform-token", self.accepts_platform_token),
            ("app-request-series", self.app_request_series),
            ("dashboard-lists-rollout", self.dashboard_lists_rollout),
            ("grafana-shows-rollout", self.grafana_shows_rollout),
            ("image-tags", self.image_tags),
        ]


def secured_routes(doc: Mapping[str, Any], sample: str = "capstone") -> list[str]:
    """GET routes whose OpenAPI entry (or the document) requires security, path values filled in."""
    default = bool(doc.get("security"))
    paths = []
    for path, item in (doc.get("paths") or {}).items():
        operation = (item or {}).get("get")
        if not isinstance(operation, dict):
            continue
        security = operation.get("security", None)
        if security is None:
            secured = default
        else:
            secured = any(bool(entry) for entry in security) if isinstance(security, list) else bool(security)
        if secured:
            paths.append(re.sub(r"\{[^}/]+\}", sample, str(path)))
    return sorted(paths)


# --- the golden-path layer (workstation) ----------------------------------------------------------------


class GitHub:
    """Reads through the workstation's own gh login."""

    def __init__(self, runner: Callable[..., caplib.Result] = caplib.run) -> None:
        self.runner = runner

    def api(self, path: str, *, allow_404: bool = False) -> Any:
        result = self.runner(["gh", "api", path], timeout=60, env=caplib.gh_env())
        if not result.ok:
            if allow_404 and ("404" in result.stderr or "Not Found" in result.stderr):
                return None
            raise CheckFailed(result.why())
        try:
            return json.loads(result.stdout)
        except json.JSONDecodeError as exc:
            raise CheckFailed(f"gh api {path}: no JSON") from exc

    def file(self, repo: str, path: str) -> str | None:
        import base64

        data = self.api(f"repos/{repo}/contents/{path}", allow_404=True)
        if not isinstance(data, dict) or "content" not in data:
            return None
        return base64.b64decode(data["content"]).decode()


def owner_team(owner: str) -> str:
    """The team an owner reference names: group:default/payments and group:default/team-payments → payments."""
    name = owner.rsplit("/", 1)[-1]
    return name[5:] if name.startswith("team-") else name


class GoldenPathChecks:
    def __init__(
        self,
        settings: Settings,
        gh: GitHub,
        kube: Kube,
        runner: Callable[..., caplib.Result] = caplib.run,
        tags: Callable[[str], list[str] | None] = cluster.ghcr_tags,
    ) -> None:
        self.s = settings
        self.gh = gh
        self.kube = kube
        self.runner = runner
        self.tags = tags
        self._repo: Any = False
        self._objects: dict[str, list[dict[str, Any]]] | None = None
        self._apps: list[dict[str, Any]] | None = None

    def repo(self) -> dict[str, Any]:
        if self._repo is False:
            self._repo = self.gh.api(f"repos/{self.s.repository}", allow_404=True)
        if not isinstance(self._repo, dict):
            raise CheckSkipped(f"{self.s.repository} does not exist yet; {GOLDEN_PATH_HINT} --confirm=yes")
        return self._repo

    def head(self) -> str:
        repo = self.repo()
        branch = repo.get("default_branch", "main")
        data = self.gh.api(f"repos/{self.s.repository}/commits/{branch}")
        return str(data["sha"])

    def objects(self) -> dict[str, list[dict[str, Any]]]:
        if self._objects is None:
            kinds = "components.openchoreo.dev,workloads.openchoreo.dev,releasebindings.openchoreo.dev,componentreleases.openchoreo.dev"
            items = self.kube.items(kinds, "-n", self.s.namespace)
            grouped: dict[str, list[dict[str, Any]]] = {}
            for item in items:
                grouped.setdefault(str(item.get("kind")), []).append(item)
            self._objects = grouped
        return self._objects

    def find(self, kind: str, name: str) -> dict[str, Any] | None:
        for item in self.objects().get(kind, []):
            if item["metadata"]["name"] == name:
                return item
        return None

    def component(self) -> dict[str, Any]:
        self.repo()
        found = self.find("Component", self.s.app)
        if found is None:
            raise CheckSkipped(f"Component {self.s.namespace}/{self.s.app} does not exist yet; {GOLDEN_PATH_HINT}")
        return found

    def osp_json(self, *args: str) -> Any:
        result = self.runner(["osp", *args, "--format", "json"], timeout=120)
        if not result.ok:
            raise CheckFailed(f"osp {' '.join(args)}: {result.why()}")
        return json.loads(result.stdout)

    def apps(self) -> list[dict[str, Any]]:
        if self._apps is None:
            data = self.osp_json("app", "list")
            self._apps = list(data) if isinstance(data, list) else []
        return self._apps

    def repo_owned(self) -> str:
        repo = self.repo()
        problems = []
        template = (repo.get("template_repository") or {}).get("full_name")
        if template != f"{self.s.owner}/fastapi-app-template":
            problems.append(f"generated from {template or 'no template'}")
        topics = set(repo.get("topics") or [])
        for topic in ("oss-platform-app", f"team-{self.s.team}"):
            if topic not in topics:
                problems.append(f"topic {topic} missing")
        catalog = self.gh.file(self.s.repository, "catalog-info.yaml") or ""
        owner = re.search(r"^\s*owner:\s*(\S+)", catalog, re.M)
        if not owner or owner.group(1) != f"group:default/{self.s.team}":
            problems.append(f"catalog-info.yaml owner {owner.group(1) if owner else '(none)'}, want group:default/{self.s.team}")
        codeowners = self.gh.file(self.s.repository, ".github/CODEOWNERS") or ""
        if not any(line.split()[:1] == ["*"] for line in codeowners.splitlines() if line.strip() and not line.startswith("#")):
            problems.append("CODEOWNERS has no * rule")
        if problems:
            raise CheckFailed("; ".join(problems))
        return f"{self.s.repository}: from the template, topics oss-platform-app and team-{self.s.team}, owner group:default/{self.s.team}"

    def ci_green(self) -> str:
        branch = self.repo().get("default_branch", "main")
        sha = self.head()
        runs = policy_data.ci_runs_for_sha(self.s.repository, sha, self.gh.api)
        latest = next((r for r in runs if r.get("head_branch") == branch and r.get("event") in ("push", "workflow_dispatch")), None)
        if not latest:
            raise CheckFailed(f"no CI.yml run on {branch} for {sha[:12]}")
        if latest.get("conclusion") != "success":
            state = f"{latest.get('status')}/{latest.get('conclusion')}"
            raise CheckFailed(f"latest CI.yml run on {branch} is {state}: {latest.get('html_url')}")
        jobs = self.gh.api(f"repos/{self.s.repository}/actions/runs/{latest['id']}/jobs?per_page=100").get("jobs", [])
        result = [j for j in jobs if j.get("name") == "Security / Result"]
        if not result or result[0].get("conclusion") != "success":
            raise CheckFailed(f"Security / Result is {result[0].get('conclusion') if result else 'missing'} in {latest.get('html_url')}")
        return f"CI.yml {latest.get('head_sha', '')[:12]} success, Security / Result success"

    def image_published(self) -> str:
        sha = self.head()
        tags = self.tags(self.s.repository)
        if tags is None:
            raise CheckSkipped(f"package ghcr.io/{self.s.repository} is private: make it public once in the GitHub UI")
        if sha not in tags:
            raise CheckFailed(f"ghcr.io/{self.s.repository} has no tag {sha[:12]} (the head commit)")
        return f"ghcr.io/{self.s.repository}:{sha[:12]}…"

    def registered(self) -> str:
        component = self.component()
        problems = []
        spec = component.get("spec", {})
        ctype = component_type(component)
        if ctype != self.s.component_type:
            problems.append(f"type {ctype}, want {self.s.component_type} (remedy: OSP_COMPONENT_TYPE={self.s.component_type})")
        owner = (component.get("metadata", {}).get("annotations") or {}).get("backstage.io/owner", "")
        if owner != f"group:default/team-{self.s.team}":
            problems.append(f"owner annotation {owner or '(none)'}")
        if (spec.get("owner") or {}).get("projectName") not in (None, self.s.project):
            problems.append(f"project {(spec.get('owner') or {}).get('projectName')}")
        workload = self.find("Workload", f"{self.s.app}-workload")
        if workload is None:
            problems.append(f"Workload {self.s.app}-workload missing")
        else:
            port, env = workload_port_env(workload)
            if port != self.s.port:
                problems.append(f"http endpoint port {port}, want {self.s.port}")
            for key in ("OIDC_ISSUER", "OIDC_AUDIENCE", "OIDC_JWKS_URL"):
                if not env.get(key):
                    problems.append(f"{key} missing")
        if problems:
            raise CheckFailed("; ".join(problems))
        return f"{self.s.namespace}/{self.s.app}: {ctype}, port {self.s.port}, OIDC_ISSUER, OIDC_AUDIENCE, OIDC_JWKS_URL set"

    def latest_green(self) -> dict[str, Any]:
        """The newest successful CI.yml run on the default branch: its commit has the newest image
        the platform may run (a red head publishes none)."""
        branch = self.repo().get("default_branch", "main")
        recent = policy_data.recent_ci_runs(self.s.repository, self.gh.api)
        first = next((r for r in recent if r.get("head_branch") == branch and r.get("conclusion") == "success"
                      and r.get("event") in ("push", "workflow_dispatch")), None)
        if first:
            return first
        runs = self.gh.api(f"repos/{self.s.repository}/actions/workflows/CI.yml/runs?branch={branch}&status=success&per_page=1")
        run = (runs.get("workflow_runs") or [None])[0] if isinstance(runs, dict) else None
        if not run:
            raise CheckFailed(f"no successful CI.yml run on {branch}")
        return dict(run)

    def development_current(self) -> str:
        self.component()
        binding = self.find("ReleaseBinding", f"{self.s.app}-development")
        if binding is None:
            raise CheckFailed(f"ReleaseBinding {self.s.app}-development missing")
        if not cluster.ready(binding):
            raise CheckFailed(f"{self.s.app}-development not Ready: {cluster.condition_message(binding)}")
        image = self.release_image(str(binding.get("spec", {}).get("releaseName", "")))
        green = self.latest_green()
        sha = str(green.get("head_sha", ""))
        head = self.head()
        behind = "" if head == sha else f"; the head commit {head[:12]} has no green CI run"
        if image_tag(image) != sha:
            raise CheckFailed(f"development runs {image_tag(image)[:12] or image}, the latest green CI image is {sha[:12]} "
                              f"({green.get('html_url')}){behind}")
        return f"{self.s.app}-development Ready on {sha[:12]}, the latest green CI.yml run ({green.get('html_url')}){behind}"

    def release_image(self, release: str) -> str:
        found = self.find("ComponentRelease", release)
        if found is None:
            return ""
        return str(((found.get("spec", {}).get("workload") or {}).get("container") or {}).get("image", ""))

    def promoted(self) -> str:
        self.component()
        staging = self.find("ReleaseBinding", f"{self.s.app}-staging")
        production = self.find("ReleaseBinding", f"{self.s.app}-production")
        if staging is None or production is None:
            raise CheckFailed(
                f"staging binding {'present' if staging else 'missing'}, production binding {'present' if production else 'missing'}"
            )
        recorded = recorded_release(self.s)
        live = str(production.get("spec", {}).get("releaseName", ""))
        if recorded is None:
            raise CheckFailed(f"no record in releases/{self.s.namespace}/{self.s.app}/")
        if live != recorded[0]:
            raise CheckFailed(f"production binds {live}, releases/ records {recorded[0]}")
        return f"staging {staging['spec'].get('releaseName')}, production {live} = releases/"

    def owner_consistent(self) -> str:
        self.repo()
        values: dict[str, str] = {}
        catalog = self.gh.file(self.s.repository, "catalog-info.yaml") or ""
        owner = re.search(r"^\s*owner:\s*(\S+)", catalog, re.M)
        values["repository catalog-info.yaml"] = owner_team(owner.group(1)) if owner else "(none)"
        topics = [t for t in (self.repo().get("topics") or []) if t.startswith("team-")]
        values["repository topic"] = topics[0][5:] if len(topics) == 1 else ",".join(topics) or "(none)"
        component = self.component()
        annotation = (component.get("metadata", {}).get("annotations") or {}).get("backstage.io/owner", "")
        values["OpenChoreo Component annotation"] = owner_team(annotation) if annotation else "(none)"
        rows = [a for a in self.apps() if a.get("app") == self.s.app]
        values["osp app list"] = str(rows[0].get("team")) if rows else "(not listed)"
        distinct = set(values.values())
        if distinct != {self.s.team}:
            raise CheckFailed("owners differ: " + "; ".join(f"{k}: {v}" for k, v in values.items()))
        return f"team {self.s.team} in the repository, OpenChoreo and osp app list"

    def teams_consistent(self) -> str:
        data = self.osp_json("team", "list")
        osp_teams = {str(t.get("team") or t.get("name")) for t in data} if isinstance(data, list) else set()
        namespaces = self.kube.items("namespaces", "-l", "openchoreo.dev/control-plane=true")
        oc_teams = {n["metadata"]["name"][5:] for n in namespaces if n["metadata"]["name"].startswith("team-")}
        missing = sorted(osp_teams - oc_teams)
        extra = sorted(oc_teams - osp_teams)
        if missing or extra:
            parts = []
            if missing:
                parts.append(f"in osp team list but no OpenChoreo namespace: {', '.join('team-' + t for t in missing)}")
            if extra:
                parts.append(f"OpenChoreo namespaces osp does not list: {', '.join('team-' + t for t in extra)}")
            raise CheckFailed("; ".join(parts))
        return f"{len(osp_teams)} teams in osp team list and OpenChoreo: {', '.join(sorted(osp_teams))}"

    def portal_shows_app(self) -> str:
        raise CheckManual(
            f"the portal's catalogue needs a browser sign-in (spike S8): open http://openchoreo.localhost:8180, "
            f"Catalog → {self.s.app}, owner team-{self.s.team}"
        )

    def all(self) -> list[tuple[str, CheckFn]]:
        return [
            ("repo-owned", self.repo_owned),
            ("ci-green", self.ci_green),
            ("image-published", self.image_published),
            ("registered", self.registered),
            ("development-current", self.development_current),
            ("promoted", self.promoted),
            ("owner-consistent", self.owner_consistent),
            ("teams-consistent", self.teams_consistent),
            ("portal-shows-app", self.portal_shows_app),
        ]


def component_type(component: Mapping[str, Any]) -> str:
    spec = component.get("spec", {})
    ref = spec.get("componentType")
    if isinstance(ref, dict):
        return str(ref.get("name", ""))
    return str(ref or spec.get("type", ""))


def workload_port_env(workload: Mapping[str, Any]) -> tuple[int | None, dict[str, str]]:
    spec = workload.get("spec", {})
    endpoints = spec.get("endpoints") or {}
    port = None
    if isinstance(endpoints, dict):
        http = endpoints.get("http") or {}
        port = http.get("port")
    elif isinstance(endpoints, list):
        for endpoint in endpoints:
            if endpoint.get("name") == "http":
                port = endpoint.get("port")
    container = spec.get("container") or {}
    env = {str(e.get("key") or e.get("name")): str(e.get("value", "")) for e in container.get("env", []) or []}
    return (int(port) if port is not None else None), env


# --- the evidence layer (any) --------------------------------------------------------------------------


def proof_reports(
    evidence: pathlib.Path = caplib.EVIDENCE_DIR, committed: pathlib.Path = caplib.COMMITTED_EVIDENCE
) -> list[dict[str, Any]]:
    found = []
    for path in sorted(evidence.glob("*-prove*/report.json")) if evidence.exists() else []:
        try:
            found.append(json.loads(path.read_text(encoding="utf-8")) | {"_path": caplib.rel(path)})
        except (OSError, json.JSONDecodeError):
            continue
    if committed.exists():
        try:
            found.append(json.loads(committed.read_text(encoding="utf-8")) | {"_path": caplib.rel(committed)})
        except json.JSONDecodeError:
            pass
    return [r for r in found if r.get("kind") == "prove" and caplib.parse_iso(str(r.get("started", "")))]


def evidence_rows(writer: RowWriter, max_age_days: int, reports: Sequence[dict[str, Any]], now: Any = None) -> int:
    """Re-report the newest proof's golden-path-run, team-lifecycle and drill rows (design D16)."""
    now = now or caplib.utcnow()
    if not reports:
        writer.record("latest-proof", "skip", 0, "no proof yet; run just prove-capstone")
        return writer.summary()
    newest = max(reports, key=lambda r: caplib.parse_iso(str(r["started"])) or now)
    started = caplib.parse_iso(str(newest["started"])) or now
    label = f"proof {started.strftime('%Y-%m-%d')} {newest.get('commit', 'unknown')}"
    age_days = (now - started).total_seconds() / 86400
    rows = [r for r in newest.get("rows", []) if str(r.get("check", "")).split(".", 1)[0] in PROOF_LAYERS]
    failed = [r["check"] for r in rows if r.get("status") == "fail"]
    if newest.get("result") == "FAIL" or failed:
        writer.record("latest-proof", "fail", 0, f"{label} ({newest.get('_path')}) failed: {', '.join(failed) or 'see the report'}")
    elif age_days > max_age_days:
        writer.record("latest-proof", "skip", 0, f"{label} is {age_days:.0f} days old (limit {max_age_days}); run just prove-capstone")
    else:
        writer.record("latest-proof", "pass", 0, f"{label} ({newest.get('_path')})")
    stale = age_days > max_age_days
    for row in rows:
        status = str(row.get("status"))
        if stale and status == "pass":
            status = "skip"
        writer.record(str(row["check"]), status, float(row.get("seconds", 0)), f"{label}: {row.get('detail', '')}".rstrip(": "))
    return writer.summary()


# --- entry ------------------------------------------------------------------------------------------------


def main(layer: str) -> int:
    settings = caplib.load_settings()
    writer = RowWriter()
    if layer == "capstone":
        return run_checks(writer, CapstoneChecks(settings, Kube(True)).all())
    if layer == "golden-path":
        return run_checks(writer, GoldenPathChecks(settings, GitHub(), Kube(caplib.run_here())).all())
    if layer == "evidence":
        import team_demo

        team_demo.evidence_rows(writer, settings.evidence_max_age_days)
        return evidence_rows(writer, settings.evidence_max_age_days, proof_reports())
    if layer == "docs":
        import docs_checks

        return run_checks(writer, docs_checks.layer_checks())
    raise caplib.UsageError(f"unknown layer {layer} (capstone, golden-path, evidence or docs)")
