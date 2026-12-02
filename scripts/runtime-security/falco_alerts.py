#!/usr/bin/env python3
"""Falco alert reader (design D8 of add-runtime-security): a module and a CLI.

Falco's stdout is the platform's alert store: with ``json_output`` every alert is one JSON object
per line, between plain-text start-up lines and JSON rules-loading messages. This reads such log
lines, keeps the alerts (objects with ``rule``, ``priority``, ``time`` and ``output_fields``),
filters them and prints them oldest first, as tab-separated lines or as JSON. `just show-alerts`,
the live test, the verification and the demo all read alerts through this module.

Usage: kubectl logs … -c falco | falco_alerts.py [--namespace NS] [--rule RULE] [--pid PID]
                                               [--scope pods|all] [--format tsv|json]
  --scope pods (the default) keeps only alerts with Kubernetes metadata (a pod's namespace);
  all also keeps alerts from the k3d node and the host.
Output: tsv  one line per alert: time, priority, rule, <namespace>/<pod>, command line ("-" for
             a missing value; a control character shows as an escape such as \\x1b)
        json one JSON object per line: time, priority, rule, ns, pod, pid, proc, uid,
             container_id, cmdline, output
Exit codes: 0 (also when nothing matched); 2 bad usage.
Standard library only.
"""

from __future__ import annotations

import argparse
import json
import sys
from collections.abc import Iterable
from dataclasses import dataclass, field
from typing import Any

MISSING = "-"
SCOPES = ("pods", "all")
FORMATS = ("tsv", "json")


def _present(value: Any) -> bool:
    """True for a field value Falco could resolve (it writes null, or "<NA>" in text, otherwise)."""
    return value is not None and value != "" and value != "<NA>"


@dataclass(frozen=True)
class Alert:
    """One Falco alert, as Falco wrote it."""

    time: str
    priority: str
    rule: str
    fields: dict[str, Any] = field(default_factory=dict)
    output: str = ""
    tags: tuple[str, ...] = ()

    def get(self, name: str) -> Any:
        value = self.fields.get(name)
        return value if _present(value) else None

    @property
    def namespace(self) -> str | None:
        return self.get("k8s.ns.name")

    @property
    def pod(self) -> str | None:
        return self.get("k8s.pod.name")

    @property
    def pid(self) -> int | None:
        value = self.get("proc.pid")
        try:
            return int(value) if value is not None else None
        except (TypeError, ValueError):
            return None

    @property
    def uid(self) -> int | None:
        value = self.get("user.uid")
        try:
            return int(value) if value is not None else None
        except (TypeError, ValueError):
            return None

    @property
    def proc(self) -> str | None:
        return self.get("proc.name")

    @property
    def container_id(self) -> str | None:
        return self.get("container.id")

    @property
    def cmdline(self) -> str | None:
        return self.get("proc.cmdline")

    @property
    def has_k8s(self) -> bool:
        return self.namespace is not None

    def as_json(self) -> dict[str, Any]:
        return {
            "time": self.time,
            "priority": self.priority,
            "rule": self.rule,
            "ns": self.namespace,
            "pod": self.pod,
            "pid": self.pid,
            "proc": self.proc,
            "uid": self.uid,
            "container_id": self.container_id,
            "cmdline": self.cmdline,
            "output": self.output,
        }


def parse_line(line: str) -> Alert | None:
    """The alert on one log line, or None for anything else (text, rules-loading JSON, junk)."""
    text = line.strip()
    if not text.startswith("{"):
        return None
    try:
        obj = json.loads(text)
    except json.JSONDecodeError:
        return None
    if not isinstance(obj, dict):
        return None
    fields = obj.get("output_fields")
    if not all(isinstance(obj.get(key), str) for key in ("rule", "priority", "time")) or not isinstance(fields, dict):
        return None
    tags = obj.get("tags") if isinstance(obj.get("tags"), list) else []
    return Alert(
        time=obj["time"],
        priority=obj["priority"],
        rule=obj["rule"],
        fields=fields,
        output=obj.get("output", "") if isinstance(obj.get("output"), str) else "",
        tags=tuple(str(t) for t in tags),
    )


def parse_alerts(lines: Iterable[str]) -> list[Alert]:
    """Every alert in the lines, oldest first (Falco's RFC 3339 times sort as text; ties keep order)."""
    alerts = [a for a in (parse_line(line) for line in lines) if a is not None]
    return sorted(alerts, key=lambda a: a.time)


def filter_alerts(
    alerts: Iterable[Alert],
    namespace: str | None = None,
    rule: str | None = None,
    pid: int | None = None,
    scope: str = "pods",
) -> list[Alert]:
    """The alerts that match every given filter. Scope pods keeps only alerts with a namespace."""
    if scope not in SCOPES:
        raise ValueError(f"unknown scope {scope!r} (use {' or '.join(SCOPES)})")
    out = []
    for alert in alerts:
        if scope == "pods" and not alert.has_k8s:
            continue
        if namespace and alert.namespace != namespace:
            continue
        if rule and alert.rule != rule:
            continue
        if pid is not None and alert.pid != pid:
            continue
        out.append(alert)
    return out


def _escape(ch: str) -> str:
    code = ord(ch)
    return f"\\x{code:02x}" if code < 0x100 else f"\\u{code:04x}" if code < 0x10000 else f"\\U{code:08x}"


def printable(text: str) -> str:
    """The text with every character that is not printable, but a tab, shown as an escape (\\x1b,
    \\u202e, …). Alert fields such as the command line are chosen by whoever runs the process, so an
    escape or control sequence in them must never reach the operator's terminal as it is."""
    return "".join(ch if ch.isprintable() or ch == "\t" else _escape(ch) for ch in text)


def _cell(value: Any) -> str:
    if value is None:
        return MISSING
    return printable(" ".join(str(value).split())) or MISSING


def format_tsv(alert: Alert) -> str:
    """time, priority, rule, <namespace>/<pod>, command line; tabs and newlines folded to spaces, and
    every other character that is not printable escaped."""
    where = f"{_cell(alert.namespace)}/{_cell(alert.pod)}"
    return "\t".join([_cell(alert.time), _cell(alert.priority), _cell(alert.rule), where, _cell(alert.cmdline)])


def format_json(alert: Alert) -> str:
    return json.dumps(alert.as_json(), sort_keys=True)


def main(argv: list[str] | None = None, stdin: Iterable[str] | None = None, stdout: Any = None) -> int:
    parser = argparse.ArgumentParser(prog="falco_alerts.py", description="Print Falco alerts from log lines on stdin.")
    parser.add_argument("--namespace", default=None, help="only alerts from this namespace")
    parser.add_argument("--rule", default=None, help="only alerts of this rule")
    parser.add_argument("--pid", type=int, default=None, help="only alerts for this process ID")
    parser.add_argument("--scope", choices=SCOPES, default="pods", help="pods (default) or all")
    parser.add_argument("--format", choices=FORMATS, default="tsv", help="tsv (default) or json")
    args = parser.parse_args(argv)
    source = sys.stdin if stdin is None else stdin
    out = sys.stdout if stdout is None else stdout
    alerts = filter_alerts(parse_alerts(source), args.namespace or None, args.rule, args.pid, args.scope)
    render = format_tsv if args.format == "tsv" else format_json
    for alert in alerts:
        out.write(render(alert) + "\n")
    return 0


if __name__ == "__main__":
    sys.exit(main())
