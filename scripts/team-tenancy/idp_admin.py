#!/usr/bin/env python3
"""ThunderID operations of the team layer's recipes (add-team-tenancy), through the gateway URL
with the System client's secret held in memory.

Usage: idp_admin.py create-demo-users            (demo users as JSON on stdin: yq -o=json demo-users.yaml)
       idp_admin.py delete-managed-groups [team…] (default: every managed team-* group)
       idp_admin.py groups                         (managed groups and their members' usernames)

create-demo-users creates each user that does not exist (type openchoreo-user) with its password
from the Secret oss-platform-teams/team-demo-users, read with kubectl into memory, and prints
"created <user>" or "kept <user>", never a password. Exit codes: 0 success; 1 an error.
"""

from __future__ import annotations

import base64
import json
import sys

import ttlib
from teams_controller import GROUP_MARKER
from teams_controller.idp import IdpError, IdpUnavailable

DEMO_SECRET = "team-demo-users"


def create_demo_users() -> int:
    users = json.load(sys.stdin).get("users") or []
    secret = ttlib.kget("secret", DEMO_SECRET, ttlib.NS)
    if not secret:
        print(f"error: Secret {ttlib.NS}/{DEMO_SECRET} does not exist", file=sys.stderr)
        return 1
    data = secret.get("data") or {}
    idp = ttlib.idp_client()
    for user in users:
        username = user["username"]
        if idp.find_user(username):
            print(f"kept {username}")
            continue
        key = user["secretKey"]
        if key not in data:
            print(f"error: Secret {ttlib.NS}/{DEMO_SECRET} has no key {key}", file=sys.stderr)
            return 1
        attributes = {
            "username": username,
            "email": username,
            "given_name": user["givenName"],
            "family_name": user["familyName"],
            "password": base64.b64decode(data[key]).decode(),
        }
        idp.create_user("openchoreo-user", attributes)
        print(f"created {username}")
    return 0


def delete_managed_groups(teams: list[str]) -> int:
    idp = ttlib.idp_client()
    for group in idp.list_groups():
        if not (group.name.startswith("team-") and group.description.startswith(GROUP_MARKER)):
            continue
        if teams and group.name[len("team-") :] not in teams:
            continue
        idp.delete_group(group.id)
        print(f"deleted group {group.name}")
    return 0


def groups() -> int:
    idp = ttlib.idp_client()
    names: dict[str, str] = {}
    for group in idp.list_groups():
        if not (group.name.startswith("team-") and group.description.startswith(GROUP_MARKER)):
            continue
        members = []
        for uid in sorted(idp.member_ids(group.id)):
            if uid not in names:
                status, body = idp.call("GET", f"/users/{uid}")
                names[uid] = (body.get("attributes") or {}).get("username", uid) if status == 200 and isinstance(body, dict) else uid
            members.append(names[uid])
        print(f"{group.name}\t{','.join(sorted(members))}")
    return 0


def main(argv: list[str]) -> int:
    try:
        if argv == ["create-demo-users"]:
            return create_demo_users()
        if argv[:1] == ["delete-managed-groups"]:
            return delete_managed_groups(argv[1:])
        if argv == ["groups"]:
            return groups()
    except (IdpError, IdpUnavailable, ttlib.Fail) as err:
        print(f"error: {err}", file=sys.stderr)
        return 1
    print(__doc__.split("\n\n")[1], file=sys.stderr)
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
