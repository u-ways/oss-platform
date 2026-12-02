"""The ten-minute demo (add-capstone-demo design D12): `just run-demo <step>` on the workstation,
`just run-demo-step <step>` for the cluster side, and `just prepare-demo` for the T-30 check.

Local steps read local state and run in place; cluster steps run on the server through the
delegated recipe, reusing the check and drill code one step at a time. The `falco` step starts
`just start-falco-demo` with the presenter's terminal attached and nothing captured, so the
delegation sees a terminal, uses `ssh -t`, and the shell rule (proc.tty != 0) fires.
"""

from __future__ import annotations

import json
import pathlib
import secrets
import subprocess
import time
from collections.abc import Callable, Sequence
from typing import Any

import caplib
import cluster
from caplib import ROOT, CheckFailed, UsageError

STEPS: dict[str, str] = {
    "overview": "the platform by plane and the one command that proves it",
    "verify": "the latest just verify: rubric and RESULT",
    "denials": "Gatekeeper denies a vulnerable image, a plain Deployment and a Rollout without a strategy in production",
    "falco": "a root shell in a watched pod, then its Falco alerts (needs a terminal)",
    "teams": "osp team list, then the teams controller restoring a stripped label",
    "golden-path": "the demo app: repository, CI, osp app list",
    "canary": "the paused canary: traffic split and the Rollouts dashboard",
    "promote": "promote the canary to Healthy",
    "abort": "start a canary and abort it back to stable",
    "auto-abort": "a canary that fails every second request aborts on its own",
    "wrap-up": "the retrospective's next steps",
    "reset": "(untimed) back to the demo's start state: the recorded release paused as a canary over the previous one",
}
TIMED_STEPS = tuple(s for s in STEPS if s != "reset")
LIVE_STEPS = ("verify", "denials", "falco", "teams", "golden-path", "canary", "promote", "abort", "auto-abort")
CLUSTER_STEPS = ("denials", "teams", "canary", "promote", "abort", "auto-abort", "reset")
# The verify layers prepare-demo runs after the reset. Each accepts the start state, a production
# Rollout paused at step 1 (progressive-delivery's production-rollouts-healthy does not).
FAST_LAYERS = ("docs", "evidence", "capstone")
DEMO_SHA = "a1b2c3d4e5f60718293a4b5c6d7e8f9012345678"


def say(text: str) -> None:
    print(text, flush=True)


# --- workstation: run-demo ----------------------------------------------------------------------


def list_steps() -> str:
    width = max(len(s) for s in STEPS)
    return "\n".join(f"  {name:<{width}}  {text}" for name, text in STEPS.items())


def overview() -> int:
    say("oss-platform: an internal developer platform on OpenChoreo, on one k3d node.")
    say("  experience  OpenChoreo portal · osp CLI · occ · Grafana · Argo Rollouts dashboard")
    say("  control     OpenChoreo API and controllers · ThunderID · the teams controller (teams as code)")
    say("  guardrails  Gatekeeper (CVE, coverage, non-root, production runs Rollouts) · Falco at runtime")
    say("  delivery    apps build in GitHub Actions and pull from GHCR; production is a canary Rollout with analysis")
    say("  proof       just verify (every layer, one table) · just prove-capstone (end to end)")
    return 0


def full_verify_report(base: pathlib.Path | None = None) -> tuple[pathlib.Path, dict[str, Any]] | None:
    """The newest report of a complete `just verify` (every verify layer, not interrupted, run on the
    workstation), so a subset run such as prepare-demo's fast layers never stands in for it."""
    import registry

    base = base or caplib.EVIDENCE_DIR
    wanted = {layer.id for layer in registry.load().select([], "verify")}
    for path in sorted(base.glob("*-verify*/report.json"), reverse=True) if base.exists() else []:
        try:
            data = json.loads(path.read_text(encoding="utf-8"))
        except (OSError, json.JSONDecodeError):
            continue
        selected = set(data.get("selected") or {str(r.get("layer")) for r in data.get("rows", [])})
        if data.get("kind") == "verify" and not data.get("partial") and wanted <= selected:
            return path, data
    return None


def latest_verify() -> int:
    found = full_verify_report()
    if found is None:
        say("no complete verify report yet: run just verify")
        return 1
    path, data = found
    for line in data.get("rubric", []):
        say(f"  {line['title']:<40} {line['points']:>3}  {line['status']} {line.get('note', '')}")
    say(f"{data.get('kind')} {data.get('started')}: RESULT {data.get('result')} {data.get('counts')}")
    say(f"report: {caplib.rel(path.with_suffix('.md'))}")
    return 0 if data.get("result") == "PASS" else 1


def golden_path_view(settings: caplib.Settings, runner: Callable[..., caplib.Result] = caplib.run) -> int:
    commands = (
        ["gh", "repo", "view", settings.repository, "--json", "name,repositoryTopics,templateRepository,url"],
        ["gh", "run", "list", "-R", settings.repository, "-w", "CI.yml", "-L", "3"],
        ["osp", "app", "list"],
    )
    for argv in commands:
        result = runner(argv, env=caplib.gh_env(settings.owner) if argv[0] == "gh" else None, timeout=120)
        say(f"$ {' '.join(argv)}\n{result.stdout.strip() or result.stderr.strip()}")
    return 0


def wrap_up() -> int:
    import docs_checks

    text = (ROOT / "docs" / "retrospective.md").read_text(encoding="utf-8")
    say("Next steps:\n" + docs_checks.sections(text).get("Next steps", "").strip())
    return 0


def run_interactive(argv: Sequence[str], call: Callable[..., int] = subprocess.call) -> int:
    """Start a step with the presenter's stdin, stdout and stderr: no pipe, nothing captured."""
    return call(list(argv), cwd=str(ROOT))


def main(args: Sequence[str], call: Callable[..., int] = subprocess.call) -> int:
    if not args:
        say("Demo steps (just run-demo <step>):\n" + list_steps())
        return 0
    if len(args) != 1 or args[0] not in STEPS:
        raise UsageError(f"unknown step {' '.join(args)}; one of: {', '.join(STEPS)}")
    step = args[0]
    if step == "overview":
        return overview()
    if step == "verify":
        return latest_verify()
    if step == "golden-path":
        return golden_path_view(caplib.load_settings())
    if step == "wrap-up":
        return wrap_up()
    if step == "falco":
        status = run_interactive(["just", "start-falco-demo"], call)
        if status != 0:
            say("fallback: just show-alerts 15m falco-test")
        return status
    return run_interactive(["just", "run-demo-step", step], call)


# --- server: run-demo-step -----------------------------------------------------------------------


def throwaway_namespace(kube: Any) -> str:
    name = f"verify-capstone-{secrets.token_hex(3)}"
    labels = {"openchoreo.dev/environment": "production", "oss-platform.dev/verify": "capstone"}
    manifest = {"apiVersion": "v1", "kind": "Namespace", "metadata": {"name": name, "labels": labels}}
    done = kube.run("create", "-f", "-", input=json.dumps(manifest))
    if not done.ok:
        raise CheckFailed(f"cannot create {name}: {done.why()}")
    return name


def denial_manifests(namespace: str) -> list[tuple[str, dict[str, Any]]]:
    import policy_data

    vulnerable = policy_data.deployment(namespace, "httpd:2.4", DEMO_SHA)
    vulnerable["metadata"]["name"] = "vulnerable"
    plain = policy_data.deployment(namespace, "nginxinc/nginx-unprivileged:1.27-alpine", DEMO_SHA)
    plain["metadata"]["name"] = "plain"
    plain["spec"]["replicas"] = 2
    rollout = {
        "apiVersion": "argoproj.io/v1alpha1",
        "kind": "Rollout",
        "metadata": {"name": "no-strategy", "namespace": namespace, "annotations": {"commit-sha": DEMO_SHA}},
        "spec": {"replicas": 2, "selector": {"matchLabels": {"app": "admission-check"}}, "template": plain["spec"]["template"]},
    }
    return [("a vulnerable image (httpd:2.4)", vulnerable), ("a plain Deployment in production", plain),
            ("a Rollout without a strategy", rollout)]


def demo_denials(kube: Any) -> int:
    namespace = throwaway_namespace(kube)
    admitted = 0
    try:
        for label, manifest in denial_manifests(namespace):
            result = kube.run("apply", "--dry-run=server", "-f", "-", input=json.dumps(manifest))
            if result.ok:
                admitted += 1
                say(f"ADMITTED {label}: the guardrail did not deny it")
            else:
                say(f"DENIED   {label}:\n  {caplib.first_line(result.stderr or result.stdout)}")
    finally:
        kube.run("delete", "namespace", namespace, "--wait=false")
    return 1 if admitted else 0


def demo_teams(kube: Any, sleep: Callable[[float], None] = time.sleep, clock: Callable[[], float] = time.monotonic,
               timeout: float = 60) -> int:
    label = "app.kubernetes.io/managed-by"
    namespace = "team-catalogue"
    before = ((kube.get("namespace", namespace) or {}).get("metadata", {}).get("labels") or {}).get(label)
    if not before:
        say(f"{namespace} carries no {label} label; nothing to show")
        return 1
    kube.run("label", "namespace", namespace, f"{label}-")
    say(f"removed {label} from {namespace}; waiting for the teams controller")
    start = clock()
    while clock() - start < timeout:
        labels = ((kube.get("namespace", namespace) or {}).get("metadata", {}).get("labels") or {})
        if labels.get(label) == before:
            say(f"restored after {clock() - start:.0f}s: the loop compares the cluster's state, not its own memory")
            return 0
        sleep(2)
    say(f"not restored within {timeout:.0f}s; restoring it by hand")
    kube.run("label", "namespace", namespace, f"{label}={before}", "--overwrite")
    return 1


def demo_state(drill: Any) -> str:
    s = drill.current()
    return f"phase {s.phase}, step {s.step}, canary {s.canary} ({s.canary_ready} ready), stable {s.stable} ({s.stable_ready} ready)"


def demo_canary(drill: Any) -> int:
    say(demo_state(drill))
    say(drill.split_measured())
    say("dashboard: http://localhost:3100/rollouts, namespace of the production cell")
    return 0


def demo_reset(drill: Any) -> int:
    """The demo's start state (design D12): the release recorded in releases/ paused at step 1 as
    the canary over the previous release, so `promote` ends on the recorded release and production
    matches releases/ again. With a single release, the canary is a marked copy of the recorded one."""
    drill.restore()
    if drill.mode() == "release":
        drill.bind(drill.previous)
        drill.until(f"{drill.previous} paused at step 1", lambda s: s.paused_first)
        drill.plugin("promote", "--full")
        drill.until(f"Healthy on {drill.previous}", lambda s: s.healthy and not s.aborted)
        drill.apply_record()
        how = f"{drill.recorded} as the canary over {drill.previous}"
    else:
        how = drill.start_canary()
    drill.until("a canary paused at step 1", lambda s: s.paused_first)
    say(f"start state ({how}): " + demo_state(drill))
    return 0


def step_main(args: Sequence[str]) -> int:
    import canary_drill

    if len(args) != 1 or args[0] not in CLUSTER_STEPS:
        raise UsageError(f"usage: run-demo-step <{'|'.join(CLUSTER_STEPS)}>")
    step = args[0]
    kube = cluster.Kube(True)
    if step == "denials":
        return demo_denials(kube)
    if step == "teams":
        return demo_teams(kube)
    drill = canary_drill.Drill(caplib.load_settings(), kube, caplib.RowWriter(path=""))
    drill.load_record()
    drill.snapshot = drill.binding()
    try:
        if step == "canary":
            return demo_canary(drill)
        if step == "promote":
            say(drill.promote_completes())
        elif step == "abort":
            say(drill.abort_returns_to_stable())
        elif step == "auto-abort":
            say(drill.auto_abort_on_errors())
        else:
            return demo_reset(drill)
    except CheckFailed as exc:
        say(f"failed: {exc}; fallback: the matching rows of docs/evidence/capstone-proof.md")
        return 1
    return 0


# --- workstation: prepare-demo -------------------------------------------------------------------

UIS: dict[str, tuple[tuple[str, int], str, str]] = {
    "portal": (cluster.OPENCHOREO, "openchoreo.localhost:8180", "/"),
    "grafana": (cluster.GRAFANA, "localhost:3000", "/api/health"),
    "rollouts": (cluster.ROLLOUTS, "localhost:3100", "/rollouts/"),
    "apps": (cluster.GATEWAY, "tunnel-check.openchoreoapis.localhost:19080", "/"),
}
TUNNEL_ROWS = {"portal": "openchoreo", "grafana": "grafana", "rollouts": "rollouts", "apps": "apps"}


def ui_answers(name: str, request: Callable[..., cluster.Response] = cluster.request) -> str | None:
    """None when the UI answers through its tunnel, else the reason."""
    address, host, path = UIS[name]
    try:
        resp = request(address, "GET", path, host=host, timeout=5)
    except CheckFailed as exc:
        return str(exc)
    if name != "apps" and resp.status >= 400:
        return f"HTTP {resp.status}"
    return None


def prepare(
    run_step: Callable[[], caplib.Result],
    probe: Callable[[str], str | None],
    policy_ok: Callable[[], str | None],
    fast_layers: Callable[[], caplib.Result],
) -> int:
    import docs_checks

    problems = []
    reset = run_step()
    say(("PASS" if reset.ok else "FAIL") + " production at the demo's start state")
    if not reset.ok:
        problems.append(f"reset: {reset.why()}")
    policy = policy_ok()
    say(("PASS" if policy is None else "FAIL") + " policy data for the recorded release" + (f": {policy}" if policy else ""))
    if policy:
        problems.append(policy)
    for name in UIS:
        why = probe(name)
        if why is None:
            say(f"PASS {name} answers through its tunnel")
        else:
            say(f"FAIL {name} is not ready ({why}): run just open-tunnels {TUNNEL_ROWS[name]}")
            problems.append(f"{name}: just open-tunnels {TUNNEL_ROWS[name]}")
    layers = fast_layers()
    say(("PASS" if layers.ok else "FAIL") + f" fast verify layers ({', '.join(FAST_LAYERS)})")
    if not layers.ok:
        problems.append("fast verify layers: see the table above")
    script = ROOT / "docs" / "demo-script.md"
    if script.exists():
        say("\nCue card:")
        for cells in docs_checks.demo_rows(script.read_text(encoding="utf-8")):
            say(f"  {cells[1]:>4}s  {cells[0]:<14} {cells[3][:70]}")
    if problems:
        say("\nNot ready: " + "; ".join(problems))
        return 1
    say("\nReady.")
    return 0


def policy_present(settings: caplib.Settings) -> str | None:
    import checks
    import policy_data

    recorded = checks.recorded_release(settings)
    if recorded is None or not recorded[1]:
        return f"no recorded release in releases/{settings.namespace}/{settings.app}/"
    image = recorded[1].split("@", 1)[0]
    sha = checks.image_tag(image)
    missing = []
    if f'"{policy_data.scan_key(image)}":' not in policy_data.CVE_FILE.read_text(encoding="utf-8"):
        missing.append(f"scan data for {policy_data.scan_key(image)}")
    if sha not in policy_data.COVERAGE_FILE.read_text(encoding="utf-8"):
        missing.append(f"coverage for {sha[:12]}")
    return ("missing " + " and ".join(missing) + ": run just record-policy-data") if missing else None


def prepare_main(args: Sequence[str]) -> int:
    if args:
        raise UsageError("usage: prepare-demo")
    if caplib.run_here():
        raise UsageError("prepare-demo checks the workstation's tunnels, so it runs on the workstation")
    settings = caplib.load_settings()

    def fast() -> caplib.Result:
        status = subprocess.call(["just", "verify", *FAST_LAYERS], cwd=str(ROOT))
        return caplib.Result(["just", "verify", *FAST_LAYERS], status, "", "")

    return prepare(lambda: caplib.run(["just", "run-demo-step", "reset"], timeout=1800), ui_answers,
                   lambda: policy_present(settings), fast)
