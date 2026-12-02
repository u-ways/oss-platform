"""Lab policy data through the guardrails' own data files (add-capstone-demo design D8):
`just record-policy-data <image> <sha>` on the workstation and `just verify-image-admission` on
the server.

The release's scan and coverage come from its own CI run: the container scan's normalised findings
document (oss-security-workflows/findings/v1, artefact `grype-image.scan.json`) and
`test-reports/coverage.json`. They are written with the pinned yq into
policies/vulnerability-scan/constraint.yaml and policies/code-coverage/constraint.yaml (key: the
40-hex commit), published with `just apply-policies`, and proven with a server dry run before
staging. The scan key is the exact image reference without its digest
(`ghcr.io/u-ways/<app>:<sha>`, the policy's without_digest()), which the policy prefers over a
repository key: the entry judges the scanned release only, so a tag that was never scanned, such as
an older release a rollback re-binds, has no entry and is denied. Each entry carries a comment
naming its CI run and the counting rule.

Counting rule (spike S6): every non-excluded critical finding, and every non-excluded high finding
that has a fix. The demo image's Debian base carries high findings with no fix released (18 of
them on 2026-12-02), which no release of the app can remove; counting them would deny every
release. Criticals count whatever their fix state, so the rule is stricter than the security
workflow's own container gate (`CRITICAL|fixed`).
"""

from __future__ import annotations

import json
import math
import os
import pathlib
import re
import secrets
import tempfile
from collections.abc import Callable, Mapping, Sequence
from typing import Any

import caplib
from caplib import ROOT, CheckFailed, UsageError, log

SCAN_ARTEFACT = "grype-image.scan.json"
COVERAGE_ARTEFACT = "test-reports"
FINDINGS_SCHEMA = "oss-security-workflows/findings/v1"
CVE_FILE = ROOT / "policies" / "vulnerability-scan" / "constraint.yaml"
COVERAGE_FILE = ROOT / "policies" / "code-coverage" / "constraint.yaml"
IMAGE = re.compile(r"ghcr\.io/u-ways/[a-z0-9-]+:[0-9a-f]{40}")
REPOSITORY = re.compile(r"ghcr\.io/u-ways/[a-z0-9-]+")
SHA = re.compile(r"[0-9a-f]{40}")


def image_key(image: str) -> str:
    """A port of the vulnerability-scan policy's image_key(): the reference without its digest,
    then without a trailing :tag (regex.replace(split(image, "@")[0], ":[^:/]+$", ""))."""
    return re.sub(r":[^:/]+$", "", image.split("@", 1)[0])


def scan_key(image: str) -> str:
    """The key the scan data is written under: a port of the policy's without_digest(), the exact
    reference of the scanned release, which the policy looks up before the repository key."""
    return image.split("@", 1)[0]


def counts(document: Mapping[str, Any]) -> tuple[int, int]:
    """(critical, high) from a findings/v1 document, by the counting rule above."""
    if document.get("schema") != FINDINGS_SCHEMA:
        raise CheckFailed(f"the scan document is not {FINDINGS_SCHEMA}")
    critical = high = 0
    for finding in document.get("findings", []) or []:
        if finding.get("excluded"):
            continue
        severity = str(finding.get("severity", "")).upper()
        if severity == "CRITICAL":
            critical += 1
        elif severity == "HIGH" and finding.get("fixable"):
            high += 1
    return critical, high


def unfixed_highs(document: Mapping[str, Any]) -> int:
    """The non-excluded high findings without a fix, which the counting rule leaves out."""
    return sum(
        1 for f in document.get("findings", []) or []
        if not f.get("excluded") and str(f.get("severity", "")).upper() == "HIGH" and not f.get("fixable")
    )


def note(url: str, unfixed: int) -> str:
    """The comment above a scan entry: where the counts come from and how they were counted."""
    return (f"Scan results of this tag only, from {url or 'its CI run'}:\n"
            f"every critical finding, and the high findings that have a fix ({unfixed} unfixed not counted).")


def coverage(document: Mapping[str, Any]) -> float:
    """totals.percent_covered rounded down to one decimal."""
    value = (document.get("totals") or {}).get("percent_covered")
    if not isinstance(value, int | float) or isinstance(value, bool) or not 0 <= value <= 100:
        raise CheckFailed("coverage.json has no totals.percent_covered between 0 and 100")
    return math.floor(float(value) * 10) / 10


def validate(image: str, sha: str, critical: int, high: int, percent: float) -> None:
    if not IMAGE.fullmatch(image):
        raise UsageError(f"image {image!r} is not ghcr.io/u-ways/<app>:<40-hex sha>")
    if not SHA.fullmatch(sha) or not image.endswith(":" + sha):
        raise UsageError(f"commit {sha!r} is not the image's 40-hex tag")
    if not REPOSITORY.fullmatch(image_key(image)):
        raise UsageError(f"the policy key of {image} would be {image_key(image)!r}, not a ghcr.io/u-ways repository")
    for name, value in (("critical", critical), ("high", high)):
        if not isinstance(value, int) or value < 0:
            raise UsageError(f"{name} count {value!r} is not a non-negative integer")
    if not 0 <= percent <= 100:
        raise UsageError(f"coverage {percent} is not a percentage")


def edit_files(
    image: str, sha: str, critical: int, high: int, percent: float,
    runner: Callable[..., caplib.Result] = caplib.run,
    cve_file: pathlib.Path = CVE_FILE, coverage_file: pathlib.Path = COVERAGE_FILE,
    comment: str = "",
) -> list[str]:
    """Set the scan counts under the image's exact key (updated in place, with the comment above
    it) and add the coverage under the commit; values reach yq through the environment, never the
    expression."""
    validate(image, sha, critical, high, percent)
    env = dict(os.environ, KEY=scan_key(image), SHA=sha, CRITICAL=str(critical), HIGH=str(high), COVERAGE=str(percent),
               NOTE=comment)
    entry = ".spec.parameters.vulnerabilityData[strenv(KEY)]"
    edits = [
        (cve_file, f'{entry} = {{"critical": (strenv(CRITICAL) | tonumber), "high": (strenv(HIGH) | tonumber)}} '
                   f'| ({entry} | key) style="double" | ({entry} | key) head_comment = strenv(NOTE)'),
        # A quoted key: a commit made only of digits and one "e" would otherwise read back as a number.
        (coverage_file, '.spec.parameters.coverageData[strenv(SHA)] = (strenv(COVERAGE) | tonumber) '
                        '| (.spec.parameters.coverageData[strenv(SHA)] | key) style="double"'),
    ]
    for path, expr in edits:
        result = runner(["yq", "-i", expr, str(path)], env=env, timeout=60)
        if not result.ok:
            raise CheckFailed(f"yq could not edit {caplib.rel(path)}: {result.why()}")
    return [caplib.rel(cve_file), caplib.rel(coverage_file)]


# --- reading the release's CI artefacts ----------------------------------------------------------


def recent_ci_runs(repository: str, read: Callable[[str], Any]) -> list[dict[str, Any]]:
    return list(read(f"repos/{repository}/actions/workflows/CI.yml/runs?per_page=20").get("workflow_runs", []))


def ci_runs_for_sha(repository: str, sha: str, read: Callable[[str], Any]) -> list[dict[str, Any]]:
    endpoint = f"repos/{repository}/actions/workflows/CI.yml/runs"
    by_sha = read(f"{endpoint}?head_sha={sha}&per_page=5").get("workflow_runs", [])
    matches = [run for run in by_sha if run.get("head_sha") == sha]
    if matches:
        return matches
    # A publish can appear in recent runs before GitHub indexes it for a filtered query.
    return [run for run in recent_ci_runs(repository, read) if run.get("head_sha") == sha]


def ci_run(repository: str, sha: str, runner: Callable[..., caplib.Result] = caplib.run) -> dict[str, Any]:
    def read(path: str) -> Any:
        result = runner(["gh", "api", path], timeout=60, env=caplib.gh_env())
        if not result.ok:
            raise CheckFailed(result.why())
        return json.loads(result.stdout)

    runs = [r for r in ci_runs_for_sha(repository, sha, read) if r.get("conclusion") == "success"]
    if not runs:
        raise CheckFailed(f"no successful CI.yml run of {repository} for {sha[:12]}")
    return dict(runs[0])


def artefact(repository: str, run_id: int, name: str, runner: Callable[..., caplib.Result] = caplib.run) -> bytes:
    """The bytes of one artefact of a run (an unzipped upload, as the security workflow makes them)."""
    listing = runner(["gh", "api", f"repos/{repository}/actions/runs/{run_id}/artifacts?per_page=100"], timeout=60,
                     env=caplib.gh_env())
    if not listing.ok:
        raise CheckFailed(listing.why())
    found = [a for a in json.loads(listing.stdout).get("artifacts", []) if a.get("name") == name and not a.get("expired")]
    if not found:
        raise CheckFailed(f"run {run_id} has no artefact {name}")
    with tempfile.TemporaryDirectory(prefix="capstone-artefact-") as tmp:
        target = pathlib.Path(tmp, "artefact")
        got = runner(["bash", "-c", 'gh api "$1" >"$2"', "-", f"repos/{repository}/actions/artifacts/{found[0]['id']}/zip",
                      str(target)], timeout=300, env=caplib.gh_env())
        if not got.ok:
            raise CheckFailed(f"cannot download {name}: {got.why()}")
        return target.read_bytes()


def unpack(data: bytes, member: str) -> bytes:
    """The artefact itself, or one member of it when it was uploaded as a zip archive."""
    if not data.startswith(b"PK"):
        return data
    import io
    import zipfile

    with zipfile.ZipFile(io.BytesIO(data)) as archive:
        names = [n for n in archive.namelist() if n.endswith(member)]
        if not names:
            raise CheckFailed(f"the archive has no {member}")
        return archive.read(names[0])


def release_data(
    repository: str, sha: str, runner: Callable[..., caplib.Result] = caplib.run
) -> tuple[int, int, int, float, str]:
    """(critical, fixable high, unfixed high, coverage, CI run URL) of a release's own CI run."""
    run = ci_run(repository, sha, runner)
    scan = json.loads(unpack(artefact(repository, run["id"], SCAN_ARTEFACT, runner), SCAN_ARTEFACT))
    cov = json.loads(unpack(artefact(repository, run["id"], COVERAGE_ARTEFACT, runner), "coverage.json"))
    critical, high = counts(scan)
    return critical, high, unfixed_highs(scan), coverage(cov), str(run.get("html_url", ""))


def record(image: str, sha: str, runner: Callable[..., caplib.Result] = caplib.run) -> str:
    """The whole of `just record-policy-data`: read, edit, publish, prove admission."""
    repository = image_key(image).removeprefix("ghcr.io/")
    critical, high, unfixed, percent, url = release_data(repository, sha, runner)
    log(f"    {image}: {critical} critical, {high} fixable high ({unfixed} unfixed not counted), coverage {percent}% ({url})")
    files = edit_files(image, sha, critical, high, percent, runner, comment=note(url, unfixed))
    applied = runner(["just", "apply-policies"], timeout=900)
    if not applied.ok:
        raise CheckFailed(f"just apply-policies failed: {applied.why()}")
    admitted = runner(["just", "verify-image-admission", image, sha], timeout=600)
    if not admitted.ok:
        raise CheckFailed(f"admission dry run denied {image}: {caplib.first_line(admitted.stdout + admitted.stderr)}")
    print(f"git add {' '.join(files)}")
    print(f'git commit -m "chore(policies): record the scan and coverage of {repository.split("/")[-1]} {sha[:12]}"')
    return (f"{critical} critical, {high} fixable high ({unfixed} unfixed not counted), coverage {percent}% under "
            f"{scan_key(image)}; admitted by a production dry run")


def main(args: Sequence[str]) -> int:
    if len(args) != 2:
        raise UsageError("usage: record-policy-data <image> <40-hex sha>")
    image, sha = args
    validate(image, sha, 0, 0, 0)
    if caplib.run_here():
        raise UsageError("record-policy-data edits the working tree, so it runs on the workstation, not where the platform lives")
    try:
        print(record(image, sha))
    except CheckFailed as exc:
        caplib.log(f"error: {exc}")
        return 1
    return 0


# --- the server side: verify-image-admission -----------------------------------------------------


def deployment(namespace: str, image: str, sha: str) -> dict[str, Any]:
    """A compliant parked Deployment: the workloadRef target shape the CVE, coverage and root
    policies still judge in production."""
    return {
        "apiVersion": "apps/v1",
        "kind": "Deployment",
        "metadata": {"name": "admission-check", "namespace": namespace, "annotations": {"commit-sha": sha}},
        "spec": {
            "replicas": 0,
            "selector": {"matchLabels": {"app": "admission-check"}},
            "template": {
                "metadata": {"labels": {"app": "admission-check"}, "annotations": {"commit-sha": sha}},
                "spec": {
                    "securityContext": {"runAsNonRoot": True, "runAsUser": 65534, "runAsGroup": 65534,
                                        "seccompProfile": {"type": "RuntimeDefault"}},
                    "containers": [{
                        "name": "app",
                        "image": image,
                        "securityContext": {"allowPrivilegeEscalation": False, "runAsNonRoot": True, "runAsUser": 65534,
                                            "capabilities": {"drop": ["ALL"]}},
                        "resources": {"requests": {"cpu": "50m", "memory": "64Mi"}, "limits": {"memory": "256Mi"}},
                    }],
                },
            },
        },
    }


def admission(image: str, sha: str, kube: Any) -> str:
    namespace = f"verify-capstone-{secrets.token_hex(3)}"
    manifest = {
        "apiVersion": "v1",
        "kind": "Namespace",
        "metadata": {"name": namespace, "labels": {"openchoreo.dev/environment": "production",
                                                     "oss-platform.dev/verify": "capstone"}},
    }
    created = kube.run("create", "-f", "-", input=json.dumps(manifest))
    if not created.ok:
        raise CheckFailed(f"cannot create {namespace}: {created.why()}")
    try:
        result = kube.run("apply", "--dry-run=server", "-f", "-", input=json.dumps(deployment(namespace, image, sha)))
        if not result.ok:
            raise CheckFailed(caplib.first_line(result.stderr) or result.why())
        return f"{image} admitted in {namespace} (labelled production) by a server dry run"
    finally:
        kube.run("delete", "namespace", namespace, "--wait=false")


def admission_main(args: Sequence[str]) -> int:
    import cluster

    if len(args) != 2:
        raise UsageError("usage: verify-image-admission <image> <40-hex sha>")
    image, sha = args
    validate(image, sha, 0, 0, 0)
    try:
        print(admission(image, sha, cluster.Kube(True)))
    except CheckFailed as exc:
        print(f"denied: {exc}")
        return 1
    return 0
