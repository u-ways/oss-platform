"""The anonymous GHCR pull check against recorded statuses (spike 1.4)."""

import httpx

from osp.ghcr import HttpGhcr, settings_url


def transport(token_status: int, manifest_status: int) -> httpx.MockTransport:
    def handle(request: httpx.Request) -> httpx.Response:
        if request.url.path == "/token":
            assert request.url.params["scope"] == "repository:u-ways/orders-api:pull"
            body = {"token": "anonymous-registry-token"} if token_status == 200 else {"errors": [{"code": "DENIED"}]}
            return httpx.Response(token_status, json=body)
        assert request.method == "HEAD" and request.headers["Authorization"] == "Bearer anonymous-registry-token"
        assert "application/vnd.oci.image.index.v1+json" in request.headers["Accept"]
        return httpx.Response(manifest_status)

    return httpx.MockTransport(handle)


def test_public_package_is_pullable() -> None:
    assert HttpGhcr(transport(200, 200)).pull_check("u-ways", "orders-api", "a" * 40).pullable


def test_private_package_is_denied() -> None:
    check = HttpGhcr(transport(403, 200)).pull_check("u-ways", "orders-api", "a" * 40)
    assert not check.pullable and "403" in check.detail


def test_missing_tag() -> None:
    check = HttpGhcr(transport(200, 404)).pull_check("u-ways", "orders-api", "a" * 40)
    assert not check.pullable and "404" in check.detail


def test_unreachable_registry() -> None:
    def refuse(request: httpx.Request) -> httpx.Response:
        raise httpx.ConnectError("offline", request=request)

    check = HttpGhcr(httpx.MockTransport(refuse)).pull_check("u-ways", "orders-api", "x")
    assert not check.pullable and "cannot reach" in check.detail
    assert (
        settings_url("u-ways", "orders-api") == "https://github.com/users/u-ways/packages/container/orders-api/settings"
    )
