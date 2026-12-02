"""The golden-path run, `just run-golden-path` (add-capstone-demo design D7, D8, D9 and D15, and the
"Golden-path run" table): from `osp app create` to the demo app's second release paused as a
production canary, every stage timed, stopping at the first failure with its evidence.

It composes what other capabilities own and re-implements none of it: `osp app create` creates,
registers and deploys each new commit to development; `occ component deploy --to staging`
promotes; `just release-canary` records and applies production; `record-policy-data` feeds the
guardrails' data files. Every call to a progressive-delivery recipe names the team namespace.
Workstation only: the record files it writes belong in the git checkout.

occ keeps the automation client's id, secret and token in plain text in its config under the
run-private HOME, and the relay's temporary DOCKER_CONFIG holds the owner's GitHub token, so both
folders are removed when the run ends, including on Ctrl+C, SIGTERM (a timeout of prove-capstone's
runner) and SIGHUP (a closed terminal); the preflight also removes any such folder an earlier run
left behind.
"""

from __future__ import annotations

import base64
import dataclasses
import json
import os
import pathlib
import re
import shutil
import signal
import tempfile
import time
from collections.abc import Callable, Sequence
from typing import Any

import caplib
import cluster
import policy_data
from caplib import ROOT, CheckFailed, CheckSkipped, RowWriter, Settings, UsageError, log
from checks import component_type, image_tag, workload_port_env

TOKEN_LIFETIME = 3000  # seconds a client-credentials token is reused (ThunderID issues 3600 s tokens)
RELEASES = ROOT / "releases"
STAGES = (
    "preflight", "create", "image", "ci-green", "registered", "development", "policy-data", "staging",
    "production", "release-commit", "create-2", "image-2", "development-2", "policy-data-2", "staging-2",
    "production-canary",
)
OSP_TYPE = "deployment/rollout-service"
OPENAPI_FILE = "docs/api/openapi.json"
# Run-private folders that hold credentials while a run lasts (occ's config, a docker login).
OCC_HOME_PREFIX = "capstone-occ-"
DOCKER_CONFIG_PREFIX = "capstone-docker-"


class NeedsConfirmation(Exception):
    """The demo repository does not exist and --confirm=yes was not given: exit 2."""


@dataclasses.dataclass
class StageResult:
    name: str
    status: str
    seconds: float
    detail: str


def parse_args(args: Sequence[str]) -> tuple[bool, bool]:
    """--confirm=yes|no and --relay=yes|no, exactly as the recipe's [arg(… long=…)] passes them."""
    confirm = relay = False
    for arg in args:
        match = re.fullmatch(r"--(confirm|relay)=(yes|no)", arg)
        if not match:
            raise UsageError(f"unknown argument {arg!r}: use --confirm=yes|no and --relay=yes|no")
        if match.group(1) == "confirm":
            confirm = match.group(2) == "yes"
        else:
            relay = match.group(2) == "yes"
    return confirm, relay


def osp_failure(stderr: str) -> dict[str, Any] | None:
    """The `osp.failed` record osp ends stderr with on failure (JSON format), or None."""
    for line in reversed(stderr.strip().splitlines()):
        try:
            data = json.loads(line)
        except json.JSONDecodeError:
            continue
        if isinstance(data, dict) and data.get("event") == "osp.failed":
            return data
    return None


def bump_patch(version: str) -> str:
    match = re.fullmatch(r"(\d+)\.(\d+)\.(\d+)", version.strip())
    if not match:
        raise CheckFailed(f".project-version {version.strip()!r} is not MAJOR.MINOR.PATCH")
    return f"{match.group(1)}.{match.group(2)}.{int(match.group(3)) + 1}"


def openapi_with_version(text: str, version: str) -> str:
    """The template's OpenAPI document with info.version set, written exactly as its
    scripts/openapi.py export writes it (sorted keys, two-space indent, trailing newline)."""
    try:
        document = json.loads(text)
    except json.JSONDecodeError as exc:
        raise CheckFailed(f"{OPENAPI_FILE} is not JSON") from exc
    document.setdefault("info", {})["version"] = version
    return json.dumps(document, indent=2, sort_keys=True, ensure_ascii=False) + "\n"


def sweep_private_folders(base: str | None = None) -> list[str]:
    """Remove the run-private folders (occ home, docker config) that an earlier run left behind,
    for example when it was killed: they hold the automation client's secret or a GitHub token."""
    root = pathlib.Path(base or tempfile.gettempdir())
    removed = []
    for prefix in (OCC_HOME_PREFIX, DOCKER_CONFIG_PREFIX):
        for folder in root.glob(prefix + "*"):
            try:
                if folder.is_dir() and not folder.is_symlink() and folder.stat().st_uid == os.getuid():
                    shutil.rmtree(folder, ignore_errors=True)
                    removed.append(folder.name)
            except OSError:
                continue
    return removed


def stop_signals_interrupt() -> None:
    """SIGTERM and SIGHUP raise KeyboardInterrupt, as Ctrl+C does, so every finally block runs."""

    def handler(signum: int, frame: Any) -> None:
        raise KeyboardInterrupt(signal.Signals(signum).name)

    for signum in (signal.SIGTERM, signal.SIGHUP):
        signal.signal(signum, handler)


def with_env_entry(spec: dict[str, Any], key: str, value: str) -> bool:
    """Set one env entry in spec.workloadOverrides.container.env, keeping every other entry; True
    when something changed."""
    container = spec.setdefault("workloadOverrides", {}).setdefault("container", {})
    entries = container.setdefault("env", [])
    for entry in entries:
        if entry.get("key") == key:
            if entry.get("value") == value:
                return False
            entry["value"] = value
            return True
    entries.append({"key": key, "value": value})
    return True


def record_text(settings: Settings, audience: str, release: str | None = None) -> str:
    """A complete production record in add-progressive-delivery D8's shape, with the D15 audience
    entry, so release-canary takes its update path and only sets spec.releaseName."""
    lines = [
        f"# The production release line of {settings.namespace}/{settings.app} (design D8 of add-progressive-delivery): written by",
        f"# `just release-canary`, applied by `just apply-release {settings.app} {settings.namespace}` and `just apply-releases`.",
        "# The OIDC_AUDIENCE entry is the identity fallback of add-capstone-demo D15: the audience ThunderID issues.",
        "apiVersion: openchoreo.dev/v1alpha1",
        "kind: ReleaseBinding",
        "metadata:",
        f"  name: {settings.app}-production",
        f"  namespace: {settings.namespace}",
        "spec:",
        "  owner:",
        f"    projectName: {settings.project}",
        f"    componentName: {settings.app}",
        "  environment: production",
    ]
    if release:
        lines.append(f"  releaseName: {release}")
    lines += ["  componentTypeEnvironmentConfigs:", "    replicas: 4"]
    if audience:
        lines += ["  workloadOverrides:", "    container:", "      env:", "        - key: OIDC_AUDIENCE",
                  f"          value: {audience}"]
    return "\n".join(lines) + "\n"


def ensure_record(settings: Settings, runner: Callable[..., caplib.Result] = caplib.run, root: pathlib.Path = RELEASES) -> str:
    """Make releases/<ns>/<app>/production.yaml carry the audience entry before a release-canary:
    write the complete record when it is missing, add only the entry when it is not there."""
    audience = settings.oidc_audience
    path = root / settings.namespace / settings.app / "production.yaml"
    if not path.exists():
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(record_text(settings, audience), encoding="utf-8")
        return f"wrote {caplib.rel(path)}"
    if not audience:
        return "record present"
    env = dict(os.environ, AUDIENCE=audience)
    has = runner(["yq", '.spec.workloadOverrides.container.env[] | select(.key == "OIDC_AUDIENCE") | .value', str(path)],
                 env=env, timeout=30)
    if has.ok and has.stdout.strip() == audience:
        return "record already carries OIDC_AUDIENCE"
    expr = ('.spec.workloadOverrides.container.env = ((.spec.workloadOverrides.container.env // []) '
            '| map(select(.key != "OIDC_AUDIENCE")) + [{"key": "OIDC_AUDIENCE", "value": strenv(AUDIENCE)}])')
    done = runner(["yq", "-i", expr, str(path)], env=env, timeout=30)
    if not done.ok:
        raise CheckFailed(f"cannot add OIDC_AUDIENCE to {caplib.rel(path)}: {done.why()}")
    return f"added OIDC_AUDIENCE to {caplib.rel(path)}"


class GoldenPath:
    def __init__(
        self,
        settings: Settings,
        confirm: bool,
        relay: bool,
        runner: Callable[..., caplib.Result] = caplib.run,
        kube: Any = None,
        sleep: Callable[[float], None] = time.sleep,
        clock: Callable[[], float] = time.monotonic,
        writer: RowWriter | None = None,
    ) -> None:
        self.s = settings
        self.confirm = confirm
        self.relay = relay
        self.runner = runner
        self.kube = kube if kube is not None else cluster.Kube(False)
        self.sleep = sleep
        self.clock = clock
        self.writer = writer or RowWriter()
        self.deadline = float("inf")
        self.secret = ""
        self._token: tuple[str, float] | None = None
        self.occ_home = ""
        self.package_blocked = False
        self.sha = ""
        self.sha2 = ""
        self.results: list[StageResult] = []
        self.marks: dict[str, float] = {}
        self.skip_to_release = False

    # --- plumbing -----------------------------------------------------------------------------

    def remaining(self, cap: float = 3600) -> float:
        return max(5.0, min(cap, self.deadline - self.clock()))

    def wait(self, what: str, probe: Callable[[], str | None], interval: float = 10) -> str:
        """Poll until probe returns a detail (not None) or the stage deadline passes."""
        last = ""
        while True:
            try:
                got = probe()
                if got is not None:
                    return got
            except CheckFailed as exc:
                last = str(exc)
            if self.clock() >= self.deadline:
                raise CheckFailed(f"{what} did not happen before the stage timeout{': ' + last if last else ''}")
            self.sleep(interval)

    def gh(self, *args: str, input: str | None = None) -> caplib.Result:
        return self.runner(["gh", *args], timeout=self.remaining(120), env=caplib.gh_env(self.s.owner), input=input)

    def gh_json(self, *args: str) -> Any:
        result = self.gh("api", *args)
        if not result.ok:
            raise CheckFailed(result.why())
        return json.loads(result.stdout)

    def token(self) -> str:
        if not self.secret:
            self.secret = cluster.automation_secret(self.kube)
        if self._token is None or self.clock() - self._token[1] > TOKEN_LIFETIME:
            self._token = (cluster.client_token(self.secret), self.clock())
        return self._token[0]

    def osp_env(self) -> dict[str, str]:
        """osp's environment for every `osp app create` (stages 1, 2, 10 and 11): the automation
        token and, when spike S11 recorded one, the JWKS fallback (design D15)."""
        env = dict(os.environ, OSP_OPENCHOREO_TOKEN=self.token(), OSP_LOG_FORMAT="json")
        env.pop("GH_TOKEN", None)
        if self.s.oidc_jwks_url:
            env["OSP_APP_OIDC_JWKS_URL"] = self.s.oidc_jwks_url
        return env

    def occ(self, *args: str) -> caplib.Result:
        env = dict(os.environ, HOME=self.occ_home)
        return self.runner(["occ", *args], env=env, timeout=self.remaining(300))

    def head(self) -> str:
        return str(self.gh_json(f"repos/{self.s.repository}/commits/HEAD")["sha"])

    def image(self, sha: str) -> str:
        return f"{self.s.image_repository}:{sha}"

    def binding(self, environment: str) -> dict[str, Any] | None:
        return self.kube.get("releasebindings.openchoreo.dev", "-n", self.s.namespace, f"{self.s.app}-{environment}")

    def release_image(self, release: str) -> str:
        found = self.kube.get("componentreleases.openchoreo.dev", "-n", self.s.namespace, release)
        if found is None:
            return ""
        return str(((found.get("spec", {}).get("workload") or {}).get("container") or {}).get("image", ""))

    # --- stages -------------------------------------------------------------------------------

    def doctor(self) -> None:
        """`osp doctor` with the automation token, as every `osp app create` of the run sees it: the
        operator's own occ login may be stale (after a rebuild its keys no longer exist)."""
        doctor = self.runner(["osp", "doctor", "--format", "json"], env=self.osp_env(), timeout=120)
        try:
            report = json.loads(doctor.stdout)
        except json.JSONDecodeError:
            report = {}
        if not report.get("ok"):
            failing = [f"{c.get('name')}: {c.get('detail')} ({c.get('hint')})"
                       for c in report.get("checks", []) if c.get("status") == "fail"]
            raise CheckFailed("osp doctor: " + ("; ".join(failing) or doctor.why()))

    def preflight(self) -> str:
        notes = []
        stale = sweep_private_folders()
        if stale:
            notes.append(f"removed {len(stale)} run-private folder(s) an earlier run left behind")
        scopes_out = self.gh("api", "-i", "user")
        header = re.search(r"(?im)^x-oauth-scopes:\s*(.*)$", scopes_out.stdout)
        scopes = {s.strip() for s in (header.group(1) if header else "").split(",") if s.strip()}
        missing = [s for s in ("repo", "workflow") if s not in scopes]
        if self.relay and "read:packages" not in scopes and "write:packages" not in scopes:
            missing.append("read:packages")
        if missing:
            raise CheckFailed(f"the gh login of {self.s.owner} lacks {', '.join(missing)}: "
                              f"gh auth refresh -h github.com -u {self.s.owner} -s {','.join(missing)}")
        server = os.environ.get("OSS_PLATFORM_SERVER", "u-server")
        ssh = self.runner(["ssh", "-n", "-o", "BatchMode=yes", "-o", "ConnectTimeout=10", server, "true"], timeout=30)
        if not ssh.ok:
            raise CheckFailed(f"ssh to the server failed: {ssh.why()}")
        api = cluster.request(cluster.OPENCHOREO, "GET", "/health", host=cluster.API_HOST)
        if api.status >= 500:
            raise CheckFailed(f"the openchoreo tunnel answers HTTP {api.status}: run just open-tunnels")
        try:
            cluster.request(cluster.GATEWAY, "GET", "/", host="tunnel-check.openchoreoapis.localhost:19080")
        except CheckFailed as exc:
            raise CheckFailed(f"the apps tunnel does not answer ({exc}): run just open-tunnels") from exc
        component_type_env = os.environ.get("OSP_COMPONENT_TYPE", "")
        if component_type_env not in ("", OSP_TYPE):
            raise CheckFailed(f"OSP_COMPONENT_TYPE is {component_type_env}; unset it or set {OSP_TYPE}")
        self.token()
        self.doctor()
        self.occ_home = tempfile.mkdtemp(prefix=OCC_HOME_PREFIX)
        env = dict(os.environ, HOME=self.occ_home, OCC_CLIENT_ID=cluster.AUTOMATION_CLIENT, OCC_CLIENT_SECRET=self.secret)
        for argv in (["occ", "config", "controlplane", "update", "default", "--url", f"http://{cluster.API_HOST}"],
                     ["occ", "login", "--client-credentials"]):
            done = self.runner(argv, env=env, timeout=60)
            if not done.ok:
                raise CheckFailed(f"{' '.join(argv[:3])} failed in a run-private home: {done.why()}")
        notes.append("automation login in a run-private home")
        repo = self.gh("api", f"repos/{self.s.repository}")
        if not repo.ok:
            if "404" in repo.stderr or "Not Found" in repo.stderr:
                if not self.confirm:
                    raise NeedsConfirmation(
                        f"{self.s.repository} does not exist. Creating it makes a public repository and a GHCR package "
                        "under the owner's account (design D17); run just run-golden-path --confirm=yes to go ahead")
                notes.append(f"{self.s.repository} will be created")
            else:
                raise CheckFailed(repo.why())
        else:
            notes.append(f"{self.s.repository} exists")
            self.skip_to_release = self.production_runs_head()
            if self.skip_to_release:
                notes.append("production already runs the head commit: stages 1 to 8 are verified, not redone")
        return "; ".join(notes)

    def production_runs_head(self) -> bool:
        try:
            production = self.binding("production")
            if production is None:
                return False
            image = self.release_image(str(production.get("spec", {}).get("releaseName", "")))
            return bool(image) and image_tag(image) == self.head()
        except CheckFailed:
            return False

    def osp_create(self) -> str:
        argv = ["osp", "app", "create", self.s.app, "--team", self.s.team, "--format", "json"]
        result = self.runner(argv, env=self.osp_env(), timeout=self.remaining(2400))
        if result.ok:
            try:
                document = json.loads(result.stdout)
            except json.JSONDecodeError:
                document = {}
            steps = document.get("steps", []) if isinstance(document, dict) else []
            acted = [f"{s.get('kind')} {s.get('result')}" for s in steps if s.get("result") != "unchanged"]
            return "osp app create: " + (", ".join(acted) or "every step unchanged")
        failure = osp_failure(result.stderr) or {"step": "osp", "message": result.why()}
        if failure.get("step") == "package":
            self.package_blocked = True
            return f"osp stopped at its package step ({failure.get('message', '')}); the image stage decides"
        evidence = f"osp app create failed at step {failure.get('step')}: {failure.get('message')}"
        if failure.get("hint"):
            evidence += f" (hint: {failure.get('hint')})"
        if failure.get("step") == "development":
            try:
                self.registered()
            except CheckFailed as exc:
                evidence += f"; registration: {exc}"
        raise CheckFailed(evidence)

    def create(self) -> str:
        detail = self.osp_create()
        self.sha = self.head()
        return f"{detail}; head {self.sha[:12]}"

    def create_2(self) -> str:
        detail = self.osp_create()
        self.sha2 = self.head()
        return f"{detail}; head {self.sha2[:12]}"

    def image_stage(self, sha: str) -> str:
        repository = f"{self.s.owner}/{self.s.app}"
        if cluster.ghcr_pullable(repository, sha):
            if self.package_blocked:
                self.package_blocked = False
                resumed = self.osp_create()
                if self.package_blocked:
                    raise CheckFailed(f"osp still stops at its package step: {resumed}")
                return f"ghcr.io/{repository}:{sha[:12]} pullable anonymously; osp resumed: {resumed}"
            return f"ghcr.io/{repository}:{sha[:12]} pullable anonymously"
        if not self.relay:
            raise CheckFailed(
                f"package ghcr.io/{repository} is private, so the cluster cannot pull it. Either make it public once in the "
                f"GitHub UI (https://github.com/users/{self.s.owner}/packages/container/{self.s.app}/settings), or re-run "
                "with --relay=yes to copy the image through this workstation; no Workload points at the image yet")
        return self.relay_image(sha)

    def relay_image(self, sha: str) -> str:
        """The opt-in relay (design D9): pull with a temporary docker login, stream to the server's
        Docker, import into the cluster, then let osp resume with OSP_PULL_CHECK=warn."""
        ref = self.image(sha)
        config = tempfile.mkdtemp(prefix=DOCKER_CONFIG_PREFIX)
        env = dict(os.environ, DOCKER_CONFIG=config)
        try:
            token = caplib.gh_env(self.s.owner)["GH_TOKEN"]
            login = self.runner(["docker", "login", "ghcr.io", "-u", self.s.owner, "--password-stdin"], input=token, env=env, timeout=60)
            if not login.ok:
                raise CheckFailed(f"docker login to ghcr.io failed: {login.why()}")
            pulled = self.runner(["docker", "pull", ref], env=env, timeout=self.remaining(600))
            if not pulled.ok:
                raise CheckFailed(f"docker pull {ref} failed: {pulled.why()}")
            server = os.environ.get("OSS_PLATFORM_SERVER", "u-server")
            stream = self.runner(["bash", "-c", 'docker save "$1" | ssh -o BatchMode=yes "$2" docker load', "-", ref, server],
                                 env=env, timeout=self.remaining(900))
            if not stream.ok:
                raise CheckFailed(f"streaming {ref} to the server failed: {stream.why()}")
            imported = self.runner(["just", "import-image", ref], timeout=self.remaining(600))
            if not imported.ok:
                raise CheckFailed(f"just import-image failed: {imported.why()}")
        finally:
            self.runner(["docker", "logout", "ghcr.io"], env=env, timeout=30)
            shutil.rmtree(config, ignore_errors=True)
        env = dict(self.osp_env(), OSP_PULL_CHECK="warn")
        resumed = self.runner(["osp", "app", "create", self.s.app, "--team", self.s.team, "--format", "json"],
                              env=env, timeout=self.remaining(2400))
        if not resumed.ok:
            failure = osp_failure(resumed.stderr) or {}
            raise CheckFailed(f"osp did not resume after the relay: step {failure.get('step')}: {failure.get('message')}")
        return f"{ref} relayed through the workstation and imported; osp resumed with OSP_PULL_CHECK=warn"

    def ci_green(self) -> str:
        sha = self.sha
        runs = self.gh_json(f"repos/{self.s.repository}/actions/workflows/CI.yml/runs?head_sha={sha}&per_page=5")
        run = (runs.get("workflow_runs") or [None])[0]
        if not run:
            raise CheckFailed(f"no CI.yml run for {sha[:12]}")
        if run.get("conclusion") != "success":
            raise CheckFailed(f"CI.yml for {sha[:12]} is {run.get('status')}/{run.get('conclusion')}: {run.get('html_url')}")
        listing = self.gh_json(f"repos/{self.s.repository}/actions/runs/{run['id']}/jobs?per_page=100")
        jobs = {j.get("name"): j.get("conclusion") for j in listing.get("jobs", [])}
        for job in ("Security / Result", "Publish"):
            if jobs.get(job) != "success":
                raise CheckFailed(f"{job} is {jobs.get(job, 'missing')} in {run.get('html_url')}")
        return f"{run.get('html_url')}: success, Security / Result and Publish succeeded"

    def registered(self) -> str:
        component = self.kube.get("components.openchoreo.dev", "-n", self.s.namespace, self.s.app)
        if component is None:
            raise CheckFailed(f"Component {self.s.namespace}/{self.s.app} does not exist")
        problems = []
        ctype = component_type(component)
        if ctype != self.s.component_type:
            problems.append(f"type {ctype}, want {self.s.component_type}; remedy: OSP_COMPONENT_TYPE={self.s.component_type} "
                            f"osp app create {self.s.app} --team {self.s.team}")
        owner = (component.get("metadata", {}).get("annotations") or {}).get("backstage.io/owner", "")
        if owner != f"group:default/team-{self.s.team}":
            problems.append(f"owner annotation {owner or '(none)'}, want group:default/team-{self.s.team}")
        workload = self.kube.get("workloads.openchoreo.dev", "-n", self.s.namespace, f"{self.s.app}-workload")
        if workload is None:
            problems.append(f"Workload {self.s.app}-workload does not exist")
        else:
            port, env = workload_port_env(workload)
            if port != self.s.port:
                problems.append(f"http endpoint port {port}, want {self.s.port} (the template's workload.yaml)")
            for key in ("OIDC_ISSUER", "OIDC_AUDIENCE", "OIDC_JWKS_URL"):
                if not env.get(key):
                    problems.append(f"{key} missing from the Workload: the template refuses to start without its identity settings")
            if env.get("OIDC_AUDIENCE") not in (None, self.s.app):
                problems.append(f"OIDC_AUDIENCE {env.get('OIDC_AUDIENCE')}, want {self.s.app} (workload.yaml is never edited)")
        if problems:
            raise CheckFailed("; ".join(problems))
        return f"{self.s.namespace}/{self.s.app}: {ctype}, port {self.s.port}, owner team-{self.s.team}, identity settings present"

    def set_audience(self, environment: str) -> str:
        """The D15 audience fallback as a workloadOverrides env entry on a release binding."""
        if not self.s.oidc_audience:
            return ""
        binding = self.binding(environment)
        if binding is None:
            raise CheckFailed(f"ReleaseBinding {self.s.app}-{environment} does not exist")
        spec = binding.get("spec", {})
        if not with_env_entry(spec, "OIDC_AUDIENCE", self.s.oidc_audience):
            return f"{environment} already carries OIDC_AUDIENCE"
        patch = {"spec": {"workloadOverrides": spec["workloadOverrides"]}}
        done = self.kube.run("-n", self.s.namespace, "patch", "releasebindings.openchoreo.dev", f"{self.s.app}-{environment}",
                             "--type=merge", "-p", json.dumps(patch))
        if not done.ok:
            raise CheckFailed(f"cannot set OIDC_AUDIENCE on {self.s.app}-{environment}: {done.why()}")
        return f"OIDC_AUDIENCE={self.s.oidc_audience} set on {self.s.app}-{environment}"

    def binding_ready_on(self, environment: str, sha: str | None = None, release: str | None = None) -> tuple[str, str]:
        def probe() -> tuple[str, str] | None:
            binding = self.binding(environment)
            if binding is None:
                raise CheckFailed(f"{self.s.app}-{environment} does not exist")
            name = str(binding.get("spec", {}).get("releaseName", ""))
            if release and name != release:
                raise CheckFailed(f"{self.s.app}-{environment} binds {name}, want {release}")
            image = self.release_image(name)
            if sha and image_tag(image) != sha:
                raise CheckFailed(f"{self.s.app}-{environment} runs {image_tag(image)[:12] or image}, want {sha[:12]}")
            if not cluster.ready(binding):
                raise CheckFailed(f"{self.s.app}-{environment} not Ready: {cluster.condition_message(binding)}")
            return name, image

        result: list[tuple[str, str]] = []

        def record() -> str | None:
            got = probe()
            if got is None:
                return None
            result.append(got)
            return "ok"

        self.wait(f"{self.s.app}-{environment} Ready", record)
        return result[-1]

    def development(self, sha: str) -> str:
        notes = [n for n in [self.set_audience("development")] if n]
        release, _ = self.binding_ready_on("development", sha=sha)
        _, host, prefix = cluster.route(self.kube, self.s.app, "development")

        def endpoint() -> str | None:
            health = cluster.app_get(host, prefix, "/health")
            data = health.json() if health.status == 200 else None
            build = str(((data or {}).get("metadata") or {}).get("buildSha", ""))
            if build != sha:
                raise CheckFailed(f"/health answers {health.status} with buildSha {build[:12] or '(none)'}")
            anonymous = cluster.app_get(host, prefix, self.s.sample_route)
            if anonymous.status != 401:
                raise CheckFailed(f"{self.s.sample_route} without a token answered {anonymous.status}, want 401")
            authorised = cluster.app_get(host, prefix, self.s.sample_route, token=self.token())
            if authorised.status != 200:
                raise CheckFailed(f"{self.s.sample_route} with the platform token answered {authorised.status}, want 200")
            return "ok"

        self.wait("the development endpoint", endpoint, interval=5)
        notes.append(f"{self.s.app}-development Ready on {release} ({sha[:12]}); /health buildSha matches; "
                     f"{self.s.sample_route} 401 without and 200 with a token")
        return "; ".join(notes)

    def policy(self, sha: str) -> str:
        return policy_data.record(self.image(sha), sha, self.runner)

    def staging(self, sha: str) -> str:
        development = self.binding("development")
        release = str((development or {}).get("spec", {}).get("releaseName", ""))
        if not release:
            raise CheckFailed(f"{self.s.app}-development has no release to promote")
        staging = self.binding("staging")
        if staging is None or staging.get("spec", {}).get("releaseName") != release:
            done = self.occ("component", "deploy", self.s.app, "-n", self.s.namespace, "-p", self.s.project, "--to", "staging")
            if not done.ok:
                raise CheckFailed(f"occ component deploy --to staging failed: {done.why()}")
        notes = [n for n in [self.set_audience("staging")] if n]
        self.binding_ready_on("staging", sha=sha, release=release)
        notes.append(f"{self.s.app}-staging Ready on {release}, the development release")
        return "; ".join(notes)

    def rollout(self) -> dict[str, Any] | None:
        found = cluster.production_rollouts(self.kube, self.s.app)
        return found[0] if found else None

    def release_canary(self, release: str) -> str:
        note = ensure_record(self.s, self.runner)
        done = self.runner(["just", "release-canary", self.s.app, release, self.s.namespace], timeout=self.remaining(900))
        if not done.ok:
            raise CheckFailed(f"just release-canary failed: {done.why()}")
        return note

    def production(self) -> str:
        staging = self.binding("staging")
        release = str((staging or {}).get("spec", {}).get("releaseName", ""))
        if not release:
            raise CheckFailed(f"{self.s.app}-staging has no release")
        production = self.binding("production")
        notes = []
        live = str((production or {}).get("spec", {}).get("releaseName", "")) if production else ""
        rollout = self.rollout()
        if production is None or live != release:
            if rollout is not None and rollout.get("status", {}).get("phase") == "Paused":
                promoted = self.runner(["just", "promote-rollout", self.s.app, self.s.namespace, "--full"], timeout=600)
                notes.append("promoted the paused canary first" if promoted.ok else f"promote failed: {promoted.why()}")
            notes.append(self.release_canary(release))
            notes.append(f"release-canary {release}")
        else:
            notes.append(f"production already binds {release}")

        def healthy() -> str | None:
            current = self.rollout()
            if current is None:
                raise CheckFailed("no production Rollout yet")
            status = current.get("status", {})
            if status.get("phase") == "Paused":
                self.runner(["just", "promote-rollout", self.s.app, self.s.namespace, "--full"], timeout=600)
                raise CheckFailed("the Rollout was paused; promoted it fully")
            if status.get("phase") != "Healthy" or int(status.get("readyReplicas") or 0) != 4:
                raise CheckFailed(f"Rollout {status.get('phase')} with {status.get('readyReplicas') or 0}/4 ready")
            return f"Rollout {current['metadata']['name']} Healthy 4/4"

        notes.append(self.wait("production Healthy 4/4", healthy))
        return "; ".join(notes)

    def file_text(self, path: str, ref: str = "HEAD") -> str:
        data = self.gh_json(f"repos/{self.s.repository}/contents/{path}?ref={ref}")
        return base64.b64decode(data["content"]).decode()

    def release_files(self, ref: str = "HEAD") -> tuple[str, str, dict[str, str]]:
        """(old version, new version, {path: new content}): the patch bump of .project-version and
        the version of docs/api/openapi.json, which the template's check-openapi compares (spike S7)."""
        version = self.file_text(".project-version", ref).strip()
        new = bump_patch(version)
        files = {".project-version": new + "\n"}
        try:
            files[OPENAPI_FILE] = openapi_with_version(self.file_text(OPENAPI_FILE, ref), new)
        except CheckFailed:
            pass
        return version, new, files

    def commit_files(self, head: str, files: dict[str, str], headline: str, branch: str = "main") -> str:
        """One commit with every file, through GraphQL createCommitOnBranch (signed by GitHub)."""
        mutation = ("mutation($input: CreateCommitOnBranchInput!) "
                    "{ createCommitOnBranch(input: $input) { commit { oid url } } }")
        additions = [{"path": path, "contents": base64.b64encode(text.encode()).decode()} for path, text in files.items()]
        body = json.dumps({"query": mutation, "variables": {"input": {
            "branch": {"repositoryNameWithOwner": self.s.repository, "branchName": branch},
            "message": {"headline": headline},
            "expectedHeadOid": head,
            "fileChanges": {"additions": additions},
        }}})
        done = self.gh("api", "graphql", "--input", "-", input=body)
        data = json.loads(done.stdout) if done.stdout.strip().startswith("{") else {}
        commit = ((data.get("data") or {}).get("createCommitOnBranch") or {}).get("commit") or {}
        if not done.ok or not commit.get("oid"):
            errors = "; ".join(str(e.get("message")) for e in data.get("errors", [])) or done.why()
            raise CheckFailed(f"createCommitOnBranch on {branch} was refused: {errors}")
        return str(commit["oid"])

    def release_commit(self) -> str:
        """A one-patch release: .project-version and the OpenAPI document's version in one commit."""
        head = self.head()
        version, new, files = self.release_files(head)
        try:
            self.sha2 = self.commit_files(head, files, f"chore(release): {new}")
        except CheckFailed as exc:
            log(f"    direct commit refused ({exc}); opening a pull request instead (spike S9)")
            return self.release_pull_request(head, files, new)
        return f"{version} → {new} ({', '.join(files)}) in commit {self.sha2[:12]}, signed by GitHub"

    def release_pull_request(self, head: str, files: dict[str, str], new: str) -> str:
        """The S9 fallback: the release on a branch, a pull request, squash-merged once its checks pass."""
        branch = f"release-{new}"
        created = self.gh("api", "-X", "POST", f"repos/{self.s.repository}/git/refs", "-f", f"ref=refs/heads/{branch}",
                          "-f", f"sha={head}")
        if not created.ok:
            raise CheckFailed(f"cannot create branch {branch}: {created.why()}")
        self.commit_files(head, files, f"chore(release): {new}", branch)
        made = self.gh("pr", "create", "-R", self.s.repository, "--head", branch, "--base", "main",
                       "--title", f"chore(release): {new}", "--body", "Release commit of the capstone golden path.")
        if not made.ok:
            raise CheckFailed(f"cannot open the release pull request: {made.why()}")
        url = made.stdout.strip().splitlines()[-1]
        merged = self.gh("pr", "merge", url, "--squash", "--auto")
        if not merged.ok:
            raise CheckFailed(f"cannot merge {url}: {merged.why()}")
        number = url.rsplit("/", 1)[-1]
        path = f"repos/{self.s.repository}/pulls/{number}"
        self.wait(f"{url} merged", lambda: "merged" if self.gh_json(path).get("merged") else None, 20)
        self.sha2 = self.head()
        return f"{new} through {url} (squash-merged), commit {self.sha2[:12]}"

    def production_canary(self) -> str:
        staging = self.binding("staging")
        release = str((staging or {}).get("spec", {}).get("releaseName", ""))
        production = self.binding("production")
        if production is not None and production.get("spec", {}).get("releaseName") != release:
            self.release_canary(release)

        def paused() -> str | None:
            rollout = self.rollout()
            if rollout is None:
                raise CheckFailed("no production Rollout")
            status = rollout.get("status", {})
            if status.get("phase") != "Paused" or status.get("currentStepIndex") != 1:
                raise CheckFailed(f"Rollout {status.get('phase')} at step {status.get('currentStepIndex')}")
            namespace, name = rollout["metadata"]["namespace"], rollout["metadata"]["name"]
            canary_hash = str(status.get("currentPodHash", ""))
            stable_hash = str(status.get("stableRS", ""))
            pods = self.kube.items("pods", "-n", namespace, "-l", f"openchoreo.dev/component={self.s.app}")
            ready = [p for p in pods if cluster.ready(p)]
            canary = [p for p in ready if (p["metadata"].get("labels") or {}).get("rollouts-pod-template-hash") == canary_hash]
            stable = [p for p in ready if (p["metadata"].get("labels") or {}).get("rollouts-pod-template-hash") == stable_hash]
            if len(canary) != 1 or len(stable) != 3:
                raise CheckFailed(f"{len(canary)} canary and {len(stable)} stable pods Ready, want 1 and 3")
            runs = self.kube.items("analysisruns.argoproj.io", "-n", namespace)
            mine = [r for r in runs if any(o.get("name") == name for o in r["metadata"].get("ownerReferences", []))
                    and (r["metadata"].get("labels") or {}).get("rollouts-pod-template-hash") == canary_hash]
            if not mine or mine[-1].get("status", {}).get("phase") not in ("Running", None, ""):
                raise CheckFailed(f"no Running background AnalysisRun for the canary ({[r.get('status', {}).get('phase') for r in mine]})")
            return f"{namespace}/{name} paused at step 1: 1 canary ({canary_hash}) and 3 stable pods Ready, AnalysisRun Running"

        detail = self.wait("the canary paused at step 1", paused)
        constraints = self.kube.items("constraints")
        total = sum(int(c.get("status", {}).get("totalViolations") or 0) for c in constraints)
        if total:
            raise CheckFailed(f"{detail}; but Gatekeeper's audit reports {total} violation(s) (just list-violations)")
        rollout = self.rollout() or {}
        namespace = rollout.get("metadata", {}).get("namespace", "")
        denials = self.denials(namespace, str(rollout.get("metadata", {}).get("name", "")))
        if denials:
            raise CheckFailed(f"{detail}; but Gatekeeper denied after the canary ReplicaSet: {denials[0]}")
        return detail + "; no denial event, audit 0 violations"

    def denials(self, namespace: str, rollout: str) -> list[str]:
        from checks import CapstoneChecks

        return CapstoneChecks(self.s, self.kube).denials_since_current_replicaset(namespace, rollout)

    # --- the engine ---------------------------------------------------------------------------

    def stages(self) -> list[tuple[str, Callable[[], str], int]]:
        t = self.s.timeout
        return [
            ("preflight", self.preflight, t("preflight", 120)),
            ("create", self.create, t("create", 2400)),
            ("image", lambda: self.image_stage(self.sha), t("image", 900)),
            ("ci-green", self.ci_green, t("ci-green", 60)),
            ("registered", self.registered, t("registered", 60)),
            ("development", lambda: self.development(self.sha), t("development", 600)),
            ("policy-data", lambda: self.policy(self.sha), t("policy-data", 600)),
            ("staging", lambda: self.staging(self.sha), t("staging", 600)),
            ("production", self.production, t("production", 900)),
            ("release-commit", self.release_commit, t("release-commit", 300)),
            ("create-2", self.create_2, t("create", 2400)),
            ("image-2", lambda: self.image_stage(self.sha2), t("image", 900)),
            ("development-2", lambda: self.development(self.sha2), t("development", 600)),
            ("policy-data-2", lambda: self.policy(self.sha2), t("policy-data", 600)),
            ("staging-2", lambda: self.staging(self.sha2), t("staging", 600)),
            ("production-canary", self.production_canary, t("production", 900)),
        ]

    def run(self) -> int:
        start_all = self.clock()
        failed = False
        for name, fn, timeout in self.stages():
            if failed:
                self.writer.record(name, "fail", 0, "not run: an earlier stage failed")
                continue
            if self.skip_to_release and name in STAGES[1:9]:
                if name == "create":
                    self.sha = self.head()
                self.marks.setdefault(name, self.clock())
                self.writer.record(name, "pass", 0, "verified and skipped: production already runs the head commit")
                continue
            start = self.clock()
            self.marks[name] = start
            self.deadline = start + timeout
            log(f"--> {name} (timeout {timeout}s)")
            try:
                detail = fn() or ""
                status = "pass"
            except CheckSkipped as exc:
                status, detail = "pass", f"already true: {exc}"
            except CheckFailed as exc:
                status, detail = "fail", str(exc)
                failed = True
            seconds = self.clock() - start
            self.marks[name + ":end"] = self.clock()
            self.results.append(StageResult(name, status, seconds, detail))
            self.writer.record(name, status, seconds, detail)
        self.cleanup()
        summary = self.summary(self.clock() - start_all)
        print(summary, flush=True)
        return 1 if failed else 0

    def cleanup(self) -> None:
        """Remove the run-private occ home: occ wrote the automation client's secret into it."""
        if self.occ_home:
            shutil.rmtree(self.occ_home, ignore_errors=True)
            self.occ_home = ""

    def summary(self, total: float) -> str:
        def span(a: str, b: str) -> str:
            if a in self.marks and b + ":end" in self.marks:
                return caplib.duration(self.marks[b + ":end"] - self.marks[a])
            return "not reached"

        return (f"create to development {span('create', 'development')}, create to production {span('create', 'production')}, "
                f"release commit to canary {span('release-commit', 'production-canary')} (total {caplib.duration(total)})")


def main(args: Sequence[str]) -> int:
    confirm, relay = parse_args(args)
    if caplib.run_here():
        raise UsageError("run-golden-path writes the release record and policy data into the git checkout, so it runs on the "
                         "workstation, not where the platform lives")
    settings = caplib.load_settings()
    stop_signals_interrupt()
    path = GoldenPath(settings, confirm, relay)
    try:
        return path.run()
    except NeedsConfirmation as exc:
        print(f"error: {exc}", flush=True)
        return 2
    finally:
        saved = {s: signal.signal(s, signal.SIG_IGN) for s in (signal.SIGINT, signal.SIGTERM, signal.SIGHUP)}
        try:
            path.cleanup()
        finally:
            for signum, handler in saved.items():
                signal.signal(signum, handler)


def import_main(args: Sequence[str]) -> int:
    """`just import-image <ref>` on the server: k3d image import into the platform cluster."""
    if len(args) != 1 or not policy_data.IMAGE.fullmatch(args[0]):
        raise UsageError("usage: import-image ghcr.io/u-ways/<app>:<40-hex sha>")
    present = caplib.run(["docker", "image", "inspect", args[0]], timeout=60)
    if not present.ok:
        print(f"error: {args[0]} is not in the server's Docker image store; stream it first (docker save | ssh … docker load)")
        return 1
    done = caplib.run(["k3d", "image", "import", args[0], "-c", "oss-platform"], timeout=600)
    print(done.stdout.strip() or done.stderr.strip())
    return 0 if done.ok else 1
