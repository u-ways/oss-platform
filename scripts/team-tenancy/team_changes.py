"""One workstation writer for both clients. Only the guarded lab recipe can publish."""

from __future__ import annotations

import difflib
import json
import os
import secrets
import signal
import stat
import subprocess
import tempfile
import threading
import time
from pathlib import Path
from typing import Any

import ttlib
import team_state
from teams_controller.model import NAME_RE, NAME_RULE, Team, ValidationError, canonical_json, parse_team, sha256

Doc = dict[str, Any]
REFRESH = "Refresh the team list and inspect the current revision before retrying."
VERIFY = "Run just verify-teams and just show-team-status from the intended checkout."
REVIEW = "Open a pull request for this file. After review and merge, run just plan-teams and just apply-teams from updated main."
UNCERTAIN = "Publication is uncertain. Keep this worktree and inspect just inspect-team-state before retrying."


class Problem(Exception):
    def __init__(self, message: str, hint: str = REFRESH, status: int = 409, *, unpublished: bool = False) -> None:
        super().__init__(message)
        self.hint = hint
        self.status = status
        self.unpublished = unpublished


def delegate(recipe: str, *args: str) -> Doc:
    """No arbitrary commands, forwarded credentials, provider stderr or silent offline fallback."""
    try:
        with subprocess.Popen(
            ["just", "--no-dotenv", recipe, *args], cwd=ttlib.ROOT, stdin=subprocess.DEVNULL,
            stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True, start_new_session=True,
        ) as reply:
            try:
                stdout, _ = reply.communicate(timeout=90)
            except subprocess.TimeoutExpired:
                # Do not leave a local sync or ssh waiting for a lock after the caller has timed out.
                os.killpg(reply.pid, signal.SIGKILL)
                raise
        doc = json.loads(stdout)
        if isinstance(doc, dict):
            if reply.returncode == 0 and "error" not in doc:
                return doc
            if doc.get("error"):
                raise Problem(doc["error"], VERIFY, 409 if args else 503, unpublished=doc.get("unpublished") is True)
    except (OSError, subprocess.TimeoutExpired, ValueError):
        pass
    raise Problem(UNCERTAIN if args else "Live team inventory unavailable. Check the server connection.", VERIFY, 503)


def _files(directory: Path) -> dict[str, str]:
    """Retain the exact bytes, including line endings, of each source document."""
    docs: dict[str, str] = {}
    if not directory.is_dir() or directory.is_symlink():
        raise Problem("teams/ must be a real directory.")
    for file in directory.iterdir():
        if file.is_symlink() or file.is_dir() or file.name.endswith(".yml"):
            raise Problem("Remove symlinks, subdirectories and .yml files from teams/.", "Run just validate-teams.")
        if file.name.endswith(".yaml"):
            info = file.lstat()
            if not stat.S_ISREG(info.st_mode) or info.st_nlink != 1 or not NAME_RE.fullmatch(file.stem):
                raise Problem("Team declarations must be ordinary, unlinked files named <team>.yaml.")
            docs[file.stem] = file.read_bytes().decode("utf-8")
    return docs


def _render(docs: dict[str, str], *, validate: bool = False) -> str:
    with tempfile.TemporaryDirectory(prefix="osp-teams-") as folder:
        for name, content in docs.items():
            (Path(folder) / f"{name}.yaml").write_bytes(content.encode())
        if validate:
            result = subprocess.run(
                ["just", "--no-dotenv", "validate-teams", folder], cwd=ttlib.ROOT, capture_output=True, check=False, timeout=30,
            )
            if result.returncode:
                raise Problem("Candidate team files failed validation.", "Run just install-tools and just validate-teams.", 422)
        try:
            return ttlib.render_teams(folder)[0]
        except ttlib.Fail:
            raise Problem("The team set is invalid or empty.", "Run just validate-teams and check the team files.", 422) from None


def _edit(directory: Path, name: str, old: str | None, new: str | None) -> None:
    """Atomically unlink or install one complete file. link(2) refuses concurrent creations."""
    path = directory / f"{name}.yaml"
    if _files(directory).get(name) != old:
        raise Problem("The selected team file changed.")
    if new is None:
        path.unlink()
    else:
        with tempfile.NamedTemporaryFile(dir=directory, prefix=".team-") as temp:
            temp.write(new.encode())
            temp.flush()
            os.fsync(temp.fileno())
            os.link(temp.name, path)


def _diff(name: str, old: str | None, new: str | None) -> str:
    path = f"teams/{name}.yaml"
    return "".join(difflib.unified_diff(
        (old or "").splitlines(True), (new or "").splitlines(True),
        f"a/{path}" if old is not None else "/dev/null", f"b/{path}" if new is not None else "/dev/null",
    ))


def _creation(fields: Doc, lab: bool) -> str:
    try:
        requested = parse_team(fields)
    except ValidationError as err:
        raise Problem("; ".join(err.problems), "Use the team schema and bare GitHub handles.", 422) from None
    if not requested.display_name.isprintable() or not requested.display_name.strip():
        raise Problem("Supply a single, non-blank display name.", status=422)
    if lab:
        if requested != Team(team_state.DEMO, "Demo Orbit", ("u-ways",)):
            raise Problem("Only the reviewed Demo Orbit declaration is allowed in the lab.", status=403)
        return team_state.DECLARATION.read_text(encoding="utf-8")
    # JSON string literals are YAML scalars. Quote even names like 'no' and numeric handles.
    owners = "".join(f"  - {json.dumps(owner)}\n" for owner in requested.codeowners)
    title = json.dumps(requested.display_name, ensure_ascii=False)
    return f"name: {json.dumps(requested.name)}\ndisplayName: {title}\ncodeowners:\n{owners}"


def _revision(state: Doc, name: str, content: str | None) -> str:
    row = state["teams"].get(name, {})
    return sha256(canonical_json([
        state["target"], state["sourceUid"], state["version"], state["hash"], name, content,
        row.get("namespaceUid"), row.get("identity"), row.get("fingerprint"),
    ]))


def _current_pass(state: Doc, since: float = 0) -> bool:
    report = state["controller"]
    return bool(
        report["hash"] == state["hash"] and report["outcome"] in ("applied", "converged")
        and report["idp"] == "ok" and since < report["finishedAt"] <= state["observedAt"] <= report["finishedAt"] + 30
    )


def _pending(name: str) -> Doc:
    return {
        "name": name, "namespace": f"team-{name}", "namespaceUid": "", "published": False, "identity": "", "fingerprint": "",
        "coreReady": False, "access": False, "group": False, "openchoreo": False, "terminating": False, "labels": {}, "cells": {},
        "deletable": False, "deleteReason": "Wait for the current operation.", "phase": "Reconciling", "reason": "",
    }


def _git(root: Path, *args: str) -> str:
    result = subprocess.run(["git", *args], cwd=root, text=True, capture_output=True, check=False, timeout=10)
    if args[0] == "check-ignore" and result.returncode == 1:
        return ""  # No matching exclusion.
    if result.returncode:
        raise Problem("Cannot verify the checkout.", "Use a worktree of oss-platform and fetch origin/main.")
    return result.stdout.rstrip("\n")


class Teams:
    """One outstanding edit per checkout, kept across restarts in an owner-only journal."""

    def __init__(self, root: Path, private: Path, target: str = "") -> None:
        self.root = root
        self.directory = root / "teams"
        self.journal = private / "operation.json"
        self.lock = threading.Lock()
        self.target = target
        self.mode = "lab" if target else "review"
        self.session = secrets.token_hex(32)
        self.head = _git(root, "rev-parse", "HEAD")
        self.op: Doc = {}
        if self.journal.exists() or self.journal.is_symlink():
            mode = self.journal.lstat()
            if not stat.S_ISREG(mode.st_mode) or mode.st_nlink != 1 or mode.st_uid != os.getuid() or mode.st_mode & 0o077:
                raise Problem("The team operation record must be a private, unlinked file.")
            self.op = json.loads(self.journal.read_bytes())
        if self.op and self.op["phase"] == "Deleted" and self.op["mode"] == "lab":
            # A second rehearsal always starts in a new process and must prove absence again.
            self.op = {}
        if self.op:
            if self.op["mode"] != self.mode or (target and self.op["target"] != target):
                raise Problem("An operation belongs to another session.", "Resume in the original mode on the original target.")
            self.session = self.op["session"]
        if target:
            self._check_lab(_files(self.directory))

    def _check_lab(self, docs: dict[str, str]) -> None:
        if not team_state.lab_accepted():
            raise Problem("Lab publication requires acceptance of ADR 017.", "Use just serve-teams for the normal review path.", 403)
        # Another worktree may fetch a newer main during the demo. Finish at the reviewed
        # revision recorded before creation. A subsequent session must start at the new tip.
        reviewed = self.op["head"] if self.op else _git(self.root, "rev-parse", "origin/main")
        if (
            not (self.root / ".git").is_file() or _git(self.root, "branch", "--show-current")
            or self.head != reviewed or _git(self.root, "rev-parse", "HEAD") != self.head
        ):
            raise Problem("The lab requires a dedicated detached worktree at the reviewed origin/main revision.")
        expected = ""
        if team_state.DEMO in docs:
            if not self.op or docs[team_state.DEMO] != team_state.DECLARATION.read_text(encoding="utf-8"):
                raise Problem("Demo Orbit already exists or its declaration changed.")
            expected = f"?? teams/{team_state.DEMO}.yaml"
        if _git(self.root, "status", "--porcelain", "--untracked-files=all") != expected:
            raise Problem("The lab worktree contains unrelated changes.", "Inspect git status before continuing.")

    def _save(self, op: Doc) -> None:
        if op:
            with tempfile.NamedTemporaryFile(dir=self.journal.parent, delete=False) as temp:
                temp.write(json.dumps(op).encode())
                temp.flush()
                os.fsync(temp.fileno())
            os.replace(temp.name, self.journal)
        else:
            self.journal.unlink(missing_ok=True)
        self.op = op

    def _observe(self) -> tuple[Doc, dict[str, str]]:
        docs = _files(self.directory)
        if self.target:
            self._check_lab(docs)
        else:
            self.head = _git(self.root, "rev-parse", "HEAD")
        state = delegate("inspect-team-state")
        if self.target and state["target"] != self.target:
            raise Problem("The configured cluster is not the authorised lab target.", VERIFY, 403)
        if abs(time.time() - state["observedAt"]) > 30:
            raise Problem("The live inventory is stale.", "Check the workstation and server clocks, then refresh.", 503)
        return state, docs

    def _progress(self, op: Doc, state: Doc, docs: dict[str, str], row: Doc) -> tuple[str, str]:
        """Use the source and inventory as evidence. Never replay a publication on a read."""
        name = op["name"]
        creating = op["action"] == "create"
        lab = op["mode"] == "lab"
        if state["target"] != op["target"] or state["sourceUid"] != op["sourceUid"]:
            return "Failed", "The cluster or published source was replaced. " + VERIFY
        if docs.get(name) != op["new"]:
            return "Failed", "The selected file no longer matches this request. Inspect the diff and source."
        if state["hash"] == op["beforeHash"] and not op["afterVersion"]:
            if not lab:
                current = state["teams"].get(name)
                if creating and (current or f"team-{name}" in state["namespaces"]):
                    return "Held", "This name became occupied. Check the namespace, access binding and group before review."
                if not creating:
                    if not current or (current["namespaceUid"], current["fingerprint"]) != (op["namespaceUid"], op["fingerprint"]):
                        return "Failed", "The original team changed. Recheck the proposed removal before publication."
                    if not current["deletable"]:
                        return "Held", current["deleteReason"] or VERIFY
                return "Awaiting review", REVIEW
            if op["stage"] == "editing":
                return "Failed", "Interrupted before publication. Repeat the same request to recheck the saved edit."
            return "Failed", UNCERTAIN
        if state["hash"] != op["afterHash"] or state["version"] == op["beforeVersion"]:
            return "Failed", "The published snapshot differs from the saved change. " + VERIFY
        if lab and (state["session"] != (op["session"] if creating else "")
                    or (op["afterVersion"] and state["version"] != op["afterVersion"])):
            return "Failed", "The source was replaced or belongs to another session. " + VERIFY
        if not op["afterVersion"]:
            # The review was published elsewhere or a reply was lost. Require a *new* pass
            # after this observation and never invent a publication time for the demo.
            op["afterVersion"] = state["version"]
            op["observedPublication"] = state["observedAt"]
        uid = row["namespaceUid"]
        if uid and op["namespaceUid"] and uid != op["namespaceUid"]:
            return "Failed", "A different namespace now has this name. Do not retry removal."
        if uid:
            op["namespaceUid"] = uid
        if row["phase"] in {"Failed", "Held"}:
            return row["phase"], row["reason"]
        if not _current_pass(state, op["publishedAt"] or op["observedPublication"]):
            return ("Reconciling" if creating else "Deleting"), "Waiting for a fresh controller pass. " + VERIFY
        if creating:
            if row["phase"] == "Ready" and uid and row["identity"]:
                if lab and op["identity"] and op["identity"] != row["identity"]:
                    return "Failed", "The reconciled team's resources were replaced. Inspect their ownership."
                op.update(identity=row["identity"], cells=row["cells"])
                # Pin the resource UIDs immediately. Only a complete, empty lab team has
                # a final fingerprint, including the objects generated in each cell.
                if lab and not row["deletable"]:
                    return "Held", row["deleteReason"] or VERIFY
                if lab and op["fingerprint"] and op["fingerprint"] != row["fingerprint"]:
                    return "Failed", "The reconciled team's resources have changed. Inspect their ownership."
                op["fingerprint"] = row["fingerprint"]
            return row["phase"], row["reason"]
        op["cellsGone"] = bool(op["cells"]) and not set(op["cells"].values()).intersection(state["namespaces"])
        if name in state["teams"] or not op["cellsGone"] or f"team-{name}" in state["namespaces"]:
            return "Deleting", "Waiting for access, group, namespace and recorded cells to disappear."
        return "Deleted", "Removal verified. The namespace, access, group and recorded cells are gone."

    def _record(self, state: Doc, docs: dict[str, str], save: bool) -> Doc:
        op = self.op.copy()
        if not op or (state["target"], state["sourceUid"]) != (op["target"], op["sourceUid"]):
            return op
        name = op["name"]
        if (
            op["stage"] in {"editing", "review"} and not op["afterVersion"] and docs.get(name) == op["old"]
            and _revision(state, name, op["old"]) == op["revision"] and _render(docs) == state["hash"]
        ):
            # No edit, or the owner has withdrawn a review and restored the original file.
            op = op.get("previous") or {}
        elif (
            not self.target and op["phase"] in {"Ready", "Deleted"} and state["hash"] != op["afterHash"]
            and _current_pass(state) and _render(docs) == state["hash"]
            and not (op["action"] == "delete" and name in state["teams"])
        ):
            # A later reviewed publication is now current in both the checkout and the cluster.
            op = {}
        if save and op != self.op:
            self._save(op)
        return op

    def _view(self, state: Doc, docs: dict[str, str], *, save: bool) -> Doc:
        rows = {}
        for name, live in state["teams"].items():
            row = dict(live, name=name, namespace=f"team-{name}", revision=_revision(state, name, docs.get(name)))
            if name in team_state.SEEDED or name not in docs:
                row.update(deletable=False, deleteReason="Seeded teams and teams without a local file cannot be removed.")
            if self.target and (not self.op or self.op["name"] != name):
                row.update(deletable=False, deleteReason="Only this session's Demo Orbit can be removed.")
            rows[name] = row

        op = self._record(state, docs, save)
        if op:
            name = op["name"]
            row = rows.setdefault(name, _pending(name))
            phase, reason = self._progress(op, state, docs, row)
            op.update(phase=phase, reason=reason)
            if save and self.op != op:
                self._save(op)
            if phase == "Deleted":
                del rows[name]
            else:
                row.update(phase=phase, reason=reason)
                if phase != "Ready":
                    row.update(deletable=False, deleteReason="Resolve the current request first.", revision=op["revision"])
        public = ("action", "name", "client", "submittedAt", "publishedAt", "beforeHash", "afterHash",
                  "phase", "cells", "namespaceUid", "cellsGone", "revision")
        return {
            "mode": self.mode, "session": self.session, "revision": self.head,
            **{key: state[key] for key in ("target", "hash", "version", "observedAt", "controller")},
            "teams": [rows[k] for k in sorted(rows)], "operation": {k: op[k] for k in public} if op else None,
        }

    def listing(self) -> Doc:
        with self.lock:
            return self._view(*self._observe(), save=True)

    def _resume_edit(self, state: Doc, docs: dict[str, str], name: str, new: str | None, revision: object) -> None:
        """Only this pre-dispatch stage proves that the publisher was never invoked."""
        op = self.op
        if (
            self.target and op.get("stage") == "editing" and op["name"] == name
            and new == op["new"] == docs.get(name) and (new or revision == op["revision"])
            and _revision(state, name, op["old"]) == op["revision"] and _render(docs) == op["afterHash"]
        ):
            _edit(self.directory, name, new, op["old"])
            self._save(op["previous"])
            if new:
                del docs[name]
            else:
                docs[name] = op["old"]

    def change(self, name: str | None, fields: Doc, client: str) -> Doc:
        submitted = time.time()
        data = fields.copy()
        preview = data.pop("dryRun", False)
        creating = name is None
        keys = {"name", "displayName", "codeowners"} if creating else {"confirm", "revision"}
        if set(data) != keys or not isinstance(preview, bool):
            raise Problem("Missing or unknown fields, or invalid dryRun.", "Supply exactly the documented fields.", 400)
        new = _creation(data, bool(self.target)) if creating else None
        if name is None:
            name = str(data["name"])
        if not 2 <= len(name) <= 24 or not NAME_RE.fullmatch(name):
            raise Problem(NAME_RULE, status=422)
        if not creating and (data["confirm"] != name or not isinstance(data["revision"], str) or not data["revision"]):
            raise Problem("Type the exact team name and supply its displayed revision.", status=422)
        if name in team_state.SEEDED or (self.target and name != team_state.DEMO):
            raise Problem("Seeded teams are permanent. Lab changes are restricted to Demo Orbit.", status=403)
        with self.lock:
            # The server sync respects Git exclusions, including credential file names.
            if creating and _git(self.root, "check-ignore", "--no-index", "--", f"teams/{name}.yaml"):
                raise Problem(f"Git ignores teams/{name}.yaml.", "Choose a team name that Git and the server sync can include.", 422)
            state, docs = self._observe()
            if not preview:
                self._resume_edit(state, docs, name, new, data.get("revision"))
            view = self._view(state, docs, save=not preview)
            action = "create" if creating else "delete"
            last = view["operation"]
            if last and last["name"] == name and last["action"] == action:
                if last["phase"] in {"Failed", "Held"}:
                    raise Problem(next(row["reason"] for row in view["teams"] if row["name"] == name), VERIFY)
                if self.op["new"] != new or (not creating and last["revision"] != data["revision"]):
                    raise Problem("The request differs from the saved operation.")
                return self._result(self.op, preview)
            if last and last["phase"] not in {"Ready", "Deleted"}:
                raise Problem("Another team change is still pending.", "Finish the current review or reconciliation first.")
            if self.target and creating and last:
                raise Problem("This lab session has already been used.", "Verify cleanup and start a fresh session.")
            row = state["teams"].get(name)
            old = docs.get(name)
            revision = _revision(state, name, old)
            if creating:
                if old is not None or row or f"team-{name}" in state["namespaces"]:
                    raise Problem("That team name is occupied.", "Check the files, namespace, access binding and group.")
            else:
                if not old or not row or data["revision"] != revision:
                    raise Problem("The team is absent or its revision has changed.")
                if not row["deletable"] or not row["identity"] or not row["namespaceUid"]:
                    raise Problem("This team cannot be removed.", row["deleteReason"] or VERIFY)
                if self.target and (
                    not last or last["action"] != "create" or state["session"] != self.session
                    or row["fingerprint"] != self.op["fingerprint"] or old != self.op["new"]
                ):
                    raise Problem("This team is not the unchanged team from this lab session.", status=403)
            if not _current_pass(state) or state["approval"] or state["session"] != (self.session if self.target and not creating else ""):
                raise Problem("Wait for a healthy controller pass with no pending approval or other lab session.", VERIFY)
            if self.target and (
                state["controller"]["outcome"] != "converged" or any(r["phase"] != "Ready" for r in state["teams"].values())
            ):
                raise Problem("Wait for every team to converge before the lab change.", VERIFY)
            if _render(docs) != state["hash"]:
                raise Problem("The checkout differs from the published source.", VERIFY)
            candidate = docs.copy()
            if new is not None:
                candidate[name] = new
            else:
                del candidate[name]
            after = _render(candidate, validate=True)
            op = {
                "name": name, "action": action, "mode": self.mode, "head": self.head, "client": client, "session": self.session,
                "old": old, "new": new, "revision": revision, "submittedAt": submitted, "publishedAt": None,
                "beforeHash": state["hash"], "afterHash": after, "sourceUid": state["sourceUid"], "target": state["target"],
                "beforeVersion": state["version"], "afterVersion": "", "phase": "Awaiting review", "reason": REVIEW,
                "namespaceUid": (row or {}).get("namespaceUid", ""), "identity": (row or {}).get("identity", ""),
                "fingerprint": (row or {}).get("fingerprint", ""), "cells": (row or {}).get("cells", {}), "cellsGone": False,
                "stage": "editing",
            }
            if preview:
                return self._result(op, True)
            self._submit(op, docs)
            return self._result(op, False)

    def _submit(self, op: Doc, docs: dict[str, str]) -> None:
        if self.target:
            self._check_lab(docs)
        if docs != _files(self.directory):
            raise Problem("Team files changed during validation.")
        previous = self.op
        self._save(dict(op, previous=previous))
        try:
            _edit(self.directory, op["name"], op["old"], op["new"])
        except (OSError, Problem):
            self._save(previous)
            raise Problem("Could not safely change the selected file. Check permissions and git status.") from None
        if not self.target:
            self._save(dict(op, stage="review"))
            return

        try:
            try:
                self._check_lab(_files(self.directory))
            except Problem as err:
                err.unpublished = True
                raise
            self._save(dict(op, stage="publishing", phase="Failed", reason=UNCERTAIN))
            receipt = delegate(
                "publish-team-lab", op["action"], self.target, op["sourceUid"], op["beforeVersion"],
                op["beforeHash"], op["afterHash"], op["fingerprint"] or "-", self.session, str(int(time.time()) + 60),
            )
        except Problem as err:
            if err.unpublished:
                _edit(self.directory, op["name"], op["new"], op["old"])
                self._save(previous)
            raise
        if receipt.get("hash") != op["afterHash"] or not receipt.get("version") or not receipt.get("publishedAt"):
            raise Problem(UNCERTAIN, VERIFY)
        op.update(stage="published", afterVersion=receipt["version"], publishedAt=receipt["publishedAt"],
                  phase="Reconciling" if op["new"] else "Deleting", reason="Published. Refresh to follow the controller.")
        self._save(op)

    @staticmethod
    def _result(op: Doc, preview: bool) -> Doc:
        reason = op["reason"]
        if preview:
            reason = ("Submit to publish this one change to the authorised lab." if op["mode"] == "lab"
                      else "Submit to prepare this file for review. No publication will occur.")
        return {
            "name": op["name"], "namespace": f"team-{op['name']}", "revision": op["revision"],
            "dryRun": preview, "phase": "Preview" if preview else op["phase"], "reason": reason,
            "diff": _diff(op["name"], op["old"], op["new"]),
        }
