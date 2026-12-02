"""Lab policy data (task 4.6): the counting rule on the S6 fixtures, the image_key() port, the yq
edits of the two constraint files and the admission dry run."""

from __future__ import annotations

import json
import os
import pathlib
import shutil
import tempfile
import unittest
from unittest import mock

import caphelp
import caplib
import policy_data

SHA = "2f87a29430dc769fa4a0e2ecc3e072cbe3536dcd"
IMAGE = f"ghcr.io/u-ways/osp-smoke-api:{SHA}"
YQ = shutil.which("yq") or str(caphelp.ROOT / ".tools" / "bin" / "yq")


class CountingTest(unittest.TestCase):
    def test_fixture_counts_every_critical_and_fixable_high_only(self) -> None:
        scan = json.loads((caphelp.FIXTURES / "grype-image.scan.json").read_text(encoding="utf-8"))
        self.assertEqual(policy_data.counts(scan), (1, 1))

    def test_the_unfixed_highs_left_out_are_counted_for_the_comment(self) -> None:
        scan = json.loads((caphelp.FIXTURES / "grype-image.scan.json").read_text(encoding="utf-8"))
        self.assertEqual(policy_data.unfixed_highs(scan), 1)
        comment = policy_data.note("https://example.invalid/run/7", 18)
        self.assertIn("this tag only, from https://example.invalid/run/7", comment)
        self.assertIn("(18 unfixed not counted)", comment)

    def test_unfixed_highs_are_not_counted_but_criticals_are(self) -> None:
        doc = {
            "schema": policy_data.FINDINGS_SCHEMA,
            "findings": [
                {"severity": "HIGH", "fixable": False},
                {"severity": "HIGH", "fixable": True},
                {"severity": "CRITICAL", "fixable": False},
                {"severity": "HIGH", "fixable": True, "excluded": {"reason": "x"}},
            ],
        }
        self.assertEqual(policy_data.counts(doc), (1, 1))

    def test_other_documents_are_refused(self) -> None:
        with self.assertRaises(caplib.CheckFailed):
            policy_data.counts({"schema": "something/else", "findings": []})

    def test_coverage_rounds_down_to_one_decimal(self) -> None:
        cov = json.loads((caphelp.FIXTURES / "coverage.json").read_text(encoding="utf-8"))
        self.assertEqual(policy_data.coverage(cov), 96.2)
        self.assertEqual(policy_data.coverage({"totals": {"percent_covered": 79.99}}), 79.9)
        with self.assertRaises(caplib.CheckFailed):
            policy_data.coverage({"totals": {}})


class KeyTest(unittest.TestCase):
    def test_image_key_matches_the_policy(self) -> None:
        self.assertEqual(policy_data.image_key(IMAGE), "ghcr.io/u-ways/osp-smoke-api")
        self.assertEqual(policy_data.image_key(IMAGE + "@sha256:" + "a" * 64), "ghcr.io/u-ways/osp-smoke-api")
        self.assertEqual(policy_data.image_key("registry.test:5000/x/y:1.2"), "registry.test:5000/x/y")
        self.assertEqual(policy_data.image_key("registry.test:5000/x/y"), "registry.test:5000/x/y")

    def test_scan_key_is_the_exact_reference_the_policy_prefers(self) -> None:
        # the policy's scan_entry() reads without_digest(image) before the repository key, so the entry
        # judges this release only and an unscanned tag (an older release, a rollback) has no entry
        self.assertEqual(policy_data.scan_key(IMAGE), IMAGE)
        self.assertEqual(policy_data.scan_key(IMAGE + "@sha256:" + "a" * 64), IMAGE)
        template = (caphelp.ROOT / "policies" / "vulnerability-scan" / "template.yaml").read_text(encoding="utf-8")
        self.assertIn('without_digest(image) := split(image, "@")[0]', template)
        self.assertIn("scan_entry(image) := scan_data[without_digest(image)]", template)

    def test_validation(self) -> None:
        policy_data.validate(IMAGE, SHA, 0, 3, 96.2)
        for image, sha in ((f"docker.io/x/y:{SHA}", SHA), (IMAGE, "abc"), (IMAGE, "0" * 40)):
            with self.assertRaises(caplib.UsageError):
                policy_data.validate(image, sha, 0, 0, 0)
        with self.assertRaises(caplib.UsageError):
            policy_data.validate(IMAGE, SHA, -1, 0, 0)


@unittest.skipUnless(os.path.exists(YQ), "the pinned yq is not installed")
class EditTest(unittest.TestCase):
    def setUp(self) -> None:
        self.tmp = tempfile.TemporaryDirectory()
        base = pathlib.Path(self.tmp.name)
        self.cve = base / "cve.yaml"
        self.cov = base / "cov.yaml"
        shutil.copy(policy_data.CVE_FILE, self.cve)
        shutil.copy(policy_data.COVERAGE_FILE, self.cov)
        self.env = mock.patch.dict(os.environ, {"PATH": f"{pathlib.Path(YQ).parent}:{os.environ['PATH']}"})
        self.env.start()

    def tearDown(self) -> None:
        self.env.stop()
        self.tmp.cleanup()

    def read(self, path: pathlib.Path, expr: str) -> str:
        return caplib.run([YQ, "-o=json", expr, str(path)], timeout=30).stdout.strip()

    def test_writes_both_keys_and_updates_in_place(self) -> None:
        comment = policy_data.note("https://example.invalid/run/7", 18)
        policy_data.edit_files(IMAGE, SHA, 0, 2, 96.2, cve_file=self.cve, coverage_file=self.cov, comment=comment)
        policy_data.edit_files(IMAGE, SHA, 1, 0, 96.2, cve_file=self.cve, coverage_file=self.cov, comment=comment)
        data = json.loads(self.read(self.cve, ".spec.parameters.vulnerabilityData"))
        self.assertEqual(data[IMAGE], {"critical": 1, "high": 0})
        self.assertNotIn("ghcr.io/u-ways/osp-smoke-api", data)
        self.assertEqual(data["httpd"], {"critical": 2, "high": 4})
        coverage = json.loads(self.read(self.cov, ".spec.parameters.coverageData"))
        self.assertEqual(coverage[SHA], 96.2)
        self.assertIn(f'"{SHA}": 96.2', self.cov.read_text(encoding="utf-8"))
        text = self.cve.read_text(encoding="utf-8")
        self.assertIn(f'"{IMAGE}":', text)
        # the comment sits right above the entry, once, however often the release is recorded
        self.assertEqual(text.count("from https://example.invalid/run/7:"), 1)
        self.assertIn(f"# every critical finding, and the high findings that have a fix (18 unfixed not counted).\n"
                      f'      "{IMAGE}":', text)

    def test_a_numeric_looking_commit_stays_a_string(self) -> None:
        sha = "1234567e" + "0" * 32
        policy_data.edit_files(f"ghcr.io/u-ways/osp-smoke-api:{sha}", sha, 0, 0, 90.0, cve_file=self.cve, coverage_file=self.cov)
        coverage = json.loads(self.read(self.cov, ".spec.parameters.coverageData"))
        self.assertIn(sha, coverage)


class AdmissionTest(unittest.TestCase):
    def test_dry_run_in_a_production_labelled_throwaway_namespace(self) -> None:
        kube = caphelp.FakeKube()
        detail = policy_data.admission(IMAGE, SHA, kube)
        self.assertIn("admitted", detail)
        verbs = [c[0] for c in kube.calls]
        self.assertEqual(verbs, ["create", "apply", "delete"])
        self.assertIn("--dry-run=server", kube.calls[1])

    def test_denial_stops_and_the_namespace_is_deleted(self) -> None:
        class Denying(caphelp.FakeKube):
            def run(self, *args: str, input: str | None = None, timeout: float = 120) -> caplib.Result:
                self.calls.append(args)
                if args[0] == "apply":
                    return caplib.Result(list(args), 1, "", "admission webhook denied: Image has 2 critical CVEs")
                return caplib.Result(list(args), 0, "", "")

        kube = Denying()
        with self.assertRaises(caplib.CheckFailed) as ctx:
            policy_data.admission(IMAGE, SHA, kube)
        self.assertIn("2 critical CVEs", str(ctx.exception))
        self.assertEqual(kube.calls[-1][:2], ("delete", "namespace"))

    def test_the_deployment_is_parked_compliant_and_annotated(self) -> None:
        manifest = policy_data.deployment("verify-capstone-abc123", IMAGE, SHA)
        self.assertEqual(manifest["spec"]["replicas"], 0)
        self.assertEqual(manifest["metadata"]["annotations"]["commit-sha"], SHA)
        self.assertTrue(manifest["spec"]["template"]["spec"]["securityContext"]["runAsNonRoot"])


class RecordTest(unittest.TestCase):
    def test_artefacts_are_read_from_the_release_run(self) -> None:
        scan = (caphelp.FIXTURES / "grype-image.scan.json").read_text(encoding="utf-8")
        runs = json.dumps({"workflow_runs": [
            {"id": 8, "head_sha": "a" * 40, "conclusion": "success"},
            {"id": 7, "head_sha": SHA, "conclusion": "success", "html_url": "https://example.invalid/run/7"},
        ]})
        arts = json.dumps({"artifacts": [{"name": "grype-image.scan.json", "id": 1}, {"name": "test-reports", "id": 2}]})

        def runner(argv: list[str], **kwargs: object) -> caplib.Result:
            joined = " ".join(argv)
            if "workflows/CI.yml/runs?head_sha=" in joined:
                return caplib.Result(argv, 0, '{"workflow_runs": []}', "")
            if "workflows/CI.yml/runs?per_page=20" in joined:
                return caplib.Result(argv, 0, runs, "")
            if "runs/7/artifacts" in joined:
                return caplib.Result(argv, 0, arts, "")
            if argv[0] == "bash":
                target = pathlib.Path(argv[-1])
                body = scan if "artifacts/1/" in argv[-2] else (caphelp.FIXTURES / "coverage.json").read_text(encoding="utf-8")
                target.write_text(body, encoding="utf-8")
                return caplib.Result(argv, 0, "", "")
            return caplib.Result(argv, 1, "", "unexpected")

        with mock.patch.dict(os.environ, {"GH_TOKEN": "test-token-value"}):
            got = policy_data.release_data("u-ways/osp-smoke-api", SHA, runner)
        self.assertEqual(got, (1, 1, 1, 96.2, "https://example.invalid/run/7"))


if __name__ == "__main__":
    unittest.main()
