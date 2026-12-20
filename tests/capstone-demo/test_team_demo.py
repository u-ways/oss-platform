"""Read-only team rehearsals against a recorded Teams API, the CLI and controller replies."""
from __future__ import annotations

import contextlib
import copy
import datetime
import io
import json
import pathlib
import tempfile
import time
import unittest
from unittest import mock

import caphelp
import caplib
import team_demo as demo

START = int(time.time()) - 400
SHA = "a" * 40
INITIAL = "b" * 64
CHANGED = "c" * 64
CELLS = {env: f"dp-{env}" for env in demo.CELLS}


def view(stage: str, client: str = "portal") -> demo.Record:
    # Exercise exactly the four limits. Both the first and the last sample use INITIAL.
    moment = START + {"initial": 0, "core": 40, "ready": 130, "revoked": 170, "gone": 350}[stage]
    creating = stage in ("core", "ready")
    digest = CHANGED if creating else INITIAL
    teams = [{"name": name, "namespaceUid": name, "identity": name, "fingerprint": name}
             for name in ("platform", "catalogue", "payments")]
    result: demo.Record = {
        "session": client, "target": "kube-uid", "revision": SHA, "mode": "lab", "observedAt": moment,
        "hash": digest, "version": 1 if stage == "initial" else (2 if creating else 3), "teams": teams,
        "controller": {"finishedAt": moment - 1, "hash": digest, "idp": "ok", "outcome": "converged"},
        "operation": None, "extra": "private details",
    }
    if stage == "initial":
        return result
    phase = {"core": "Reconciling", "ready": "Ready", "revoked": "Deleting", "gone": "Deleted"}[stage]
    published = START + (10 if creating else 140)
    result["operation"] = {
        "action": "create" if creating else "delete", "client": client, "name": demo.TEAM, "phase": phase,
        "revision": "free" if creating else "ready-revision",
        "submittedAt": published - 2, "publishedAt": published, "beforeHash": INITIAL if creating else CHANGED,
        "afterHash": digest, "namespaceUid": client + "-uid", "cells": CELLS.copy(), "cellsGone": stage == "gone",
    }
    if stage != "gone":
        result["teams"].append({
            "name": demo.TEAM, "namespace": demo.NAMESPACE, "namespaceUid": client + "-uid", "phase": phase, "revision": "ready-revision",
            "labels": demo.LABELS.copy(), "coreReady": creating, "cells": CELLS.copy() if stage == "ready" else {},
            "published": creating, "openchoreo": creating, "access": creating, "group": creating, "terminating": not creating,
            "reason": "private details", "deletable": stage == "ready", "deleteReason": "Check workloads",
        })
    return result


class TeamDemoTest(unittest.TestCase):
    def setUp(self) -> None:
        self.base = pathlib.Path(self.enterContext(tempfile.TemporaryDirectory()))
        self.enterContext(mock.patch.object(caplib, "EVIDENCE_DIR", self.base))
        self.enterContext(mock.patch.object(caplib, "run_here", return_value=False))
        self.clock = self.enterContext(mock.patch.object(demo, "time"))
        self.clock.monotonic.return_value = 0
        self.enterContext(mock.patch("sys.stdin.isatty", return_value=False))
        self.enterContext(mock.patch.object(caplib, "utcnow", return_value=datetime.datetime.fromtimestamp(START, datetime.UTC)))

    def rehearse(self, client: str = "portal", fail: str = "") -> int:
        frames = iter(view(stage, client) for stage in ("initial", "initial", "core", "ready", "revoked", "gone"))
        files = iter(["", "?? teams/demo-orbit.yaml", ""])
        calls = []
        current: demo.Record = {}

        def run(args: list[str], **kwargs: object) -> caplib.Result:
            nonlocal current
            call = " ".join(args)
            calls.append(call)
            out = ""
            if call == fail:
                return caplib.Result(args, 1, "", "failed with Bearer a-private-value")
            if call == "just run-osp team list --live --format json --platform-dir .":
                current = next(frames)
                self.clock.time.return_value = current["observedAt"]
                out = json.dumps(current)
            elif call.startswith("git status"):
                out = next(files)
            elif call.startswith("git rev-parse"):
                out = SHA
            elif call == "just show-team-status --json":
                finished = datetime.datetime.fromtimestamp(current["controller"]["finishedAt"], datetime.UTC)
                out = json.dumps({"source": {"hash": current["hash"]}, "idp": "ok",
                                  "pass": {"finishedAt": caplib.iso(finished), "outcome": "converged"}})
            elif call.startswith("just run-kubectl -n oss-platform-teams logs"):
                verb = "create" if current["hash"] == CHANGED else "remove"
                stamp = caplib.iso(datetime.datetime.fromtimestamp(current["operation"]["publishedAt"] + 2, datetime.UTC))
                out = f"ts={stamp} action={verb} kind=Namespace name=team-demo-orbit team=demo-orbit"
            else:
                self.assertIn(call, ("just run-osp doctor --platform-dir .", "just verify-teams"))
            return caplib.Result(args, 0, out, "")

        stream = io.StringIO()
        with mock.patch.object(caplib, "run", side_effect=run), contextlib.redirect_stdout(stream):
            status = demo.main(client)
        self.output = stream.getvalue()
        self.calls = calls
        return status

    def evidence(self) -> dict[str, str]:
        path = self.base / "rows"
        path.write_text("")
        self.clock.time.return_value = START + 355
        with mock.patch.object(caplib, "run", side_effect=AssertionError("verify must only read")):
            demo.evidence_rows(caplib.RowWriter(str(path), out=io.StringIO()), 14)
        return {r["check"]: r["status"] for r in caphelp.rows_of(path.read_text())}

    def test_both_clients_at_the_exact_limits_and_separate_user_wait(self) -> None:
        for client in demo.CLIENTS:
            self.assertEqual(self.rehearse(client), 0, self.output)
            self.assertEqual(self.calls.count("just verify-teams"), 2)
            self.assertEqual(self.calls.count("just show-team-status --json"), 2)
            self.assertIn("30.0s / 120.0s from publication, 122.0s from submission", self.output)
            self.assertIn("30.0s / 210.0s from publication, 212.0s from submission", self.output)
            self.assertNotIn("private details", demo.recordings(client)[0].read_text())
        self.assertEqual(self.evidence(), {"teams-browser": "manual", "teams-portal": "pass", "teams-cli": "pass"})

    def test_stale_mismatched_late_or_partial_observations_cannot_pass(self) -> None:
        self.assertEqual(self.rehearse(), 0)
        path = demo.recordings("portal")[0]
        clean = json.loads(path.read_text())
        for keys, replacement in (
            ("core.observedAt", START + 40.1), ("ready.observedAt", START + 130.1),
            ("revoked.observedAt", START + 170.1), ("gone.observedAt", START + 350.1),
            ("ready.controller.hash", INITIAL), ("gone.controller.finishedAt", START + 139),
            ("ready.team.labels", {}), ("ready.team.cells", {}), ("ready.team.coreReady", False),
            ("ready.team.deletable", False),
            ("revoked.team.group", True), ("gone.team", clean["samples"]["revoked"]["team"]),
            ("gone.operation.cellsGone", False), ("gone.operation.namespaceUid", "other"), ("ready.team.revision", "replacement"),
            ("gone.operation.client", "cli"), ("gone.others.catalogue.identity", "changed"),
            ("gone.target", "other"), ("gone.hash", CHANGED), ("gone.controller", {}), ("gone.status.logAt", START),
            ("ready.operation.publishedAt", None), ("initial.team", {"name": "occupied"}),
        ):
            with self.subTest(keys=keys):
                document = copy.deepcopy(clean)
                data = document["samples"]
                *parents, field = keys.split(".")
                for key in parents:
                    data = data[key]
                data[field] = replacement
                path.write_text(json.dumps(document))
                self.assertEqual(self.evidence()["teams-portal"], "fail")

    def test_review_occupied_held_or_uncertain_publication_cannot_start_a_walkthrough(self) -> None:
        occupied = view("ready")
        blocked = view("ready")
        blocked["teams"][-1]["deletable"] = False
        held = view("revoked")
        held["teams"][-1].update(phase="Held", reason="Move the remaining Components")
        uncertain = view("gone")
        uncertain["operation"]["publishedAt"] = None
        for document, reason in ((dict(view("initial"), mode="review"), "approved lab"), (occupied, "occupied"),
                                 (blocked, "Check workloads"),
                                 (held, "Move the remaining Components"), (uncertain, "Publication time unknown")):
            with self.subTest(reason=reason), mock.patch.object(demo, "command", return_value=json.dumps(document)):
                self.clock.time.return_value = document["observedAt"]
                with self.assertRaisesRegex(caplib.CheckFailed, reason):
                    demo.baseline(demo.observe())

    def test_interrupt_does_not_leave_an_old_pass_as_the_latest_run(self) -> None:
        self.assertEqual(self.rehearse(), 0)
        with mock.patch.object(demo, "walkthrough", side_effect=KeyboardInterrupt), contextlib.redirect_stdout(io.StringIO()):
            self.assertEqual(demo.main("portal"), 130)
        self.assertEqual(self.evidence()["teams-portal"], "fail")

    def test_latest_failed_rehearsal_takes_precedence_and_redacts_errors(self) -> None:
        self.assertEqual(self.rehearse(), 0)
        self.assertEqual(self.rehearse(fail="just run-osp doctor --platform-dir ."), 1)
        self.assertIn("finish cleanup", self.output)
        self.assertNotIn("a-private-value", self.output + demo.recordings("portal")[0].read_text())
        self.assertEqual(self.evidence()["teams-portal"], "fail")

    def test_clients_need_one_lab_and_distinct_sessions_and_namespaces(self) -> None:
        self.assertEqual(self.rehearse(), 0)
        self.assertEqual(self.rehearse("cli"), 0)
        path = demo.recordings("cli")[0]
        original = path.read_text()
        for key, value in (("session", "portal"), ("namespaceUid", "portal-uid"), ("target", "other-cluster")):
            data = json.loads(original)
            for stage in data["samples"].values():
                if key in {"session", "target"}:
                    stage[key] = value
                else:
                    for record in (stage["team"], stage["operation"]):
                        if record:
                            record[key] = value
            path.write_text(json.dumps(data))
            self.assertEqual(self.evidence()["teams-cli"], "fail")

    def test_no_current_recording_skips_even_with_an_older_success(self) -> None:
        self.assertEqual(self.rehearse(), 0)
        caplib.utcnow.return_value += datetime.timedelta(days=15)
        self.assertEqual(self.evidence(), {"teams-browser": "manual", "teams-portal": "skip", "teams-cli": "skip"})

    def test_early_delete_cannot_skip_the_ready_observation(self) -> None:
        with mock.patch.object(demo, "observe", return_value=view("revoked")):
            with self.assertRaisesRegex(caplib.CheckFailed, "record readiness"):
                demo.follow({"initial": view("initial")}, "portal", "create", 135)

    def test_timeout_leaves_cleanup_pending_and_prints_the_budget_fallback(self) -> None:
        # The first poll observes core provision. The second leaves a namespace terminating.
        times = iter((100, 330))
        self.clock.sleep.side_effect = lambda _: setattr(self.clock.monotonic, "return_value", next(times))
        self.assertEqual(self.rehearse(), 1)
        self.assertIn("last successful client recording", self.output)
        self.assertIn("timed out", self.output)
        self.assertEqual(self.evidence()["teams-portal"], "fail")
