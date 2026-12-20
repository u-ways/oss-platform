"""ThunderID adapter (design D10 of add-team-tenancy), shaped by the spike 1.6 fixtures in
tests/team-tenancy/fixtures/idp/.

A client-credentials token for the System application (scope "system", resource ThunderID's own
/mcp resource server) is cached until 60 s before it expires and minted again on HTTP 401. The
client secret is read from its file each time a token is minted, so a rotated secret is used
without a restart. The System application accepts client_secret_post only. Lists page through
offset and limit (100). Errors: IdpUnavailable when ThunderID cannot be reached or answers 5xx
or an unexpected shape; IdpError (with the HTTP status and ThunderID's code) for a refusal.
"""

from __future__ import annotations

import json
import time
import urllib.error
import urllib.parse
import urllib.request
from collections.abc import Callable, Mapping
from dataclasses import dataclass, field
from typing import Any

from .config import IdpConfig

PAGE = 100


class IdpUnavailable(Exception):
    pass


class IdpError(Exception):
    def __init__(self, status: int, code: str, message: str) -> None:
        super().__init__(f"HTTP {status} {code}: {message}".strip())
        self.status = status
        self.code = code


@dataclass
class Group:
    id: str
    name: str
    description: str
    ou_id: str
    members: set[str] = field(default_factory=set)  # user ids only


class Idp:
    def __init__(self, cfg: IdpConfig, clock: Callable[[], float] = time.monotonic, secret: Callable[[], str] | None = None) -> None:
        """`secret` returns the client secret (scripts hold it in memory); by default it is read
        from cfg.client_secret_file at every mint."""
        self.cfg = cfg
        self.clock = clock
        self.secret = secret
        self._token: str | None = None
        self._expires = 0.0

    # --- transport -------------------------------------------------------------------------

    def _send(self, req: urllib.request.Request) -> tuple[int, Any]:
        try:
            with urllib.request.urlopen(req, timeout=self.cfg.timeout_seconds) as resp:
                raw = resp.read()
                status = resp.status
        except urllib.error.HTTPError as err:
            raw = err.read()
            status = err.code
            err.close()
        except (urllib.error.URLError, TimeoutError, OSError) as err:
            raise IdpUnavailable(f"{req.get_method()} {urllib.parse.urlsplit(req.full_url).path}: {getattr(err, 'reason', err)}") from None
        try:
            body = json.loads(raw) if raw and raw.strip() else None
        except ValueError:
            body = None
        return status, body

    def _mint(self) -> str:
        if self.secret is not None:
            secret = self.secret()
        else:
            try:
                with open(self.cfg.client_secret_file, encoding="utf-8") as f:
                    secret = f.read().strip()
            except OSError as err:
                raise IdpUnavailable(f"cannot read the client secret file: {err.strerror}") from None
        form = urllib.parse.urlencode(
            {
                "grant_type": "client_credentials",
                "client_id": self.cfg.client_id,
                "client_secret": secret,
                "scope": "system",
                "resource": self.cfg.token_resource,
            }
        ).encode()
        req = urllib.request.Request(
            self.cfg.base_url + "/oauth2/token",
            data=form,
            method="POST",
            headers={"Content-Type": "application/x-www-form-urlencoded", "Accept": "application/json"},
        )
        status, body = self._send(req)
        if status != 200 or not isinstance(body, dict) or not body.get("access_token"):
            error = body.get("error", "") if isinstance(body, dict) else ""
            raise IdpUnavailable(f"token request answered HTTP {status} {error}".strip())
        self._token = str(body["access_token"])
        self._expires = self.clock() + float(body.get("expires_in", 300))
        return self._token

    def token(self) -> str:
        if self._token is None or self.clock() >= self._expires - 60:
            return self._mint()
        return self._token

    def call(self, method: str, url_path: str, body: Mapping[str, Any] | None = None) -> tuple[int, Any]:
        for attempt in (1, 2):
            req = urllib.request.Request(
                self.cfg.base_url + url_path,
                data=json.dumps(body).encode() if body is not None else None,
                method=method,
                headers={"Authorization": f"Bearer {self.token()}", "Content-Type": "application/json", "Accept": "application/json"},
            )
            status, payload = self._send(req)
            if status == 401 and attempt == 1:
                self._token = None
                continue
            if status >= 500:
                raise IdpUnavailable(f"{method} {url_path} answered HTTP {status}")
            return status, payload
        raise IdpUnavailable(f"{method} {url_path}: still unauthorised after a new token")

    def _ok(self, method: str, url_path: str, body: Mapping[str, Any] | None = None, accept: tuple[int, ...] = (200,)) -> Any:
        status, payload = self.call(method, url_path, body)
        if status in accept:
            return payload
        code = str(payload.get("code", "")) if isinstance(payload, dict) else ""
        message = ""
        if isinstance(payload, dict):
            detail = payload.get("description") or payload.get("message") or {}
            message = str(detail.get("defaultValue", "")) if isinstance(detail, dict) else str(detail)
        raise IdpError(status, code, message or f"{method} {url_path}")

    def _pages(self, url_path: str, key: str) -> list[dict[str, Any]]:
        items: list[dict[str, Any]] = []
        seen: set[str] = set()
        expected: int | None = None
        offset = 0
        sep = "&" if "?" in url_path else "?"
        while True:
            page = self._ok("GET", f"{url_path}{sep}offset={offset}&limit={PAGE}")
            if not isinstance(page, dict) or not isinstance(page.get(key), list):
                raise IdpUnavailable(f"GET {url_path}: unexpected answer without {key}")
            chunk = page[key]
            total = page.get("totalResults")
            if (
                type(total) is not int or (expected is not None and total != expected)
                or page.get("count", len(chunk)) != len(chunk) or page.get("startIndex", offset + 1) != offset + 1
                or offset + len(chunk) > total or (not chunk and offset < total)
            ):
                raise IdpUnavailable(f"GET {url_path}: incomplete or inconsistent page")
            expected = total
            for entry in chunk:
                uid = entry.get("id") if isinstance(entry, dict) else None
                if not isinstance(uid, str) or not uid or uid in seen:
                    raise IdpUnavailable(f"GET {url_path}: invalid or repeated identity")
                seen.add(uid)
            items.extend(chunk)
            offset += len(chunk)
            if offset == total:
                return items

    # --- groups ----------------------------------------------------------------------------

    def list_groups(self) -> list[Group]:
        raw = self._pages(f"/groups/tree/{urllib.parse.quote(self.cfg.ou_path)}", "groups")
        return [Group(str(g["id"]), str(g["name"]), str(g.get("description") or ""), str(g.get("ouId", ""))) for g in raw]

    def group_members(self, group_id: str) -> list[dict[str, Any]]:
        """All member kinds. A removal check also needs to see nested groups."""
        return self._pages(f"/groups/{urllib.parse.quote(group_id, safe='')}/members", "members")

    def member_ids(self, group_id: str) -> set[str]:
        return {str(m["id"]) for m in self.group_members(group_id) if m.get("type") == "user"}

    def create_group(self, name: str, description: str) -> Group:
        g = self._ok("POST", f"/groups/tree/{urllib.parse.quote(self.cfg.ou_path)}", {"name": name, "description": description}, (201, 200))
        return Group(str(g["id"]), str(g["name"]), str(g.get("description") or ""), str(g.get("ouId", "")))

    def update_group(self, group: Group, description: str) -> None:
        self._ok("PUT", f"/groups/{urllib.parse.quote(group.id)}", {"name": group.name, "ouId": group.ou_id, "description": description})

    def delete_group(self, group_id: str) -> None:
        self._ok("DELETE", f"/groups/{urllib.parse.quote(group_id)}", accept=(204, 200, 404))

    def add_members(self, group_id: str, user_ids: list[str]) -> None:
        if user_ids:
            body = {"members": [{"id": u, "type": "user"} for u in user_ids]}
            self._ok("POST", f"/groups/{urllib.parse.quote(group_id)}/members/add", body)

    def remove_members(self, group_id: str, user_ids: list[str]) -> None:
        if user_ids:
            body = {"members": [{"id": u, "type": "user"} for u in user_ids]}
            self._ok("POST", f"/groups/{urllib.parse.quote(group_id)}/members/remove", body)

    # --- users -----------------------------------------------------------------------------

    def find_user(self, username: str) -> str | None:
        flt = urllib.parse.quote(f'username eq "{username}"')
        page = self._ok("GET", f"/users?filter={flt}")
        users = page.get("users") if isinstance(page, dict) else None
        if not isinstance(users, list):
            raise IdpUnavailable("GET /users: unexpected answer without users")
        for user in users:
            if (user.get("attributes") or {}).get("username") == username:
                return str(user["id"])
        return None

    def create_user(self, user_type: str, attributes: Mapping[str, str]) -> str:
        body = {"type": user_type, "attributes": dict(attributes)}
        u = self._ok("POST", f"/users/tree/{urllib.parse.quote(self.cfg.ou_path)}", body, (201, 200))
        return str(u["id"])
