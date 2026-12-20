"""Guarded publication of one reviewed lab team and its inverse, under the server recipe lock."""

from __future__ import annotations

import copy
import fcntl
import json
import os
import re
import subprocess
import sys
import time
from pathlib import Path

import ttlib
from team_state import CFG, DECLARATION, DEMO, SEEDED, SESSION, Doc, Inventory, Refused, failure, lab_accepted, observe
from teams_controller import SOURCE_HASH_ANNOTATION, source
from teams_controller.model import parse_team, render_snapshot

TEAMS = ttlib.ROOT / "teams"


def _candidate(action: str, before: source.Snapshot, after_hash: str) -> tuple[source.Snapshot, str]:
    file = TEAMS / DECLARATION.name
    if TEAMS.is_symlink() or any(p.is_symlink() for p in TEAMS.rglob("*")) or DECLARATION.resolve() != DECLARATION:
        raise Refused("Symlinks are not allowed in the reviewed declaration or team folder.")
    raw = subprocess.run(["yq", "-o=json", ".", str(DECLARATION)], check=True, capture_output=True, text=True)
    demo = parse_team(json.loads(raw.stdout), DECLARATION.name, DEMO)
    if demo.members:
        raise Refused("The lab declaration must describe an empty team.")
    original = {t.name: t for t in before.teams}
    if render_snapshot(original.values())[1] != before.hash:
        raise Refused("The published source is not canonical. Run just verify-teams.")
    if not SEEDED <= original.keys():
        raise Refused("Seeded teams are missing. Run just verify-teams.")
    if action == "create":
        if DEMO in original or not file.is_file() or file.read_bytes() != DECLARATION.read_bytes():
            raise Refused("Creation requires the exact reviewed Demo Orbit declaration and a free name.")
        original[DEMO] = demo
    elif original.pop(DEMO, None) != demo or file.exists():
        raise Refused("Only the inverse of the reviewed Demo Orbit addition can be published.")
    digest, text = ttlib.render_teams(str(TEAMS))
    after = source.from_text(text, CFG)
    if (
        isinstance(after, source.SourceProblem) or digest != after.hash or digest != after_hash
        or render_snapshot(original.values()) != (text, digest)
    ):
        raise Refused("The rendered snapshot differs from the approved one-team change. Refresh and inspect the diff.")
    return after, text


def prepare(inventory: Inventory, args: list[str]) -> Doc:
    action, target, uid, version, before, after, fingerprint, session, expires = args
    state = inventory.report()
    cm = inventory.cm
    if (
        cm.get("apiVersion") != "v1" or cm.get("kind") != "ConfigMap"
        or cm["metadata"].get("namespace") != ttlib.NS or cm["metadata"].get("name") != CFG.source_config_map
    ):
        raise Refused("Expected the teams-source ConfigMap. Check the configured target.")
    if (target, uid, version, before) != (state["target"], state["sourceUid"], state["version"], state["hash"]):
        raise Refused("The cluster, source or version changed. Refresh and inspect the target.")
    if state["approval"] or state["controller"]["outcome"] != "converged":
        raise Refused("The source has a removal approval or has not converged. Check just show-team-status.")
    if action not in {"create", "delete"} or not re.fullmatch("[0-9a-f]{64}", session):
        raise Refused("Provide a valid lab action and session.")
    demo = state["teams"].get(DEMO)
    if action == "create":
        if demo or fingerprint != "-" or state["session"]:
            raise Refused("Demo Orbit is occupied or another lab session is active. Inspect the original session.")
    else:
        if state["session"] != session or not demo or not demo["deletable"] or demo["fingerprint"] != fingerprint:
            raise Refused("Demo Orbit is not the same empty, managed team from this session. Refresh and inspect its resources.")
    if any(row["phase"] != "Ready" for row in state["teams"].values()):
        raise Refused("Another team is changing or held. Run just verify-teams before the rehearsal.")
    candidate, text = _candidate(action, inventory.snapshot, after)
    plan = inventory.plan(candidate)
    verb = "create" if action == "create" else "remove"
    if (
        plan.stop or plan.partial or plan.idp != "ok" or plan.removals.blocked or plan.removals.deferred or plan.removals.held
        or any(a.team != DEMO or a.verb != verb for a in plan.actions)
        or not {"Namespace", "ClusterAuthzRoleBinding", "Group"} <= {a.kind for a in plan.actions}
    ):
        raise Refused("The controller would hold, adopt or change unrelated resources. Inspect just plan-teams.")
    proposed = copy.deepcopy(inventory.cm)
    annotations = proposed["metadata"]["annotations"]
    if action == "create":
        annotations[SESSION] = session
    else:
        del annotations[SESSION]
    annotations[SOURCE_HASH_ANNOTATION] = candidate.hash
    proposed["data"][CFG.source_key] = text
    if not 0 < int(expires) - time.time() <= 90:
        raise Refused("This lab request expired before publication. Check the clocks, refresh and try again.")
    return proposed


def _server_lock() -> bool:
    # on-server.sh holds fd 9 across exec. An inherited environment flag alone is insufficient.
    lock = Path.home() / ".local/state/oss-platform/server.lock"
    try:
        if os.environ.get("OSS_PLATFORM_LOCKED") != "1" or not os.path.samestat(lock.stat(), os.fstat(9)):
            return False
        fcntl.flock(9, fcntl.LOCK_EX | fcntl.LOCK_NB)
        return True
    except OSError:
        return False


def main(args: list[str]) -> int:
    try:
        if not _server_lock() or not lab_accepted():
            raise Refused("Lab publication requires the delegated server lock and acceptance of ADR 017.")
        proposed = prepare(observe(), args)
    except Exception as err:
        print(json.dumps({"error": failure(err), "unpublished": True}))
        return 1

    # Kubernetes rejects a stale metadata.resourceVersion. There is no force or retry. Once
    # this call starts a lost reply is ambiguous, so the client must re-read the source.
    try:
        result = ttlib.kubectl(
            "replace", "--field-manager=oss-platform-teams-publisher", "-f", "-", "-o", "json", stdin=json.dumps(proposed),
        )
        published_at = time.time()
        saved = json.loads(result.stdout)
        meta = saved["metadata"]
        version = meta["resourceVersion"]
        if (
            not version or version == proposed["metadata"]["resourceVersion"] or meta["uid"] != proposed["metadata"]["uid"]
            or saved["data"] != proposed["data"] or meta["annotations"] != proposed["metadata"]["annotations"]
        ):
            raise Refused("Unexpected source response.")
        print(json.dumps({"hash": meta["annotations"][SOURCE_HASH_ANNOTATION], "version": version, "publishedAt": published_at}))
    except Exception:
        print(json.dumps({"error": "Publication is uncertain. Refresh and compare the source with the saved session before retrying."}))
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
