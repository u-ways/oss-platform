"""The layer registry, verify/layers.toml (add-capstone-demo design D1, D2 and D6).

Each layer names where it runs, the command that runs it, how it reports (`rows`: v1 rows in
VERIFY_ROWS; `exit`: the exit status only), the check ids it must report, the ids that may report
SKIP or MANUAL, the throwaway objects it may leave behind, its timeout and the grace period its
clean-up gets after SIGTERM. Any problem is a
UsageError, so `just verify` exits 2 before running anything.
"""

from __future__ import annotations

import dataclasses
import pathlib
import re
from collections.abc import Sequence
from typing import Any

from caplib import VERIFY_DIR, UsageError, load_toml, rel

MODES = ("verify", "proof")
HOSTS = ("server", "workstation", "any")
KINDS = ("rows", "exit")
SELECTOR_KINDS = ("namespace", "namespace-prefix", "namespace-label", "recipe")
ID = re.compile(r"[a-z][a-z0-9]*(-[a-z0-9]+)*")
CHECK = re.compile(r"[a-z0-9][a-z0-9:._/-]*")
LAYER_CHECK = "(layer)"
DEFAULT_GRACE = 20  # seconds between SIGTERM and SIGKILL when a layer does not set `grace`


@dataclasses.dataclass(frozen=True)
class Selector:
    kind: str
    value: str

    def __str__(self) -> str:
        return f"{self.kind}:{self.value}"


@dataclasses.dataclass(frozen=True)
class Layer:
    id: str
    title: str
    mode: str
    host: str
    command: tuple[str, ...]
    kind: str
    checks: tuple[str, ...]
    may_skip: tuple[str, ...]
    manual: tuple[str, ...]
    residue: tuple[Selector, ...]
    platform: bool
    timeout: int
    grace: int = DEFAULT_GRACE

    def full(self, check: str) -> str:
        return f"{self.id}.{check}"

    @property
    def declared(self) -> tuple[str, ...]:
        if self.kind == "exit":
            return (self.full(LAYER_CHECK),) + tuple(self.full(c) for c in self.checks)
        return tuple(self.full(c) for c in self.checks)


@dataclasses.dataclass(frozen=True)
class Registry:
    layers: tuple[Layer, ...]

    @property
    def ids(self) -> list[str]:
        return [layer.id for layer in self.layers]

    def get(self, layer_id: str) -> Layer:
        for layer in self.layers:
            if layer.id == layer_id:
                return layer
        raise KeyError(layer_id)

    def select(self, ids: Sequence[str], mode: str = "verify") -> list[Layer]:
        """The layers named (in registry order), or every layer of the mode; unknown ids exit 2."""
        of_mode = [layer for layer in self.layers if layer.mode == mode]
        if not ids:
            return of_mode
        known = {layer.id for layer in of_mode}
        unknown = [i for i in ids if i not in known]
        if unknown:
            raise UsageError(
                f"unknown {mode} layer(s): {', '.join(unknown)}; valid ids: {', '.join(layer.id for layer in of_mode)}"
            )
        wanted = set(ids)
        return [layer for layer in of_mode if layer.id in wanted]

    def all_checks(self) -> set[str]:
        """Every declared check id, `<layer>.<check>`, plus each exit layer's `(layer)` row."""
        return {check for layer in self.layers for check in layer.declared}

    def owner_of(self, check: str) -> Layer | None:
        """The layer whose id prefixes the check id (longest match)."""
        best: Layer | None = None
        for layer in self.layers:
            if check.startswith(layer.id + ".") and (best is None or len(layer.id) > len(best.id)):
                best = layer
        return best


def parse_selector(text: str, where: str) -> Selector:
    kind, sep, value = str(text).partition(":")
    if not sep or kind not in SELECTOR_KINDS or not value:
        raise UsageError(f"{where}: unknown residue selector {text!r} (one of {', '.join(k + ':…' for k in SELECTOR_KINDS)})")
    if kind == "namespace-label" and "=" not in value:
        raise UsageError(f"{where}: namespace-label selector {text!r} needs key=value")
    return Selector(kind, value)


def _strings(value: Any, where: str, key: str) -> tuple[str, ...]:
    if value is None:
        return ()
    if not isinstance(value, list) or not all(isinstance(v, str) for v in value):
        raise UsageError(f"{where}: {key} must be a list of strings")
    return tuple(value)


def parse(data: dict[str, Any], source: str = "verify/layers.toml") -> Registry:
    entries = data.get("layer")
    if not isinstance(entries, list) or not entries:
        raise UsageError(f"{source}: no [[layer]] tables")
    layers: list[Layer] = []
    seen: set[str] = set()
    for index, entry in enumerate(entries, 1):
        where = f"{source}: layer {index}"
        if not isinstance(entry, dict):
            raise UsageError(f"{where}: not a table")
        layer_id = entry.get("id")
        if not isinstance(layer_id, str) or not ID.fullmatch(layer_id):
            raise UsageError(f"{where}: id {layer_id!r} is not a lower-case kebab-case name")
        where = f"{source}: layer {layer_id}"
        if layer_id in seen:
            raise UsageError(f"{where}: duplicate id")
        seen.add(layer_id)
        unknown_keys = set(entry) - {
            "id", "title", "mode", "host", "command", "kind", "checks", "may_skip", "manual", "residue", "platform", "timeout",
            "grace",
        }
        if unknown_keys:
            raise UsageError(f"{where}: unknown key(s) {', '.join(sorted(unknown_keys))}")
        mode, host, kind = entry.get("mode"), entry.get("host"), entry.get("kind")
        if mode not in MODES:
            raise UsageError(f"{where}: unknown mode {mode!r} (one of {', '.join(MODES)})")
        if host not in HOSTS:
            raise UsageError(f"{where}: unknown host {host!r} (one of {', '.join(HOSTS)})")
        if kind not in KINDS:
            raise UsageError(f"{where}: unknown kind {kind!r} (one of {', '.join(KINDS)})")
        command = _strings(entry.get("command"), where, "command")
        if not command:
            raise UsageError(f"{where}: command must be a non-empty list of strings")
        checks = _strings(entry.get("checks"), where, "checks")
        may_skip = _strings(entry.get("may_skip"), where, "may_skip")
        manual = _strings(entry.get("manual"), where, "manual")
        for name in checks:
            if not CHECK.fullmatch(name):
                raise UsageError(f"{where}: check id {name!r} has characters outside [a-z0-9:._/-]")
        if len(set(checks)) != len(checks):
            raise UsageError(f"{where}: a check id is declared twice")
        for key, names in (("may_skip", may_skip), ("manual", manual)):
            stray = [n for n in names if n not in checks]
            if stray:
                raise UsageError(f"{where}: {key} names undeclared check(s) {', '.join(stray)}")
        residue = tuple(parse_selector(s, where) for s in _strings(entry.get("residue"), where, "residue"))
        timeout = entry.get("timeout")
        if not isinstance(timeout, int) or isinstance(timeout, bool) or timeout <= 0:
            raise UsageError(f"{where}: timeout must be a positive number of seconds")
        grace = entry.get("grace", DEFAULT_GRACE)
        if not isinstance(grace, int) or isinstance(grace, bool) or grace <= 0:
            raise UsageError(f"{where}: grace must be a positive number of seconds")
        platform = entry.get("platform", False)
        if not isinstance(platform, bool):
            raise UsageError(f"{where}: platform must be true or false")
        layers.append(
            Layer(
                id=layer_id,
                title=str(entry.get("title") or layer_id),
                mode=str(mode),
                host=str(host),
                command=command,
                kind=str(kind),
                checks=checks,
                may_skip=may_skip,
                manual=manual,
                residue=residue,
                platform=platform,
                timeout=timeout,
                grace=grace,
            )
        )
    return Registry(tuple(layers))


def load(path: pathlib.Path | None = None) -> Registry:
    path = path or VERIFY_DIR / "layers.toml"
    return parse(load_toml(path), rel(path))
