#!/usr/bin/env python3
"""Generated platform credentials of the OpenChoreo core (design D6 of add-openchoreo-core).

Secret oss-platform-system/openchoreo-credentials is the one source of every password, client
secret and token of the layer; every Secret a component reads is derived from it, as
platform/openchoreo/credentials/credentials.json maps them.

Usage: credentials.py ensure | get <key> | show [--all] | check
  ensure   create the namespaces when missing, generate only the source keys that are
           missing, and apply the source and every derived Secret with server-side apply
           (base64 data, never stringData), so an unchanged re-run is a no-op. Refuses a
           stored value that platform/openchoreo/published-defaults.txt lists.
  get      print one source value on stdout, for capture into a variable or a 0600 file
  show     print the console and ThunderID console logins; --all adds every user
  check    exit 1, naming the problem, unless the source has every key, every derived Secret
           equals its source, no value is a published default, and ThunderID never generated
           its own console password (no Secret thunder/thunder-admin-credentials)
Environment: OSS_OPENCHOREO_DIR overrides platform/openchoreo (tests only). kubectl must
  point at the platform cluster (the shell entry points source scripts/lib/kube.sh).
Values reach kubectl only on standard input and never appear in arguments or in the output
of `ensure`. Exit codes: 0 success; 1 an error, named on stderr without any value.
Python 3 standard library only.
"""

import base64
import json
import os
import re
import secrets
import string
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
OC_DIR = Path(os.environ.get("OSS_OPENCHOREO_DIR", ROOT / "platform" / "openchoreo"))
MANAGED_BY = {"app.kubernetes.io/managed-by": "oss-platform"}
FIELD_MANAGER = "oss-platform"
ALPHABET = string.ascii_letters + string.digits + "-_"
LENGTH = 32


def die(message: str) -> None:
    print(f"error: {message}", file=sys.stderr)
    sys.exit(1)


def load_map() -> dict:
    with open(OC_DIR / "credentials" / "credentials.json", encoding="utf-8") as f:
        return json.load(f)


def derived_files(key: str, role: str, files: dict[str, str]) -> dict[str, str]:
    """Project an optional base64 file set only after its layer has resolved the target cell."""
    return {name: files[name] for name in load_map()["derivedFiles"][key][role]}


def published_values() -> tuple[set[str], set[str]]:
    """The listed secret values, and the listed setting values (name=value)."""
    values: set[str] = set()
    settings: set[str] = set()
    with open(OC_DIR / "published-defaults.txt", encoding="utf-8") as f:
        for raw in f:
            line = raw.split("#", 1)[0].strip()
            if not line:
                continue
            kind, _, value = line.partition(" ")
            value = value.strip()
            if kind == "secret":
                values.add(value)
            elif kind == "opensearch-user":
                values.add(value.split(":", 1)[1])
            elif kind == "setting":
                settings.add(value.split("=", 1)[1])
    return values, settings


def strong(value: str) -> bool:
    return (
        len(value) >= LENGTH
        and any(c.isupper() for c in value)
        and any(c.islower() for c in value)
        and any(c.isdigit() for c in value)
        and any(c in "-_" for c in value)
        and all(c in ALPHABET for c in value)
    )


def generate() -> str:
    rng = secrets.SystemRandom()
    while True:
        value = "".join(rng.choice(ALPHABET) for _ in range(LENGTH))
        if strong(value):
            return value


def kubectl(*args: str, stdin: str | None = None, check: bool = True) -> subprocess.CompletedProcess:
    result = subprocess.run(
        ["kubectl", *args], input=stdin, capture_output=True, text=True, check=False
    )
    if check and result.returncode != 0:
        first = (result.stderr or result.stdout).strip().splitlines()
        die(f"kubectl {' '.join(args[:3])} failed: {first[0] if first else 'no output'}")
    return result


def read_secret(namespace: str, name: str) -> dict[str, str] | None:
    result = kubectl("-n", namespace, "get", "secret", name, "-o", "json", check=False)
    if result.returncode != 0:
        if "NotFound" in result.stderr or "not found" in result.stderr:
            return None
        first = result.stderr.strip().splitlines()
        die(f"cannot read Secret {namespace}/{name}: {first[0] if first else 'no output'}")
    data = json.loads(result.stdout).get("data") or {}
    return {k: base64.b64decode(v).decode() for k, v in data.items()}


def secret_manifest(namespace: str, name: str, data: dict[str, str], annotations: dict | None = None) -> dict:
    metadata: dict = {"name": name, "namespace": namespace, "labels": dict(MANAGED_BY)}
    if annotations:
        metadata["annotations"] = annotations
    return {
        "apiVersion": "v1",
        "kind": "Secret",
        "metadata": metadata,
        "type": "Opaque",
        "data": {k: base64.b64encode(v.encode()).decode() for k, v in sorted(data.items())},
    }


def ensure() -> None:
    cmap = load_map()
    source = cmap["source"]
    published, settings = published_values()

    stored = read_secret(source["namespace"], source["name"]) or {}
    for key, value in stored.items():
        if value in published or value in settings:
            die(f"Secret {source['namespace']}/{source['name']} key {key} holds a published default; delete the key and re-run")
    values = dict(stored)
    generated = []
    for key in source["keys"]:
        if key not in values:
            values[key] = generate()
            generated.append(key)

    namespaces = sorted({source["namespace"], *(d["namespace"] for d in cmap["derived"])})
    items: list[dict] = [
        {"apiVersion": "v1", "kind": "Namespace", "metadata": {"name": ns, "labels": dict(MANAGED_BY)}}
        for ns in namespaces
    ]
    items.append(secret_manifest(source["namespace"], source["name"], values))
    derived_from = f"{source['namespace']}/{source['name']}"
    for derived in cmap["derived"]:
        data = {target: values[key] for target, key in derived["data"].items()}
        data.update(derived.get("literals", {}))
        items.append(
            secret_manifest(
                derived["namespace"],
                derived["name"],
                data,
                {"oss-platform.dev/derived-from": derived_from},
            )
        )
    manifest = json.dumps({"apiVersion": "v1", "kind": "List", "items": items}, indent=2, sort_keys=True)
    kubectl("apply", "--server-side", f"--field-manager={FIELD_MANAGER}", "-f", "-", stdin=manifest + "\n")

    if generated:
        print(f"generated {len(generated)} key(s) in {derived_from}: {', '.join(generated)}")
    else:
        print(f"kept every key in {derived_from}")
    for derived in cmap["derived"]:
        print(f"applied {derived['namespace']}/{derived['name']}")


def source_values() -> dict[str, str]:
    source = load_map()["source"]
    values = read_secret(source["namespace"], source["name"])
    if values is None:
        die(f"Secret {source['namespace']}/{source['name']} does not exist; run `just install-openchoreo credentials`")
    return values


def get(key: str) -> None:
    values = source_values()
    if key not in values:
        die(f"no key {key} in the platform credentials")
    sys.stdout.write(values[key])


def show(show_all: bool) -> None:
    info = load_map()["show"]
    values = source_values()
    print(f"Console:          {info['consoleUrl']}")
    if show_all:
        for user, key in info["users"].items():
            print(f"  {user:<34} {values.get(key, '(missing)')}")
    else:
        print(f"  user:           {info['consoleUser']}")
        print(f"  password:       {values.get(info['consolePasswordKey'], '(missing)')}")
    print(f"ThunderID console: {info['thunderConsoleUrl']}")
    print(f"  user:           {info['thunderConsoleUser']}")
    print(f"  password:       {values.get(info['thunderConsolePasswordKey'], '(missing)')}")


def check() -> None:
    cmap = load_map()
    source = cmap["source"]
    published, settings = published_values()
    values = source_values()
    problems = [f"source key {key} is missing" for key in source["keys"] if key not in values]
    problems += [f"source key {k} holds a published default" for k, v in values.items() if v in published or v in settings]
    for derived in cmap["derived"]:
        where = f"{derived['namespace']}/{derived['name']}"
        stored = read_secret(derived["namespace"], derived["name"])
        if stored is None:
            problems.append(f"Secret {where} is missing")
            continue
        for target, key in derived["data"].items():
            if stored.get(target) != values.get(key):
                problems.append(f"{where} key {target} differs from source key {key}")
        for target, literal in derived.get("literals", {}).items():
            if stored.get(target) != literal:
                problems.append(f"{where} key {target} is not {literal}")
    if read_secret("thunder", "thunder-admin-credentials") is not None:
        problems.append("Secret thunder/thunder-admin-credentials exists: ThunderID generated its own console password")
    if problems:
        die("; ".join(problems))
    print(f"{len(source['keys'])} source keys, {len(cmap['derived'])} derived Secrets match")


def main(argv: list[str]) -> None:
    if not argv:
        die("usage: credentials.py ensure | get <key> | show [--all] | check")
    command, rest = argv[0], argv[1:]
    if command == "ensure" and not rest:
        ensure()
    elif command == "get" and len(rest) == 1 and re.fullmatch(r"[a-z0-9-]+", rest[0]):
        get(rest[0])
    elif command == "show" and rest in ([], ["--all"]):
        show(bool(rest))
    elif command == "check" and not rest:
        check()
    else:
        die("usage: credentials.py ensure | get <key> | show [--all] | check")


if __name__ == "__main__":
    main(sys.argv[1:])
