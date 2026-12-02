"""Logs and secrets: masking at every verbosity, with the real adapters on recorded replies."""

import io
import json
import logging
from pathlib import Path

from conftest import World
from fakes import FakeRunner
from recorded import RecordedApi
from test_openchoreo import occ_config

from osp.__main__ import main
from osp.deps import Deps
from osp.github import Completed, GhCli
from osp.logs import Masker, configure, event
from osp.openchoreo import HttpOpenChoreo, OpenChoreo, TokenSource
from osp.settings import Settings

GH_SECRET = "gho_known-test-value-0001"
OC_SECRET = "oc-known-test-value-0002"
CLIENT_SECRET = "client-known-test-value-0003"


def test_debug_logs_stay_clean(world: World, tmp_path: Path) -> None:
    occ_config(tmp_path, "occ-known-token-0004", secret=CLIENT_SECRET)
    runner = FakeRunner({("gh", "repo", "list"): Completed(0, "[]", "")})
    out, err = io.StringIO(), io.StringIO()
    deps = world.deps(out, err)
    deps.env = {**deps.env, "GH_TOKEN": GH_SECRET, "OSP_OPENCHOREO_TOKEN": OC_SECRET}
    deps.home = tmp_path
    deps.runner = runner
    deps.make_github = lambda d, s, m: GhCli(runner, d.env, s.github_owner, s.template_repo, m)

    def openchoreo(d: Deps, s: Settings, m: Masker, log: logging.Logger) -> OpenChoreo:
        tokens = TokenSource(s, tmp_path, runner, lambda: 0.0, m, log)
        event(log, logging.DEBUG, "test.leak", f"would leak {OC_SECRET} and {CLIENT_SECRET} and {GH_SECRET}")
        return HttpOpenChoreo(tokens, log, transport=RecordedApi(token=OC_SECRET).transport())

    deps.make_openchoreo = openchoreo
    assert main(["app", "list", "-vv"], deps) == 0
    text = out.getvalue() + err.getvalue()
    assert "openchoreo.request" in text and "would leak" in text
    for secret in (GH_SECRET, OC_SECRET, CLIENT_SECRET, "occ-known-token-0004", "refresh-value-0001"):
        assert secret not in text
    assert all(GH_SECRET not in " ".join(call.argv) for call in runner.calls)


def test_pretty_and_json_formatters() -> None:
    masker = Masker()
    masker.add("short")
    masker.add("long-secret-value")
    stream = io.StringIO()
    log = configure(stream, verbosity=2, env={"OSP_LOG_FORMAT": "json"}, is_tty=True, masker=masker, run_id="r1")
    event(log, logging.DEBUG, "x.y", "hello long-secret-value", nested={"k": ["long-secret-value"]})
    record = json.loads(stream.getvalue())
    assert record["message"] == "hello ***" and record["nested"] == {"k": ["***"]} and record["run_id"] == "r1"
    stream = io.StringIO()
    log = configure(stream, verbosity=1, env={"FORCE_COLOR": "1"}, is_tty=True, masker=masker)
    event(log, logging.INFO, "x.y", "short is not masked", key="v", empty="")
    assert stream.getvalue() == "\x1b[36minfo:\x1b[0m short is not masked (key=v)\n"
    stream = io.StringIO()
    log = configure(stream, verbosity=0, env={}, is_tty=False, masker=masker)
    event(log, logging.INFO, "x.y", "hidden at the default threshold")
    assert stream.getvalue() == ""
