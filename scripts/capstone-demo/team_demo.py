"""Observe a presenter using the real Teams API through the portal or osp.

No team writes from here. Keep only the five observations needed to replay a rehearsal's
checks. In particular, seeing the original hash a second time cannot prove removal.
"""

from __future__ import annotations

import datetime
import json
import pathlib
import re
import sys
import time
from typing import Any

import caplib
import report
from caplib import CheckFailed

TEAM = "demo-orbit"
NAMESPACE = f"team-{TEAM}"
LABELS = {"oss-platform.dev/team": TEAM, "app.kubernetes.io/managed-by": "oss-platform-teams"}
CELLS = {"development", "staging", "production"}
CLIENTS = ("portal", "cli")
FALLBACK = "Show the last successful client recording if available. Disclose pending work and finish cleanup in this session."
Record = dict[str, Any]


def require(condition: object, message: str) -> None:
    if not condition:
        raise CheckFailed(message)


def select(record: Record, fields: str) -> Record:
    return {key: record[key] for key in fields.split()}


def observe() -> Record:
    """The CLI returns GET /api/teams unchanged. Exclude free text, diffs and credentials."""
    view = json.loads(command("just", "run-osp", "team", "list", "--live", "--format", "json", "--platform-dir", "."))
    require(view["mode"] == "lab", "start the approved lab session in this worktree first")
    sample = select(view, "session target revision hash version observedAt")
    sample["receivedAt"] = time.time()
    require(abs(sample["receivedAt"] - sample["observedAt"]) <= 30, "stale inventory or clocks disagree")
    sample["controller"] = select(view["controller"], "hash finishedAt outcome idp")
    teams = {row["name"]: row for row in view["teams"]}
    require(len(teams) == len(view["teams"]), "duplicate names in the Teams API")
    demo = teams.pop(TEAM, None)
    sample["others"] = {name: select(row, "namespaceUid identity fingerprint") for name, row in teams.items()}
    sample["team"] = demo and select(demo, "namespace namespaceUid labels revision phase coreReady cells published "
                                          "openchoreo access group terminating deletable")
    op = view["operation"]
    sample["operation"] = op and select(op, "action name client submittedAt publishedAt beforeHash afterHash "
                                           "phase cells namespaceUid cellsGone revision")
    if demo and demo["phase"] in ("Held", "Failed", "Awaiting review"):
        raise CheckFailed(f"{demo['phase']} — {demo['reason']}")
    if demo and demo["phase"] == "Ready" and not demo["deletable"]:
        raise CheckFailed(f"Cannot remove {TEAM}. {demo['deleteReason']}")
    if op and not op["publishedAt"]:
        raise CheckFailed("Publication time unknown. Refresh the live list and verify cleanup before another rehearsal")
    return sample


def fresh(sample: Record) -> bool:
    last = sample["controller"]
    published = (sample["operation"] or {}).get("publishedAt") or 0
    return bool(last["hash"] == sample["hash"] and last["idp"] == "ok" and last["outcome"] in ("applied", "converged")
                and published < last["finishedAt"] <= sample["observedAt"] <= last["finishedAt"] + 30)


def baseline(sample: Record) -> None:
    require(sample["team"] is None and sample["operation"] is None, "demo-orbit is occupied or this session has already been used")
    require(all(sample[key] for key in ("target", "session", "hash", "revision", "version", "others")), "missing baseline information")
    require(fresh(sample), "the controller has no recent successful pass for the initial hash")
    require({"payments", "catalogue", "platform"} <= sample["others"].keys(), "missing seeded teams")
    require(all(ids["namespaceUid"] and ids["identity"] and ids["fingerprint"] for ids in sample["others"].values()),
            "incomplete original team identities")


def milestones(sample: Record, action: str) -> tuple[bool, bool]:
    """First the 30-second milestone, then readiness or final absence."""
    row = sample["team"]
    if action == "create":
        core = bool(row and row["coreReady"] and row["namespace"] == NAMESPACE and row["namespaceUid"]
                    and row["access"] and row["group"] and row["published"] and not row["terminating"]
                    and LABELS.items() <= row["labels"].items())
        ready = bool(core and row["openchoreo"] and row["phase"] == "Ready" and row["deletable"] and set(row["cells"]) == CELLS
                     and all(row["cells"].values()) and len(set(row["cells"].values())) == len(CELLS))
        return core, ready
    op = sample["operation"]
    gone = row is None and op["phase"] == "Deleted" and op["cellsGone"] is True
    revoked = bool(row and row["phase"] == "Deleting" and row["access"] is False and row["group"] is False
                   and (row["terminating"] or not row["namespaceUid"]))
    return revoked or gone, gone


def validate(samples: Record, client: str) -> str:
    """Apply the same tests to live and recorded observations, including the two clocks."""
    initial, core, ready, revoked, gone = (samples[key] for key in ("initial", "core", "ready", "revoked", "gone"))
    baseline(initial)
    team = ready["team"]
    require(team and core["team"] and team["namespaceUid"] == core["team"]["namespaceUid"], "namespace replaced before readiness")
    require(ready["operation"]["namespaceUid"] == team["namespaceUid"] and ready["operation"]["cells"] == team["cells"],
            "creation does not match the observed namespace and cells")
    require(team["revision"] and team["revision"] == gone["operation"]["revision"], "removal was for a different revision")
    require(ready["hash"] and initial["hash"] != ready["hash"] and gone["hash"] == initial["hash"], "original snapshot not restored")
    require(len({initial["version"], ready["version"], gone["version"]}) == 3, "expected two distinct publications")
    times = []
    before = initial
    for action, first, last, limit in (("create", core, ready, 120), ("delete", revoked, gone, 180)):
        op = last["operation"]
        require(op["action"] == action and op["name"] == TEAM and op["client"] == client, f"wrong {action} or submitting client")
        require(op["beforeHash"] == before["hash"] and op["afterHash"] == last["hash"], f"wrong {action} hash")
        published = op["publishedAt"]
        require(before["observedAt"] < published < first["observedAt"] <= last["observedAt"], f"invalid {action} timeline")
        require(before["receivedAt"] <= op["submittedAt"] <= first["receivedAt"] <= last["receivedAt"], f"invalid {action} submission time")
        proof = last["status"]
        require(proof["hash"] == last["hash"] and published < proof["finishedAt"]
                and int(published) <= proof["logAt"] <= proof["finishedAt"],
                f"controller status and log do not confirm {action}")
        request = "action name client publishedAt submittedAt beforeHash afterHash revision"
        require(select(first["operation"], request) == select(op, request), f"different {action} request")
        require(first["version"] == last["version"] and first["hash"] == last["hash"], f"source changed during {action}")
        for index, sample in enumerate((first, last)):
            for key in ("session", "target", "revision", "others"):
                require(sample[key] == initial[key], f"{key} changed during {action}")
            require(fresh(sample) and abs(sample["receivedAt"] - sample["observedAt"]) <= 30, f"stale {action} observation")
            require(milestones(sample, action)[index], f"incomplete {action} observation")
            if action == "delete":
                require(sample["operation"]["namespaceUid"] == team["namespaceUid"] and sample["operation"]["cells"] == team["cells"],
                        "removal does not match the observed namespace and cells")
                if sample["team"] and sample["team"]["namespaceUid"]:
                    require(sample["team"]["namespaceUid"] == team["namespaceUid"], "namespace replaced during deletion")
        fast = first["observedAt"] - published
        total = last["observedAt"] - published
        wait = last["receivedAt"] - op["submittedAt"]
        require(fast <= 30, f"{action} took {fast:.1f}s to reach its 30 s milestone")
        require((total if action == "create" else total - fast) <= limit, f"{action} took {total:.1f}s and missed the {limit} s bound")
        times.append(f"{action} {fast:.1f}s / {total:.1f}s from publication, {wait:.1f}s from submission")
        before = last
    return " · ".join(times)


def command(*args: str) -> str:
    result = caplib.run(args, timeout=600 if args[1] == "verify-teams" else 120)
    if not result.ok:
        raise CheckFailed(f"{' '.join(args)} failed. {result.why()}")
    return result.stdout.strip()


def corroborate(sample: Record, action: str) -> None:
    """Read the controller directly before the presenter moves on to the next step."""
    # verify-teams requires a converged pass. An applied pass can already report absence.
    deadline = time.monotonic() + 30
    while True:
        status = json.loads(command("just", "show-team-status", "--json"))
        if action != "remove" or status["pass"]["outcome"] != "applied":
            break
        require(time.monotonic() < deadline, "controller has not converged after deletion")
        time.sleep(2)
    passed = caplib.parse_iso(status["pass"]["finishedAt"])
    published = sample["operation"]["publishedAt"]
    if not passed or passed.timestamp() <= published or status["source"]["hash"] != sample["hash"]:
        raise CheckFailed("just show-team-status --json does not confirm this publication")
    require(status["pass"]["outcome"] in ("applied", "converged") and status["idp"] == "ok", "controller or identity check failed")
    since = caplib.iso(datetime.datetime.fromtimestamp(published, datetime.UTC))
    logs = command("just", "run-kubectl", "-n", "oss-platform-teams", "logs", "deployment/teams-controller", f"--since-time={since}")
    line = f"action={action} kind=Namespace name={NAMESPACE} team={TEAM}"
    found = re.search(rf"^ts=(\S+) {re.escape(line)}(?: |$)", logs, re.MULTILINE)
    logged = caplib.parse_iso(found[1]) if found else None
    if not logged or not int(published) <= logged.timestamp() <= passed.timestamp():
        raise CheckFailed(f"missing current controller log for {line}")
    sample["status"] = {"hash": status["source"]["hash"], "finishedAt": passed.timestamp(), "logAt": logged.timestamp()}
    expected = f"?? teams/{TEAM}.yaml" if action == "create" else ""
    require(command("git", "status", "--porcelain", "--untracked-files=all") == expected, "unexpected files in the lab worktree")
    print(f"{line} · pass {status['pass']['finishedAt']} · hash {sample['hash']}", flush=True)


def follow(samples: Record, client: str, action: str, budget_end: float) -> None:
    first, last = ("core", "ready") if action == "create" else ("revoked", "gone")
    deadline = time.monotonic() + 180
    published = False
    while time.monotonic() < deadline:
        if time.monotonic() > budget_end:
            print(f"Over the presentation budget. {FALLBACK}", flush=True)
            budget_end = float("inf")
        view = observe()
        require(view["session"] == samples["initial"]["session"], "the lab session changed")
        op = view["operation"]
        if action == "create" and op and op["action"] == "delete":
            raise CheckFailed("Deletion began before the observer could record readiness. Verify cleanup and repeat in a fresh session")
        if op and op["action"] == action:
            require(op["name"] == TEAM and op["client"] == client, f"expected {action} through {client}")
            if not published:
                published = True
                deadline = time.monotonic() + (120 if action == "create" else 210)
                print(f"Published {action} · {view['hash']} · waiting for the controller", flush=True)
            if fresh(view):
                started, complete = milestones(view, action)
                if started and first not in samples:
                    samples[first] = view
                    event = ("Namespace, project, access and group present" if action == "create"
                             else "Access and group gone, namespace deletion started")
                    print(f"{event} in {view['observedAt'] - op['publishedAt']:.1f}s from publication", flush=True)
                if complete:
                    samples[last] = view
                    event = "Three Ready cells" if action == "create" else "Namespace and observed cells gone"
                    print(f"{event} in {view['receivedAt'] - op['submittedAt']:.1f}s from submission", flush=True)
                    return
        time.sleep(2)
    raise CheckFailed(f"timed out waiting for {last}. Inspect just show-team-status --json")


def walkthrough(samples: Record, client: str) -> str:
    import docs_checks

    require(not command("git", "status", "--porcelain", "--untracked-files=all"), "use a clean lab worktree")
    checked = observe()
    baseline(checked)
    print("Checking osp doctor and just verify-teams before timing.", flush=True)
    command("just", "run-osp", "doctor", "--platform-dir", ".")
    command("just", "verify-teams")
    if sys.stdin.isatty():
        input("Preflight complete. Press Enter at the teams step. ")
    rows = docs_checks.demo_rows(docs_checks.DEMO_SCRIPT.read_text(encoding="utf-8"))
    budget_end = time.monotonic() + int(next(row[1] for row in rows if row[0] == "`teams`"))
    initial = samples["initial"] = observe()
    baseline(initial)
    for key in ("target", "revision", "session", "version", "hash", "others"):
        require(initial[key] == checked[key], f"{key} changed after preflight. Repeat the checks")
    require(initial["revision"] == command("git", "rev-parse", "HEAD"), "lab worktree and Teams API revisions differ")
    print(f"Target {initial['target']} · {initial['revision']} · {initial['hash']}\n"
          f"Open Teams from the signed-in portal. Compare {', '.join(initial['others'])} with osp team list --live --format json.")
    print('Create demo-orbit in the form with Demo Orbit and u-ways.' if client == "portal" else
          'In another terminal run just run-osp team create demo-orbit --display-name "Demo Orbit" --codeowner u-ways', flush=True)
    follow(samples, client, "create", budget_end)
    ready = samples["ready"]
    corroborate(ready, "create")
    row = ready["team"]
    print(f"{NAMESPACE} · UID {row['namespaceUid']} · {row['labels']} · cells {row['cells']}\n"
          f"Check the portal row and OpenChoreo namespace. Inspect teams/{TEAM}.yaml.")
    print("Choose Delete and type demo-orbit in the portal." if client == "portal" else
          "In the other terminal run just run-osp team delete demo-orbit --confirm demo-orbit", flush=True)
    follow(samples, client, "delete", budget_end)
    gone = samples["gone"]
    corroborate(gone, "remove")
    print("Refresh Teams and OpenChoreo. Checking the restored worktree and just verify-teams.", flush=True)
    command("just", "verify-teams")
    independent(samples, client)
    return validate(samples, client)


def recordings(client: str) -> list[pathlib.Path]:
    return sorted(caplib.EVIDENCE_DIR.glob(f"*-teams-{client}*/report.json"), reverse=True)


def independent(samples: Record, client: str) -> None:
    """A recording of the other interface must come from a different session and namespace."""
    paths = recordings("portal" if client == "cli" else "cli")
    if not paths:
        return
    try:
        peer = json.loads(paths[0].read_text(encoding="utf-8"))["samples"]
        session, uid = peer["initial"]["session"], peer["ready"]["team"]["namespaceUid"]
    except (KeyError, OSError, TypeError, ValueError):
        return  # An incomplete peer recording fails its own evidence row.
    require(session != samples["initial"]["session"] and uid != samples["ready"]["team"]["namespaceUid"],
            "the two clients need separate lab sessions and namespace UIDs")


def main(client: str) -> int:
    if caplib.run_here():
        raise caplib.UsageError("run-demo teams runs on the workstation")
    samples: Record = {}
    start = caplib.utcnow()
    code = 0
    try:
        detail = walkthrough(samples, client)
    except KeyboardInterrupt:
        code, detail = 130, f"Interrupted. {FALLBACK}"
    except (CheckFailed, OSError, ValueError, TypeError, KeyError, AttributeError, EOFError) as exc:
        code, detail = 1, f"Unproven. {exc}. {FALLBACK}"
    result = caplib.Row("evidence", f"evidence.teams-{client}", "fail" if code else "pass",
                        (caplib.utcnow() - start).total_seconds(), caplib.redact(detail))
    text = report.table([result])
    print(text)
    meta = {"started": caplib.iso(start), "samples": json.loads(caplib.redact(json.dumps(samples), limit=0))}
    path = report.write(f"teams-{client}", text, [result], [], meta)
    print(f"report: {caplib.rel(path / 'report.json')}")
    return code


def evidence_rows(writer: caplib.RowWriter, max_age_days: int) -> None:
    """Read only the newest recording for each client. Never substitute a controller test."""
    writer.record("teams-browser", "manual", detail="Open Teams in the portal, compare all three views, confirm deletion and return.")
    target = None
    for client in CLIENTS:
        paths = recordings(client)
        check = f"teams-{client}"
        try:
            if not paths:
                raise caplib.CheckSkipped("no recording")
            data = json.loads(paths[0].read_text(encoding="utf-8"))
            started = caplib.parse_iso(data["started"])
            if not started or started > caplib.utcnow():
                raise CheckFailed("invalid date")
            if (caplib.utcnow() - started).total_seconds() > max_age_days * 86400:
                raise caplib.CheckSkipped("recording too old")
            require(data["kind"] == check and data["result"] == "PASS" and len(data["rows"]) == 1
                    and data["rows"][0]["check"] == f"evidence.{check}" and data["rows"][0]["status"] == "pass",
                    "latest rehearsal failed or incomplete")
            samples = data["samples"]
            require(started.timestamp() <= samples["initial"]["receivedAt"] <= samples["gone"]["receivedAt"] <= time.time(),
                    "recording does not belong to this rehearsal")
            detail = validate(samples, client)
            independent(samples, client)
            require(target is None or target == samples["initial"]["target"], "the two rehearsals must use the same lab target")
            target = samples["initial"]["target"]
            writer.record(check, "pass", detail=f"{data['started']} {samples['initial']['revision']} · {detail}")
        except caplib.CheckSkipped as exc:
            writer.record(check, "skip", detail=f"{exc}. Run just run-demo teams{' cli' if client == 'cli' else ''}")
        except (CheckFailed, OSError, ValueError, TypeError, KeyError, AttributeError) as exc:
            writer.record(check, "fail", detail=f"{exc}. Check {caplib.rel(paths[0])}")
