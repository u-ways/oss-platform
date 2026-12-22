"""Publish Backstage owner names. Run this file directly to seed the stock Group before the controller starts."""

from __future__ import annotations

import json
from collections.abc import Iterable
from typing import TYPE_CHECKING, Any

if TYPE_CHECKING:
    from .kube import Kube

NAMESPACE = "openchoreo-control-plane"
CONFIG_MAP = "portal-team-groups"
KEY = "org.yaml"
DEFAULT_OWNER = "openchoreo-users"


def render(names: Iterable[str] = ()) -> str:
    """One JSON object per YAML document. Only the stock Group carries descriptive metadata."""
    documents = []
    for name in [DEFAULT_OWNER, *sorted(set(names))]:
        metadata = {"name": name, "namespace": "default"}
        if name == DEFAULT_OWNER:
            metadata["title"] = "OpenChoreo Users"
            metadata["description"] = (
                "Default owner group for OpenChoreo catalog entities. This is a placeholder group for Backstage compatibility."
            )
        group = {"apiVersion": "backstage.io/v1alpha1", "kind": "Group", "metadata": metadata, "spec": {"type": "team", "children": []}}
        documents.append(json.dumps(group, separators=(",", ":")))
    return "\n---\n".join(documents) + "\n"


def sync(kube: Kube, namespaces: Iterable[dict[str, Any]], prefix: str, field_manager: str) -> bool:
    """Keep held and terminating teams until their managed namespaces disappear."""
    from .kube import path
    from .observe import is_managed

    names = (ns["metadata"]["name"] for ns in namespaces if is_managed(ns))
    content = render(name for name in names if name.startswith(prefix))
    target = path("ConfigMap", NAMESPACE, CONFIG_MAP)
    current = kube.get(target)
    if (current.get("data") or {}).get(KEY) == content:
        return False
    # A merge patch with a version precondition cannot create or overwrite a replaced ConfigMap.
    patch = {"metadata": {"resourceVersion": current["metadata"]["resourceVersion"]}, "data": {KEY: content}}
    kube.merge_patch(target, patch, field_manager)
    return True


if __name__ == "__main__":
    print(render(), end="")
