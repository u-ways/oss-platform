"""Commands of the teams controller (design "Controller design" of add-team-tenancy).

  run                      reconcile every interval until SIGTERM (the Deployment's command)
  once                     one pass; exit 0 unless it stopped or was partial
  plan --source -          what publishing the snapshot on stdin would do, read-only (plan-teams)
       [--observation F]   ... against a recorded observation instead of the cluster (tests)
  render-source --input -  validate rendered team files (JSON lines from render-source.sh) and
                           print the snapshot's SHA-256, then the canonical snapshot
  validate --input -       validate rendered team files; an empty set is valid ("no teams")
  status                   the last pass, its age, the IdP state and the hash (show-team-status)

Exit codes: 0 success; 1 a validation error, a stopped or partial pass, or an unusable answer;
2 bad usage.
"""

from __future__ import annotations

import argparse
import json
import os
import signal
import sys
import threading
from datetime import UTC, datetime
from pathlib import Path
from typing import Any

from . import APPROVAL_ANNOTATION, SOURCE_HASH_ANNOTATION
from . import config as config_mod
from . import source as source_mod
from .desired import Reference
from .idp import Idp
from .kube import Kube, KubeError, NotFound, path
from .model import ValidationError, parse_files, render_snapshot
from .observe import (
    ClusterUnavailable,
    IdpState,
    ReferenceMissing,
    cluster_from_dict,
    idp_from_dict,
    read_cluster,
    read_idp,
    read_reference,
)
from .plan import make_plan, render_text, stopped
from .reconcile import Reconciler
from .report import ActionLog, Health, Metrics, serve


def _read_entries(stream: Any) -> list[dict[str, Any]]:
    entries = []
    for number, line in enumerate(stream, 1):
        if not line.strip():
            continue
        try:
            entry = json.loads(line)
        except ValueError as err:
            raise ValidationError([f"input line {number}: not JSON: {err}"]) from None
        if not isinstance(entry, dict):
            raise ValidationError([f"input line {number}: expected an object with file and document"])
        entries.append(entry)
    return entries


def cmd_validate(args: argparse.Namespace, render: bool) -> int:
    try:
        teams = parse_files(_read_entries(sys.stdin))
    except ValidationError as err:
        for problem in err.problems:
            print(f"error: {problem}", file=sys.stderr)
        return 1
    if render:
        if not teams:
            print("error: teams/ holds no team file; publishing an empty set is refused", file=sys.stderr)
            return 1
        text, digest = render_snapshot(teams)
        print(digest)
        print(text)
        return 0
    if not teams:
        print("no teams")
    for team in teams:
        print(f"valid: {team.name}")
    return 0


def _clients(cfg: config_mod.Config) -> tuple[Kube, Idp]:
    host = os.environ.get("KUBERNETES_SERVICE_HOST")
    port = os.environ.get("KUBERNETES_SERVICE_PORT", "443")
    base = f"https://{host}:{port}" if host else "https://kubernetes.default.svc"
    return Kube(base), Idp(cfg.idp)


def cmd_run(args: argparse.Namespace, once: bool) -> int:
    cfg = config_mod.load(Path(args.config))
    kube, idp = _clients(cfg)
    log = ActionLog(sys.stdout)
    metrics = Metrics()
    health = Health(cfg.interval_seconds)
    reconciler = Reconciler(kube, idp, cfg, log, metrics, health, instance=os.environ.get("HOSTNAME", "teams-controller"))
    if once:
        result = reconciler.run_pass()
        return 0 if result.outcome in ("converged", "applied") else 1
    stop = threading.Event()

    def on_signal(signum: int, frame: object) -> None:
        stop.set()

    signal.signal(signal.SIGTERM, on_signal)
    signal.signal(signal.SIGINT, on_signal)
    server = serve(health, metrics, int(args.port))
    log.write("start", interval=cfg.interval_seconds, version="1")
    while not stop.is_set():
        try:
            reconciler.run_pass()
        except Exception as err:  # noqa: BLE001 (a pass must never end the loop)
            metrics.inc("teams_errors_total", "controller")
            log.write("error", target="controller", reason=f"{type(err).__name__}: {err}")
        stop.wait(cfg.interval_seconds)
    server.shutdown()
    log.write("stop", reason="signal")
    return 0


def cmd_plan(args: argparse.Namespace) -> int:
    cfg = config_mod.load(Path(args.config)) if Path(args.config).exists() else config_mod.Config()
    text = sys.stdin.read().strip()
    if "\n" in text:  # render-source output: the hash line, then the snapshot
        text = text.split("\n", 1)[1].strip()
    snapshot = source_mod.from_text(text, cfg)
    if isinstance(snapshot, source_mod.SourceProblem):
        sys.stdout.write(render_text(stopped(snapshot.reason, snapshot.detail, snapshot.hash)))
        return 1
    if args.observation:
        with open(args.observation, encoding="utf-8") as f:
            recorded = json.load(f)
        reference = Reference(recorded["reference"]["pipeline"], recorded["reference"]["environments"])
        cluster = cluster_from_dict(recorded["cluster"])
        idp_state: IdpState = idp_from_dict(recorded["idp"])
        approval = str(recorded.get("approval", ""))
        published_hash = str(recorded.get("published", ""))
    else:
        kube, idp = _clients(cfg)
        names = [t.name for t in snapshot.teams]
        try:
            reference = read_reference(kube, cfg)
            cluster = read_cluster(kube, cfg, names)
        except (ReferenceMissing, ClusterUnavailable) as err:
            print(f"error: {err}", file=sys.stderr)
            return 1
        idp_state = read_idp(idp, cfg, names, sorted({m for t in snapshot.teams for m in t.members}))
        approval = published_hash = ""
        try:
            published = kube.get(path("ConfigMap", cfg.controller_namespace, cfg.source_config_map))
            annotations = (published.get("metadata") or {}).get("annotations") or {}
            approval = str(annotations.get(APPROVAL_ANNOTATION, ""))
            published_hash = str(annotations.get(SOURCE_HASH_ANNOTATION, ""))
        except KubeError:
            pass
    plan = make_plan(snapshot.teams, reference, cluster, idp_state, cfg, snapshot.hash, approval)
    sys.stdout.write(render_text(plan, published=published_hash == snapshot.hash))
    return 0


def _age(finished: str, now: datetime | None = None) -> str:
    try:
        then = datetime.strptime(finished, "%Y-%m-%dT%H:%M:%SZ").replace(tzinfo=UTC)
    except ValueError:
        return "unknown"
    seconds = int(((now or datetime.now(UTC)) - then).total_seconds())
    return f"{seconds}s ago"


def format_status(doc: dict[str, Any], now: datetime | None = None) -> str:
    last = doc.get("pass") or {}
    lines = [
        f"hash       {(doc.get('source') or {}).get('hash') or '(none)'}",
        f"last pass  {_age(str(last.get('finishedAt', '')), now)} ({last.get('outcome', 'unknown')}, {last.get('durationMs', '?')} ms)",
        f"idp        {doc.get('idp', 'unknown')}",
    ]
    stop = doc.get("stop")
    if stop:
        lines.append(f"stopped    {stop.get('reason')}: {stop.get('detail')}")
    teams = doc.get("teams") or {}
    lines.append(f"teams      {len(teams)}")
    for name, team in sorted(teams.items()):
        extra = []
        if team.get("missingMembers"):
            extra.append("missing members: " + ", ".join(team["missingMembers"]))
        if team.get("errors"):
            extra.append("errors: " + "; ".join(team["errors"]))
        lines.append(f"  {name:<24} {team.get('state')}" + (f"  ({'; '.join(extra)})" if extra else ""))
    removals = doc.get("removals") or {}
    blocked = removals.get("blocked")
    if blocked:
        lines.append(f"blocked    mass-delete of {', '.join(blocked.get('teams', []))}: just approve-team-removal {blocked.get('hash')}")
    return "\n".join(lines) + "\n"


def cmd_status(args: argparse.Namespace) -> int:
    cfg = config_mod.load(Path(args.config)) if Path(args.config).exists() else config_mod.Config()
    kube, _ = _clients(cfg)
    try:
        cm = kube.get(path("ConfigMap", cfg.controller_namespace, cfg.status_config_map))
    except NotFound:
        print("error: no status yet: the controller has not finished a pass", file=sys.stderr)
        return 1
    except KubeError as err:
        print(f"error: cannot read the status: {err}", file=sys.stderr)
        return 1
    doc = json.loads((cm.get("data") or {}).get("status.json") or "{}")
    if args.json:
        print(json.dumps(doc, indent=2, sort_keys=True))
    else:
        sys.stdout.write(format_status(doc))
    return 0


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(prog="teams_controller", description="The oss-platform teams controller.")
    parser.add_argument("--config", default=str(config_mod.DEFAULT_PATH))
    sub = parser.add_subparsers(dest="command", required=True)
    run = sub.add_parser("run")
    run.add_argument("--port", default="8080")
    sub.add_parser("once")
    plan = sub.add_parser("plan")
    plan.add_argument("--source", required=True, choices=["-"])
    plan.add_argument("--observation")
    for name in ("render-source", "validate"):
        p = sub.add_parser(name)
        p.add_argument("--input", required=True, choices=["-"])
    status = sub.add_parser("status")
    status.add_argument("--json", action="store_true")
    args = parser.parse_args(argv)
    if args.command == "render-source":
        return cmd_validate(args, render=True)
    if args.command == "validate":
        return cmd_validate(args, render=False)
    if args.command == "plan":
        return cmd_plan(args)
    if args.command == "status":
        return cmd_status(args)
    return cmd_run(args, once=args.command == "once")


if __name__ == "__main__":
    sys.exit(main())
