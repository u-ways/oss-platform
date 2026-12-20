"""The real API, publisher preconditions and controller, with disposable Kubernetes and ThunderID servers."""

from __future__ import annotations

import contextlib
import json
import shutil
import tempfile
import time
from pathlib import Path
from unittest import mock

import tthelp
import publish_team_lab
import serve_teams
import team_changes
import team_state
import test_reconcile
import ttlib
from teams_controller import observe
from teams_controller.model import parse_snapshot

CREATE = {"name": "demo-orbit", "displayName": "Demo Orbit", "codeowners": ["u-ways"]}
NS = "team-demo-orbit"


class Fixture(contextlib.ExitStack):
    """Tests call pass_once() explicitly to separate publication, observation and cell readiness."""

    def __init__(self, lab=True):
        super().__init__()
        self.home = Path(self.enter_context(tempfile.TemporaryDirectory()))
        self.root = self.home / "checkout"
        self.directory = self.root / "teams"
        self.file = self.directory / "demo-orbit.yaml"
        shutil.copytree(tthelp.ROOT / "teams", self.directory)
        (self.root / ".git").touch()
        with mock.patch.object(Path, "home", return_value=self.home):
            self.private = serve_teams.private_directory(self.root)
        self.env = test_reconcile.Env()
        self.callback(self.env.close)
        self.env.kube.put({"kind": "Namespace", "metadata": {"name": "kube-system", "uid": "lab"}})
        self.env.publish(parse_snapshot(json.loads(ttlib.render_teams(str(self.directory))[1])))
        self.target = "lab" if lab else ""
        self.version = "a" * 40
        self.dirty = ""
        self.publications = []
        self.lose_reply = False
        self.refuse = False
        self.enter_context(mock.patch.object(team_changes, "_git", side_effect=self.git))
        self.enter_context(mock.patch.object(team_changes, "delegate", side_effect=self.delegate))
        self.enter_context(mock.patch.object(team_state, "lab_accepted", return_value=True))
        self.enter_context(mock.patch.object(publish_team_lab, "TEAMS", self.directory))
        self.pass_once(cells=True)
        self.restart()

    def git(self, root, command, *args):
        if command == "status":
            return self.dirty or ("?? teams/demo-orbit.yaml" if self.file.exists() else "")
        return self.version if command == "rev-parse" else ""

    def restart(self):
        self.api = team_changes.Teams(self.root, self.private, self.target)

    def pass_once(self, cells=False):
        self.env.rec.run_pass()
        if cells:
            # OpenChoreo supplies the binding status and data-plane namespaces in a live run.
            for (kind, namespace, name), obj in list(self.env.kube.objects.items()):
                if kind != "projectreleasebindings" or "status" in obj:
                    continue
                cell = f"dp-{namespace}-{name}-0000abcd"
                obj["status"] = tthelp.ready(obj, cell)["status"]
                labels = {"openchoreo.dev/namespace": namespace, "openchoreo.dev/project": namespace[5:],
                          "oss-platform.dev/team": namespace[5:], "openchoreo.dev/environment": obj["spec"]["environment"]}
                self.env.kube.put({"kind": "Namespace", "metadata": {"name": cell, "labels": labels}})
            self.env.rec.run_pass()
        self.finished = time.time()

    def inventory(self):
        rec = self.env.rec
        source = rec.read_source()
        names = [t.name for t in source.teams]
        cluster = observe.read_cluster(rec.kube, rec.cfg, names)
        idp = observe.read_idp(rec.idp, rec.cfg, names, {member for t in source.teams for member in t.members})
        namespaces = {name: obj for (kind, _, name), obj in self.env.kube.objects.items() if kind == "namespaces"}
        cm = self.env.kube.get("configmaps", ttlib.NS, "teams-source")
        controller = team_state._controller(self.env.status())
        controller["finishedAt"] = self.finished
        return team_state.Inventory(cm, source, controller, namespaces, cluster, idp, tthelp.REFERENCE,
                                    set(cluster.namespaces), time.time())

    def delegate(self, recipe, *args):
        live = self.inventory()
        if recipe == "inspect-team-state":
            return live.report()
        assert recipe == "publish-team-lab"
        if self.refuse:
            raise team_changes.Problem("Concurrent change", unpublished=True)
        proposed = publish_team_lab.prepare(live, args)
        saved = self.env.kube.put(proposed)
        self.publications.append(proposed)
        if self.lose_reply:
            raise team_changes.Problem("Lost response")
        return {"hash": args[5], "publishedAt": time.time(), "version": saved["metadata"]["resourceVersion"]}

    def row(self):
        return next((t for t in self.api.listing()["teams"] if t["name"] == "demo-orbit"), None)

    def create(self):
        self.api.change(None, CREATE, "portal")
        self.pass_once(cells=True)
        return self.row()

    def delete(self):
        row = self.row()
        return self.api.change(row["name"], {"confirm": row["name"], "revision": row["revision"]}, "cli")

    def drop_cells(self):
        for cell in self.api.op["cells"].values():
            self.env.kube.drop_namespace(cell)
