"""osp: the oss-platform developer CLI. `version_text()` tells installs apart by their provenance (design D12)."""

import json
from importlib import metadata

DISTRIBUTION = "osp-cli"


def provenance(direct_url: str | None) -> str:
    """`git <ref> <12-hex commit>`, `editable` or `unknown`, from a PEP 610 direct_url.json document."""
    if not direct_url:
        return "unknown"
    try:
        data = json.loads(direct_url)
    except ValueError:
        return "unknown"
    if not isinstance(data, dict):
        return "unknown"
    vcs = data.get("vcs_info")
    if isinstance(vcs, dict) and vcs.get("vcs") == "git" and vcs.get("commit_id"):
        ref = vcs.get("requested_revision")
        commit = str(vcs["commit_id"])[:12]
        return f"git {ref} {commit}" if ref else f"git {commit}"
    directory = data.get("dir_info")
    if isinstance(directory, dict) and directory.get("editable"):
        return "editable"
    return "unknown"


def version_text() -> str:
    try:
        dist = metadata.distribution(DISTRIBUTION)
    except metadata.PackageNotFoundError:
        return "osp 0.0.0 (unknown)"
    return f"osp {dist.version} ({provenance(dist.read_text('direct_url.json'))})"
