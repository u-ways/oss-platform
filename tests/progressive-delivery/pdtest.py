"""Helpers for the progressive-delivery unit tests (standard library only).

YAML is read through the pinned yq (``yq -o=json``), because the standard library has no YAML
parser. ``ROOT`` is the repository, or ``OSS_PD_ROOT`` when a test points the suite at a copy.
"""

import json
import os
import pathlib
import subprocess
import sys

ROOT = pathlib.Path(os.environ.get("OSS_PD_ROOT") or pathlib.Path(__file__).resolve().parents[2])
PD_DIR = ROOT / "platform" / "progressive-delivery"
SCRIPTS = ROOT / "scripts" / "progressive-delivery"
FIXTURES = pathlib.Path(__file__).resolve().parent / "fixtures"

if str(SCRIPTS) not in sys.path:
    sys.path.insert(0, str(SCRIPTS))


def yaml_docs(path):
    """Every document of a YAML file, as Python objects."""
    out = subprocess.run(
        ["yq", "-o=json", "-I=0", ".", str(path)], check=True, capture_output=True, text=True
    ).stdout
    return [json.loads(line) for line in out.splitlines() if line.strip() and line.strip() != "null"]


def yaml_doc(path):
    docs = yaml_docs(path)
    if len(docs) != 1:
        raise AssertionError(f"{path}: {len(docs)} documents, want 1")
    return docs[0]
