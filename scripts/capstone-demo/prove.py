"""`just prove-capstone` and `just record-evidence` (add-capstone-demo design D14 and D16).

prove-capstone runs, into one report: the platform verify layers (registry `platform = true`, so
nothing about the demo app can fail before it exists), the golden path, the team lifecycle proof,
the drill, and a full verify. A failing proof phase stops the later proof phases; the final verify
always runs. With --rebuild=yes --confirm=yes it first tears the platform down and brings it up
again (D16's order), then logs in with the new automation credentials: the rebuild generated a new
client secret and new signing keys, so the operator's own occ token no longer works. The token is
exported as OSP_OPENCHOREO_TOKEN to every later layer (osp reads it before the occ context) and
fetched again before each phase, since tokens last an hour. record-evidence turns the newest complete proof into the sanitised snapshot
docs/evidence/capstone-proof.{md,json}, which the owner commits.
"""

from __future__ import annotations

import dataclasses
import json
import os
import pathlib
import re
import time
from collections.abc import Callable, Sequence
from typing import Any

import caplib
import catalogue
import policy_data
import registry
import report
import runner
from caplib import ROOT, CheckFailed, Row, UsageError, log

PROOF_PHASES = ("golden-path-run", "team-lifecycle", "drill")
REBUILD = (
    ("delete-cluster",),
    ("create-platform",),
    ("apply-drill",),
    ("apply-releases",),
)
TOKEN_ENV = "OSP_OPENCHOREO_TOKEN"
EVIDENCE_MD = ROOT / "docs" / "evidence" / "capstone-proof.md"
EVIDENCE_JSON = ROOT / "docs" / "evidence" / "capstone-proof.json"
VERSION_KEYS = (
    "OPENCHOREO_VERSION", "ARGO_ROLLOUTS_VERSION", "GATEKEEPER_VERSION", "FALCO_VERSION", "GRAFANA_VERSION",
    "THUNDERID_CHART_VERSION", "KUBECTL_VERSION", "JUST_VERSION",
)


@dataclasses.dataclass
class Phase:
    name: str
    status: str
    seconds: float
    detail: str = ""


def parse_args(args: Sequence[str]) -> tuple[bool, bool]:
    rebuild = confirm = False
    for arg in args:
        match = re.fullmatch(r"--(rebuild|confirm)=(yes|no)", arg)
        if not match:
            raise UsageError(f"unknown argument {arg!r}: use --rebuild=yes|no and --confirm=yes|no")
        if match.group(1) == "rebuild":
            rebuild = match.group(2) == "yes"
        else:
            confirm = match.group(2) == "yes"
    return rebuild, confirm


class Prover:
    def __init__(
        self,
        reg: registry.Registry,
        rebuild: bool,
        confirm: bool,
        run_layers: Callable[[Sequence[registry.Layer]], tuple[list[Row], list[runner.LayerRun]]],
        recipe: Callable[[Sequence[str]], caplib.Result],
        repo_exists: Callable[[], bool],
        clock: Callable[[], float] = time.monotonic,
        login: Callable[[], str] | None = None,
    ) -> None:
        self.reg = reg
        self.rebuild = rebuild
        self.confirm = confirm
        self.run_layers = run_layers
        self.recipe = recipe
        self.repo_exists = repo_exists
        self.clock = clock
        self.login = login
        self.logged_in = False
        self.phases: list[Phase] = []
        self.rows: list[Row] = []
        self.runs: list[runner.LayerRun] = []

    def check_gate(self) -> None:
        if self.rebuild and not self.confirm:
            raise UsageError("--rebuild=yes deletes the cluster: add --confirm=yes to go ahead")
        if not self.confirm and not self.repo_exists():
            raise UsageError("the demo repository does not exist; the golden path would create it: add --confirm=yes")

    def fresh_login(self, name: str, record_pass: bool = True) -> bool:
        """A client-credentials token of the automation client in OSP_OPENCHOREO_TOKEN (design D16);
        a refresh before a phase is recorded only when it fails."""
        if self.login is None:
            raise UsageError("prove-capstone needs a login to rebuild")
        start = self.clock()
        try:
            os.environ[TOKEN_ENV] = self.login()
        except CheckFailed as exc:
            self.phases.append(Phase(name, "fail", self.clock() - start, str(exc)))
            log(f"error: the automation login failed: {exc}")
            return False
        self.logged_in = True
        if record_pass:
            self.phases.append(Phase(name, "pass", self.clock() - start, f"{TOKEN_ENV} from the new automation client secret"))
        return True

    def phase(self, name: str, layers: Sequence[registry.Layer]) -> bool:
        log(f"=== phase {name}: {' '.join(layer.id for layer in layers)}")
        if self.logged_in:
            self.fresh_login(f"login:{name}", record_pass=False)
        start = self.clock()
        rows, runs = self.run_layers(layers)
        failed = [r.check for r in rows if r.status == "fail"]
        self.phases.append(Phase(name, "fail" if failed else "pass", self.clock() - start, ", ".join(failed[:5])))
        self.runs.extend(runs)
        if name in PROOF_PHASES:
            self.rows.extend(rows)
        elif name == "verify":
            self.rows.extend(rows)
        return not failed

    def run(self) -> int:
        self.check_gate()
        if self.rebuild:
            for step in REBUILD:
                start = self.clock()
                done = self.recipe(step)
                self.phases.append(Phase("rebuild:" + step[0], "pass" if done.ok else "fail", self.clock() - start,
                                         "" if done.ok else done.why()))
                if not done.ok:
                    log(f"error: just {step[0]} failed; the proof stops before its phases")
                    return 1
            if not self.fresh_login("rebuild:login"):
                return 1
        verify_layers = self.reg.select([], "verify")
        platform = [layer for layer in verify_layers if layer.platform]
        stop = not self.phase("platform-verify", platform)
        for name in PROOF_PHASES:
            if stop:
                self.phases.append(Phase(name, "fail", 0, "not run: an earlier phase failed"))
                for check in self.reg.get(name).declared:
                    self.rows.append(Row(name, check, "fail", 0, "not run: an earlier phase failed"))
                continue
            stop = not self.phase(name, [self.reg.get(name)])
        final = [layer for layer in verify_layers if layer.id != "evidence"]
        self.phase("verify", final)
        return 1 if any(p.status == "fail" for p in self.phases) else 0


def main(args: Sequence[str]) -> int:
    rebuild, confirm = parse_args(args)
    if caplib.run_here():
        raise UsageError("prove-capstone drives the golden path from the workstation's git checkout; run it there")
    reg = registry.load()
    cat = catalogue.load()
    settings = caplib.load_settings()
    started = caplib.utcnow()
    runner.sigterm_as_interrupt()
    log_dir = caplib.EVIDENCE_DIR / f"{caplib.stamp(started)}-prove-logs"

    def run_layers(layers: Sequence[registry.Layer]) -> tuple[list[Row], list[runner.LayerRun]]:
        local = [layer for layer in layers if layer.host in ("workstation", "any")]
        remote = [layer for layer in layers if layer.host == "server"]
        rows, runs = runner.run_layers(local, reg, False, log_dir, "workstation")
        if remote:
            got, got_runs = runner.run_hop(remote, reg)
            rows += got
            runs += got_runs
        return runner.merge_residue(rows), runs

    def recipe(step: Sequence[str]) -> caplib.Result:
        log(f"=== rebuild: just {' '.join(step)}")
        return caplib.run(["just", *step], timeout=5400)

    def repo_exists() -> bool:
        return caplib.run(["gh", "api", f"repos/{settings.repository}"], timeout=60, env=caplib.gh_env(settings.owner)).ok

    def login() -> str:
        import cluster

        log(f"=== login: a client-credentials token of {cluster.AUTOMATION_CLIENT}")
        return cluster.client_token(cluster.automation_secret(cluster.Kube(False)))

    prover = Prover(reg, rebuild, confirm, run_layers, recipe, repo_exists, login=login)
    start = time.monotonic()
    interrupted = False
    try:
        status = prover.run()
    except runner.Interrupted as exc:
        interrupted, status = True, 130
        log(f"interrupted during {exc}")
    seconds = time.monotonic() - start
    rows = runner.merge_residue(prover.rows)
    lines = catalogue.rubric(cat, reg, rows)
    footer = [f"phase {p.name}: {p.status.upper()} ({caplib.duration(p.seconds)}){' ' + p.detail if p.detail else ''}"
              for p in prover.phases]
    text = report.render(rows, lines, len({r.layer for r in rows if r.layer != 'runner'}), seconds, footer)
    directory = report.write(
        "prove", text, rows, lines,
        {"started": caplib.iso(started), "seconds": round(seconds, 1), "commit": caplib.git_commit(), "host": "workstation",
         "partial": interrupted, "rebuild": rebuild, "phases": [dataclasses.asdict(p) for p in prover.phases],
         "layers": [r.to_json() for r in prover.runs]},
    )
    print(text)
    print(f"report: {caplib.rel(directory / 'report.md')}")
    return status


# --- record-evidence --------------------------------------------------------------------------------


def latest_prove(base: pathlib.Path = caplib.EVIDENCE_DIR) -> dict[str, Any] | None:
    reports = sorted(base.glob("*-prove*/report.json")) if base.exists() else []
    for path in reversed(reports):
        try:
            return dict(json.loads(path.read_text(encoding="utf-8")), _path=caplib.rel(path))
        except (OSError, json.JSONDecodeError):
            continue
    return None


def refusal(data: dict[str, Any], reg: registry.Registry) -> list[str]:
    """What makes a proof unfit for the committed evidence: a failure, a partial run, a proof phase
    that did not run."""
    problems = []
    if data.get("result") != "PASS":
        failed = [r["check"] for r in data.get("rows", []) if r.get("status") == "fail"]
        problems.append(f"the run failed: {', '.join(failed[:5]) or 'see the report'}")
    if data.get("partial"):
        problems.append("the run was partial (interrupted)")
    checks = {r.get("check"): r.get("status") for r in data.get("rows", [])}
    for phase in PROOF_PHASES:
        missing = [c for c in reg.get(phase).declared if checks.get(c) not in ("pass", "warn")]
        if missing:
            problems.append(f"{phase} did not pass: {', '.join(missing[:3])}{' …' if len(missing) > 3 else ''}")
    return problems


def render_evidence(data: dict[str, Any], versions: dict[str, str]) -> tuple[str, dict[str, Any]]:
    def image_and_commit(match: re.Match[str]) -> str:
        image, commit = match.group().rsplit(":", 1)
        return f"{image} (commit {commit})"

    rows = [{k: r.get(k) for k in ("layer", "check", "status", "seconds", "detail")} for r in data.get("rows", [])]
    for row in rows:
        row["detail"] = policy_data.IMAGE.sub(image_and_commit, caplib.redact(str(row.get("detail") or "")))
    stages = [r for r in rows if str(r["check"]).startswith("golden-path-run.")]
    document = {
        "v": 1,
        "kind": "prove",
        "started": data.get("started"),
        "commit": data.get("commit"),
        "seconds": data.get("seconds"),
        "result": data.get("result"),
        "versions": {k: versions[k] for k in VERSION_KEYS if k in versions},
        "phases": data.get("phases", []),
        "rows": rows,
        "rubric": data.get("rubric", []),
    }
    lines = [
        "# Capstone proof",
        "",
        "Written by `just record-evidence` from the latest complete `just prove-capstone` run; do not edit by",
        "hand. `just verify` re-reports these rows in its `evidence` layer while the proof is recent.",
        "",
        f"- Started: {data.get('started')}",
        f"- Commit: `{data.get('commit')}`",
        f"- Duration: {caplib.duration(float(data.get('seconds') or 0))}",
        f"- Result: {data.get('result')}",
        "",
        "## Versions",
        "",
        "| Key | Version |",
        "| --- | --- |",
        *[f"| `{k}` | {v} |" for k, v in document["versions"].items()],
        "",
        "## Phases",
        "",
        "| Phase | Status | Duration |",
        "| --- | --- | --- |",
        *[f"| {p.get('name')} | {str(p.get('status')).upper()} | {caplib.duration(float(p.get('seconds') or 0))} |"
          for p in data.get("phases", [])],
        "",
        "## Golden-path stages",
        "",
        "| Stage | Status | Duration | Evidence |",
        "| --- | --- | --- | --- |",
        *[f"| `{r['check']}` | {str(r['status']).upper()} | {caplib.duration(float(r.get('seconds') or 0))} | "
          f"{str(r['detail']).replace('|', '/')} |" for r in stages],
        "",
        "## Rubric",
        "",
        "| Line | Points | Status |",
        "| --- | --- | --- |",
        *[f"| {line.get('title')} ({line.get('id')}) | {line.get('points')} | {line.get('status')} {line.get('note', '')} |"
          for line in data.get("rubric", [])],
        "",
        "## Checks",
        "",
        "| Check | Status | Duration | Detail |",
        "| --- | --- | --- | --- |",
        *[f"| `{r['check']}` | {str(r['status']).upper()} | {caplib.duration(float(r.get('seconds') or 0))} | "
          f"{str(r['detail']).replace('|', '/')} |" for r in rows],
        "",
    ]
    return "\n".join(lines), document


def record_main(args: Sequence[str]) -> int:
    if args:
        raise UsageError("usage: record-evidence")
    reg = registry.load()
    data = latest_prove()
    if data is None:
        print("error: no prove-capstone report under .evidence/capstone/; run just prove-capstone")
        return 1
    problems = refusal(data, reg)
    if problems:
        print(f"error: {data['_path']} cannot be recorded: " + "; ".join(problems))
        return 1
    text, document = render_evidence(data, caplib.read_versions())
    payload = json.dumps(document, indent=2, ensure_ascii=False) + "\n"
    leaks = caplib.leaks(text) + caplib.leaks(payload)
    if leaks:
        print(f"error: the summary would still hold {', '.join(sorted(set(leaks)))}; nothing was written")
        return 1
    EVIDENCE_MD.parent.mkdir(parents=True, exist_ok=True)
    EVIDENCE_MD.write_text(text, encoding="utf-8")
    EVIDENCE_JSON.write_text(payload, encoding="utf-8")
    print(f"wrote {caplib.rel(EVIDENCE_MD)} and {caplib.rel(EVIDENCE_JSON)} from {data['_path']}")
    print(f"git add {caplib.rel(EVIDENCE_MD)} {caplib.rel(EVIDENCE_JSON)}")
    return 0
