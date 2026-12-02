"""The anonymous GHCR pull check: an anonymous token, then a manifest HEAD (design D8 step 8)."""

from dataclasses import dataclass
from typing import Protocol

import httpx

REGISTRY = "https://ghcr.io"
MANIFEST_TYPES = ", ".join(
    [
        "application/vnd.oci.image.index.v1+json",
        "application/vnd.oci.image.manifest.v1+json",
        "application/vnd.docker.distribution.manifest.list.v2+json",
        "application/vnd.docker.distribution.manifest.v2+json",
    ]
)


@dataclass(frozen=True)
class PullCheck:
    pullable: bool
    detail: str


class Ghcr(Protocol):
    def pull_check(self, owner: str, name: str, tag: str) -> PullCheck: ...


def settings_url(owner: str, name: str) -> str:
    return f"https://github.com/users/{owner}/packages/container/{name}/settings"


class HttpGhcr:
    def __init__(self, transport: httpx.BaseTransport | None = None, timeout: float = 10.0) -> None:
        self.client = httpx.Client(base_url=REGISTRY, transport=transport, timeout=timeout)

    def pull_check(self, owner: str, name: str, tag: str) -> PullCheck:
        repository = f"{owner}/{name}".lower()
        try:
            token = self.client.get("/token", params={"scope": f"repository:{repository}:pull"})
            if token.status_code != 200:
                return PullCheck(False, f"anonymous token request answered {token.status_code}")
            bearer = str(token.json().get("token", ""))
            head = self.client.head(
                f"/v2/{repository}/manifests/{tag}",
                headers={"Authorization": f"Bearer {bearer}", "Accept": MANIFEST_TYPES},
            )
        except (httpx.HTTPError, ValueError) as exc:
            return PullCheck(False, f"cannot reach ghcr.io: {exc}")
        if head.status_code != 200:
            return PullCheck(False, f"manifest {tag} answered {head.status_code}")
        return PullCheck(True, "anonymous pull allowed")
