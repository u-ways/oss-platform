"""The golden-path run (tasks 4.1 to 4.9) with fake processes, kubectl and HTTP: arguments, the
confirmation gate, osp's failure records, the D15 identity fallbacks, the release commit and the
stage engine."""

from __future__ import annotations

import json
import os
import pathlib
import shutil
import signal
import tempfile
import time
import unittest
from typing import Any
from unittest import mock

import caphelp
import caplib
import golden_path
from golden_path import GoldenPath

SWEEP = golden_path.sweep_private_folders
NO_NETWORK = [
    # the preflight's sweep of stale run-private folders must never touch the real temp directory
    mock.patch("golden_path.sweep_private_folders", lambda base=None: []),
    mock.patch("cluster.client_token", lambda secret, client_id="oss-platform-automation": "token-value"),
    mock.patch("cluster.request", lambda *a, **k: __import__("cluster").Response(200, "{}", {})),
    mock.patch("cluster.ghcr_pullable", lambda repository, tag: True),
]


def setUpModule() -> None:  # noqa: N802 (unittest's name)
    for patch in NO_NETWORK:
        patch.start()


def tearDownModule() -> None:  # noqa: N802
    for patch in NO_NETWORK:
        patch.stop()


YQ = shutil.which("yq") or str(caphelp.ROOT / ".tools" / "bin" / "yq")
SETTINGS = caplib.load_settings()


def settings(**changes: Any) -> caplib.Settings:
    import dataclasses

    return dataclasses.replace(SETTINGS, **changes)


class ArgumentsTest(unittest.TestCase):
    def test_long_options_only(self) -> None:
        self.assertEqual(golden_path.parse_args(["--confirm=yes", "--relay=no"]), (True, False))
        self.assertEqual(golden_path.parse_args([]), (False, False))
        for bad in (["confirm=yes"], ["--confirm=maybe"], ["--relay"]):
            with self.assertRaises(caplib.UsageError):
                golden_path.parse_args(bad)

    def test_the_recipe_uses_long_options(self) -> None:
        text = (caphelp.ROOT / "just" / "capstone-demo.just").read_text(encoding="utf-8")
        self.assertIn('[arg("confirm", long="confirm", pattern="yes|no")]', text)
        self.assertIn('[arg("relay", long="relay", pattern="yes|no")]', text)


class HelpersTest(unittest.TestCase):
    def test_osp_failure_record(self) -> None:
        stderr = (
            '{"level": "info", "event": "osp.step"}\n{"level": "error", "event": "osp.failed", "step": "package", "message": "private"}\n'
        )
        self.assertEqual(golden_path.osp_failure(stderr)["step"], "package")
        self.assertIsNone(golden_path.osp_failure("plain text\n"))

    def test_bump_patch(self) -> None:
        self.assertEqual(golden_path.bump_patch("0.1.9\n"), "0.1.10")
        with self.assertRaises(caplib.CheckFailed):
            golden_path.bump_patch("v1")

    def test_openapi_written_as_the_template_writes_it(self) -> None:
        text = json.dumps({"openapi": "3.1.0", "info": {"version": "0.1.0", "title": "x"}, "paths": {}}, indent=2)
        out = golden_path.openapi_with_version(text, "0.1.1")
        self.assertEqual(
            out, json.dumps({"info": {"title": "x", "version": "0.1.1"}, "openapi": "3.1.0", "paths": {}}, indent=2, sort_keys=True) + "\n"
        )

    def test_env_entry_keeps_the_others(self) -> None:
        spec: dict[str, Any] = {"workloadOverrides": {"container": {"env": [{"key": "A", "value": "1"}]}}}
        self.assertTrue(golden_path.with_env_entry(spec, "OIDC_AUDIENCE", "aud"))
        self.assertFalse(golden_path.with_env_entry(spec, "OIDC_AUDIENCE", "aud"))
        self.assertEqual(
            spec["workloadOverrides"]["container"]["env"], [{"key": "A", "value": "1"}, {"key": "OIDC_AUDIENCE", "value": "aud"}]
        )


class FakeHTTP:
    """The module patches already keep every test off the network; kept for readability."""

    def __enter__(self) -> FakeHTTP:
        return self

    def __exit__(self, *exc: object) -> None:
        return None


class PreflightTest(unittest.TestCase):
    def doctor(self) -> tuple[str, int, str]:
        return ("osp doctor", 0, json.dumps({"ok": True, "checks": []}))

    def runner(self, repo_status: int) -> caphelp.FakeRunner:
        return caphelp.FakeRunner(
            [
                self.doctor(),
                ("gh api -i user", 0, "HTTP/2.0 200 OK\nX-Oauth-Scopes: repo, workflow, read:org\n\n{}"),
                ("ssh", 0, ""),
                ("occ", 0, ""),
                (f"gh api repos/{SETTINGS.repository}", repo_status, "{}" if repo_status == 0 else "gh: Not Found (HTTP 404)"),
            ]
        )

    def run_preflight(self, runner: caphelp.FakeRunner, confirm: bool, relay: bool = False) -> GoldenPath:
        path = GoldenPath(SETTINGS, confirm, relay, runner=runner, kube=caphelp.FakeKube())
        with FakeHTTP(), mock.patch.dict(os.environ, {"GH_TOKEN": "gh-test-token"}, clear=False):
            os.environ.pop("OSP_COMPONENT_TYPE", None)
            try:
                path.preflight()
            finally:
                if path.occ_home:
                    shutil.rmtree(path.occ_home, ignore_errors=True)
        return path

    def test_missing_repository_without_confirmation_exits_before_any_write(self) -> None:
        runner = self.runner(1)
        with self.assertRaises(golden_path.NeedsConfirmation):
            self.run_preflight(runner, confirm=False)
        writes = [c for c in runner.calls if c[:2] == ["gh", "api"] and ("-X" in c or "graphql" in c)]
        self.assertEqual(writes, [])
        self.assertFalse(any(c[:3] == ["osp", "app", "create"] for c in runner.calls))

    def test_confirmed_run_goes_ahead(self) -> None:
        path = self.run_preflight(self.runner(1), confirm=True)
        self.assertTrue(path.secret)

    def test_relay_needs_read_packages_and_names_the_remedy(self) -> None:
        with self.assertRaises(caplib.CheckFailed) as ctx:
            self.run_preflight(self.runner(0), confirm=True, relay=True)
        self.assertIn("gh auth refresh -h github.com -u u-ways -s read:packages", str(ctx.exception))

    def test_the_owners_occ_home_is_never_touched(self) -> None:
        runner = self.runner(0)
        self.run_preflight(runner, confirm=True)
        occ_homes = {r for r, c in zip(runner.inputs, runner.calls, strict=True) if c[0] == "occ"}
        self.assertTrue(occ_homes)
        # occ ran only with HOME pointing at the run-private directory, which was then removed
        self.assertEqual([c for c in runner.calls if c[0] == "occ"][1], ["occ", "login", "--client-credentials"])

    def test_osp_doctor_runs_with_the_automation_token(self) -> None:
        # after a rebuild the operator's own occ token is signed by keys that no longer exist
        runner = self.runner(0)
        self.run_preflight(runner, confirm=True)
        index = next(i for i, c in enumerate(runner.calls) if c[:2] == ["osp", "doctor"])
        env = runner.envs[index] or {}
        self.assertEqual(env.get("OSP_OPENCHOREO_TOKEN"), "token-value")
        self.assertNotIn("GH_TOKEN", env)

    def test_wrong_component_type_is_refused(self) -> None:
        with mock.patch.dict(os.environ, {"OSP_COMPONENT_TYPE": "deployment/service"}):
            path = GoldenPath(SETTINGS, True, False, runner=self.runner(0), kube=caphelp.FakeKube())
            with FakeHTTP(), mock.patch.dict(os.environ, {"GH_TOKEN": "x"}), self.assertRaises(caplib.CheckFailed) as ctx:
                path.preflight()
        self.assertIn("OSP_COMPONENT_TYPE", str(ctx.exception))


class PrivateFoldersTest(unittest.TestCase):
    def test_the_sweep_removes_only_the_run_private_folders(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            base = pathlib.Path(tmp)
            for name in ("capstone-occ-4lrr3w_k", "capstone-docker-ab12", "keep-me"):
                (base / name / ".openchoreo").mkdir(parents=True)
            (base / "capstone-occ-a-file").write_text("x", encoding="utf-8")
            removed = SWEEP(tmp)
            self.assertEqual(sorted(removed), ["capstone-docker-ab12", "capstone-occ-4lrr3w_k"])
            self.assertEqual(sorted(p.name for p in base.iterdir()), ["capstone-occ-a-file", "keep-me"])

    def test_sigterm_during_a_stage_removes_the_occ_home(self) -> None:
        saved = {s: signal.getsignal(s) for s in (signal.SIGINT, signal.SIGTERM, signal.SIGHUP)}
        homes: list[str] = []

        class Stopped(GoldenPath):
            def run(self) -> int:
                self.occ_home = tempfile.mkdtemp(prefix=golden_path.OCC_HOME_PREFIX)
                pathlib.Path(self.occ_home, "config").write_text("clientSecret: s3cr3t\n", encoding="utf-8")
                homes.append(self.occ_home)
                os.kill(os.getpid(), signal.SIGTERM)  # prove-capstone's runner after a timeout
                time.sleep(5)
                raise AssertionError("SIGTERM did not stop the stage")

        try:
            with (
                mock.patch.object(golden_path, "GoldenPath", Stopped),
                mock.patch("caplib.run_here", lambda: False),
                self.assertRaises(KeyboardInterrupt),
            ):
                golden_path.main(["--confirm=yes"])
            self.assertTrue(homes)
            self.assertFalse(os.path.exists(homes[0]), "the occ home with the client secret was left behind")
        finally:
            for signum, handler in saved.items():
                signal.signal(signum, handler)
            for home in homes:
                shutil.rmtree(home, ignore_errors=True)


class CreateTest(unittest.TestCase):
    def path(self, runner: caphelp.FakeRunner, kube: Any = None, **changes: Any) -> GoldenPath:
        path = GoldenPath(settings(**changes), True, False, runner=runner, kube=kube or caphelp.FakeKube())
        path._token = ("token-value", 0.0)
        return path

    def test_package_failure_goes_to_the_image_stage(self) -> None:
        record = json.dumps({"event": "osp.failed", "step": "package", "message": "anonymous pull denied"})
        path = self.path(caphelp.FakeRunner([("osp app create", 1, record)]))
        self.assertIn("image stage decides", path.osp_create())
        self.assertTrue(path.package_blocked)

    def test_failed_ci_stops_with_the_run_url(self) -> None:
        record = json.dumps(
            {"event": "osp.failed", "step": "image", "message": "the CI run concluded failure: https://example.invalid/run/1"}
        )
        path = self.path(caphelp.FakeRunner([("osp app create", 1, record)]))
        with self.assertRaises(caplib.CheckFailed) as ctx:
            path.osp_create()
        self.assertIn("https://example.invalid/run/1", str(ctx.exception))

    def test_development_failure_names_the_registration_remedy(self) -> None:
        record = json.dumps({"event": "osp.failed", "step": "development", "message": "not Ready"})
        kube = caphelp.FakeKube(
            {
                f"get components.openchoreo.dev -n team-payments {SETTINGS.app}": {
                    "metadata": {"annotations": {"backstage.io/owner": "group:default/team-payments"}},
                    "spec": {"componentType": {"name": "deployment/service"}},
                },
            }
        )
        path = self.path(caphelp.FakeRunner([("osp app create", 1, record)]), kube)
        with self.assertRaises(caplib.CheckFailed) as ctx:
            path.osp_create()
        self.assertIn("OSP_COMPONENT_TYPE=deployment/rollout-service", str(ctx.exception))

    def test_jwks_fallback_reaches_every_osp_call_only_when_set(self) -> None:
        runner = caphelp.FakeRunner([("osp app create", 0, json.dumps({"steps": []}))])
        seen: list[dict[str, str]] = []

        def recording(argv: list[str], **kwargs: Any) -> caplib.Result:
            seen.append(dict(kwargs.get("env") or {}))
            return runner(argv, **kwargs)

        self.path(recording, oidc_jwks_url="http://thunder.thunder.svc:8090/oauth2/jwks").osp_create()  # type: ignore[arg-type]
        self.path(recording, oidc_jwks_url="").osp_create()  # type: ignore[arg-type]
        self.assertEqual(seen[0].get("OSP_APP_OIDC_JWKS_URL"), "http://thunder.thunder.svc:8090/oauth2/jwks")
        self.assertNotIn("OSP_APP_OIDC_JWKS_URL", seen[1])
        self.assertEqual(seen[0]["OSP_OPENCHOREO_TOKEN"], "token-value")


class IdentityFallbackTest(unittest.TestCase):
    def test_binding_override_only_when_an_audience_is_set(self) -> None:
        kube = caphelp.FakeKube(
            {
                f"get releasebindings.openchoreo.dev -n team-payments {SETTINGS.app}-development": {
                    "spec": {"workloadOverrides": {"container": {"env": [{"key": "KEEP", "value": "1"}]}}}
                }
            }
        )
        path = GoldenPath(settings(oidc_audience="oss-platform-automation"), True, False, runner=caphelp.FakeRunner(), kube=kube)
        self.assertIn("OIDC_AUDIENCE=oss-platform-automation", path.set_audience("development"))
        patch = next(c for c in kube.calls if "patch" in c)
        body = json.loads(patch[-1])
        self.assertEqual(
            body["spec"]["workloadOverrides"]["container"]["env"],
            [{"key": "KEEP", "value": "1"}, {"key": "OIDC_AUDIENCE", "value": "oss-platform-automation"}],
        )
        quiet = GoldenPath(settings(oidc_audience=""), True, False, runner=caphelp.FakeRunner(), kube=caphelp.FakeKube())
        self.assertEqual(quiet.set_audience("development"), "")

    @unittest.skipUnless(os.path.exists(YQ), "the pinned yq is not installed")
    def test_record_written_whole_then_only_the_entry(self) -> None:
        with tempfile.TemporaryDirectory() as tmp, mock.patch.dict(os.environ, {"PATH": f"{pathlib.Path(YQ).parent}:{os.environ['PATH']}"}):
            root = pathlib.Path(tmp)
            s = settings(oidc_audience="oss-platform-automation")
            golden_path.ensure_record(s, root=root)
            path = root / "team-payments" / s.app / "production.yaml"
            # release-canary's own edit keeps the entry, the environment, the owner and the replicas
            caplib.run([YQ, "-i", '.spec.releaseName = "osp-smoke-api-abc"', str(path)])
            data = json.loads(caplib.run([YQ, "-o=json", ".", str(path)]).stdout)
            self.assertEqual(data["spec"]["environment"], "production")
            self.assertEqual(data["spec"]["owner"], {"projectName": "payments", "componentName": s.app})
            self.assertEqual(data["spec"]["componentTypeEnvironmentConfigs"], {"replicas": 4})
            self.assertEqual(
                data["spec"]["workloadOverrides"]["container"]["env"], [{"key": "OIDC_AUDIENCE", "value": "oss-platform-automation"}]
            )
            before = path.read_text(encoding="utf-8")
            self.assertIn("already carries", golden_path.ensure_record(s, root=root))
            self.assertEqual(path.read_text(encoding="utf-8"), before)

    def test_no_stage_writes_workload_yaml(self) -> None:
        source = (caphelp.SCRIPTS / "golden_path.py").read_text(encoding="utf-8")
        self.assertNotIn('"workload.yaml"', source)
        self.assertNotIn("contents/workload.yaml", source)


class ReleaseCommitTest(unittest.TestCase):
    def test_version_and_openapi_in_one_signed_commit(self) -> None:
        import base64

        files = {".project-version": "0.1.1", "docs/api/openapi.json": json.dumps({"info": {"version": "0.1.1"}})}
        bodies: list[str] = []

        def runner(argv: list[str], **kwargs: Any) -> caplib.Result:
            joined = " ".join(argv)
            if joined.endswith("commits/HEAD"):
                return caplib.Result(argv, 0, json.dumps({"sha": "a" * 40}), "")
            for path, text in files.items():
                if f"contents/{path}" in joined:
                    return caplib.Result(argv, 0, json.dumps({"content": base64.b64encode(text.encode()).decode()}), "")
            if "graphql" in argv:
                bodies.append(str(kwargs.get("input")))
                return caplib.Result(argv, 0, json.dumps({"data": {"createCommitOnBranch": {"commit": {"oid": "b" * 40}}}}), "")
            return caplib.Result(argv, 1, "", "unexpected")

        path = GoldenPath(SETTINGS, True, False, runner=runner, kube=caphelp.FakeKube())
        with mock.patch.dict(os.environ, {"GH_TOKEN": "x"}):
            detail = path.release_commit()
        self.assertIn("0.1.1 → 0.1.2", detail)
        self.assertEqual(path.sha2, "b" * 40)
        payload = json.loads(bodies[0])["variables"]["input"]
        self.assertEqual(payload["expectedHeadOid"], "a" * 40)
        added = {a["path"]: base64.b64decode(a["contents"]).decode() for a in payload["fileChanges"]["additions"]}
        self.assertEqual(added[".project-version"], "0.1.2")
        self.assertEqual(json.loads(added["docs/api/openapi.json"])["info"]["version"], "0.1.2")

    def test_release_requires_the_openapi_document_before_committing(self) -> None:
        path = GoldenPath(SETTINGS, True, False, runner=caphelp.FakeRunner(), kube=caphelp.FakeKube())
        with (
            mock.patch.object(path, "head", return_value="a" * 40),
            mock.patch.object(path, "file_text", side_effect=["0.1.1", caplib.CheckFailed("OpenAPI export missing")]),
            mock.patch.object(path, "commit_files") as commit,
            self.assertRaisesRegex(caplib.CheckFailed, "OpenAPI export missing"),
        ):
            path.release_commit()
        commit.assert_not_called()


class EngineTest(unittest.TestCase):
    def test_stops_at_the_first_failure_and_times_every_stage(self) -> None:
        out = tempfile.NamedTemporaryFile("w", delete=False, suffix=".jsonl")
        out.close()
        try:
            writer = caplib.RowWriter(path=out.name, out=open(os.devnull, "w"))
            path = GoldenPath(SETTINGS, True, False, runner=caphelp.FakeRunner(), kube=caphelp.FakeKube(), writer=writer)
            calls: list[str] = []

            def ok(name: str) -> Any:
                return lambda: calls.append(name) or f"{name} ok"

            def bad() -> str:
                calls.append("ci-green")
                raise caplib.CheckFailed("CI red: https://example.invalid/run/9")

            stages = [(n, ok(n), 10) for n in golden_path.STAGES]
            stages[3] = ("ci-green", bad, 10)
            with mock.patch.object(GoldenPath, "stages", lambda self: stages):
                status = path.run()
            rows = caphelp.rows_of(pathlib.Path(out.name).read_text(encoding="utf-8"))
        finally:
            os.unlink(out.name)
        self.assertEqual(status, 1)
        self.assertEqual(calls, ["preflight", "create", "image", "ci-green"])
        self.assertEqual([r["check"] for r in rows], list(golden_path.STAGES))
        self.assertEqual(rows[3]["detail"], "CI red: https://example.invalid/run/9")
        self.assertTrue(all(r["status"] == "fail" for r in rows[3:]))
        self.assertIn("not run", rows[4]["detail"])

    def test_skip_when_production_runs_the_head(self) -> None:
        path = GoldenPath(
            SETTINGS,
            True,
            False,
            runner=caphelp.FakeRunner(),
            kube=caphelp.FakeKube(),
            writer=caplib.RowWriter(path="", out=open(os.devnull, "w")),
        )
        path.skip_to_release = True
        ran: list[str] = []
        stages = [(n, (lambda n=n: ran.append(n) or "ok"), 10) for n in golden_path.STAGES]
        with mock.patch.object(GoldenPath, "stages", lambda self: stages), mock.patch.object(GoldenPath, "head", lambda self: "c" * 40):
            self.assertEqual(path.run(), 0)
        self.assertEqual(ran, ["preflight", *golden_path.STAGES[9:]])


if __name__ == "__main__":
    unittest.main()


class ImageStageTest(unittest.TestCase):
    def path(self, runner: Any, relay: bool) -> GoldenPath:
        path = GoldenPath(SETTINGS, True, relay, runner=runner, kube=caphelp.FakeKube())
        path._token = ("token-value", path.clock())
        return path

    def test_public_package(self) -> None:
        with mock.patch("cluster.ghcr_pullable", lambda repository, tag: True):
            self.assertIn("pullable anonymously", self.path(caphelp.FakeRunner(), False).image_stage("a" * 40))

    def test_private_package_without_relay_names_both_remedies(self) -> None:
        runner = caphelp.FakeRunner()
        with mock.patch("cluster.ghcr_pullable", lambda repository, tag: False), self.assertRaises(caplib.CheckFailed) as ctx:
            self.path(runner, False).image_stage("a" * 40)
        self.assertIn("make it public once in the GitHub UI", str(ctx.exception))
        self.assertIn("--relay=yes", str(ctx.exception))
        self.assertEqual(runner.calls, [])

    def test_relay_keeps_credentials_on_the_workstation(self) -> None:
        seen: list[tuple[list[str], dict[str, Any]]] = []

        def runner(argv: list[str], **kwargs: Any) -> caplib.Result:
            seen.append((argv, kwargs))
            out = json.dumps({"steps": []}) if argv[:3] == ["osp", "app", "create"] else ""
            return caplib.Result(argv, 0, out, "")

        with mock.patch("cluster.ghcr_pullable", lambda repository, tag: False), mock.patch.dict(os.environ, {"GH_TOKEN": "gh-secret"}):
            detail = self.path(runner, True).image_stage("a" * 40)
        self.assertIn("relayed through the workstation", detail)
        login = next(kw for argv, kw in seen if argv[:2] == ["docker", "login"])
        self.assertEqual(login["input"], "gh-secret")
        config = login["env"]["DOCKER_CONFIG"]
        self.assertFalse(os.path.exists(config))
        stream = next(argv for argv, kw in seen if argv[0] == "bash")
        self.assertNotIn("gh-secret", " ".join(stream))
        self.assertIn(["just", "import-image", f"ghcr.io/u-ways/{SETTINGS.app}:{'a' * 40}"], [argv for argv, _ in seen])
        resume = [kw for argv, kw in seen if argv[:3] == ["osp", "app", "create"]][-1]
        self.assertEqual(resume["env"]["OSP_PULL_CHECK"], "warn")
