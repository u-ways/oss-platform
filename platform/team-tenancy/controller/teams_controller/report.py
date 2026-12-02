"""Reporting (design "One pass" step 7 of add-team-tenancy): the key=value action log, the status
ConfigMap document, Kubernetes Events, Prometheus metrics, and the /healthz and /metrics server.
"""

from __future__ import annotations

import re
import threading
import time
from collections.abc import Callable, Mapping
from datetime import UTC, datetime
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from typing import Any, TextIO

from .plan import Plan

SAFE = re.compile(r"^[A-Za-z0-9._:/@%+,-]*$")


def utc_now() -> str:
    return datetime.now(UTC).strftime("%Y-%m-%dT%H:%M:%SZ")


def quote(value: object) -> str:
    text = str(value)
    if text and SAFE.fullmatch(text):
        return text
    return '"' + text.replace("\\", "\\\\").replace('"', '\\"').replace("\n", "\\n") + '"'


def log_line(fields: Mapping[str, object]) -> str:
    """One action as space-separated key=value pairs; values with spaces or quotes are quoted."""
    return " ".join(f"{k}={quote(v)}" for k, v in fields.items() if v is not None and v != "")


def parse_log_line(line: str) -> dict[str, str]:
    """The inverse of log_line (used by tests and verify-teams); raise ValueError on bad input."""
    out: dict[str, str] = {}
    i = 0
    while i < len(line):
        if line[i] == " ":
            i += 1
            continue
        eq = line.find("=", i)
        if eq <= i or not re.fullmatch(r"[A-Za-z][A-Za-z0-9]*", line[i:eq]):
            raise ValueError(f"not a key=value pair at {line[i : i + 20]!r}")
        key = line[i:eq]
        i = eq + 1
        if i < len(line) and line[i] == '"':
            i += 1
            buf = []
            while i < len(line) and line[i] != '"':
                if line[i] == "\\" and i + 1 < len(line):
                    nxt = line[i + 1]
                    buf.append("\n" if nxt == "n" else nxt)
                    i += 2
                    continue
                buf.append(line[i])
                i += 1
            if i >= len(line):
                raise ValueError("unterminated quoted value")
            i += 1
            out[key] = "".join(buf)
        else:
            end = line.find(" ", i)
            end = len(line) if end < 0 else end
            out[key] = line[i:end]
            i = end
    return out


class ActionLog:
    def __init__(self, stream: TextIO, now: Callable[[], str] = utc_now) -> None:
        self.stream = stream
        self.now = now
        self.lock = threading.Lock()

    def write(self, action: str, **fields: object) -> None:
        line = log_line({"ts": self.now(), "action": action, **fields})
        with self.lock:
            self.stream.write(line + "\n")
            self.stream.flush()


def status_document(plan: Plan, outcome: str, finished_at: str, duration_ms: int, errors: Mapping[str, list[str]]) -> dict[str, Any]:
    """The teams-status document (design "Status"); it records no git revision."""
    teams: dict[str, Any] = {}
    for name, team in sorted(plan.teams.items()):
        entry: dict[str, Any] = {
            "state": f"{team.state}: {team.reason}" if team.reason and team.state in ("held", "deferred", "blocked") else team.state,
            "namespace": team.namespace,
            "projects": team.projects,
            "cells": team.cells,
            "missingMembers": team.missing_members,
            "errors": team.errors + list(errors.get(name, [])),
        }
        teams[name] = entry
    removals = plan.removals
    return {
        "pass": {"finishedAt": finished_at, "durationMs": duration_ms, "outcome": outcome},
        "source": {"hash": plan.hash, "teams": plan.desired},
        "idp": plan.idp,
        "teams": teams,
        "removals": {
            "removed": removals.removed,
            "deferred": [{"team": t, "reason": r} for t, r in removals.deferred],
            "held": [{"team": t, "components": c} for t, c in removals.held],
            "blocked": removals.blocked,
        },
        "stop": {"reason": plan.stop, "detail": plan.detail} if plan.stop else None,
    }


class Metrics:
    """A tiny Prometheus text-format registry: counters with labels and plain gauges."""

    COUNTERS = {
        "teams_passes_total": ("Reconcile passes by outcome.", ("outcome",)),
        "teams_actions_total": ("Actions applied, by object kind and action.", ("kind", "action")),
        "teams_errors_total": ("Errors, by target (kubernetes, idp, source).", ("target",)),
    }
    GAUGES = {
        "teams_desired": "Teams in the published snapshot.",
        "teams_managed": "Teams with a managed namespace.",
        "teams_removals_deferred": "Team removals deferred in the last pass.",
        "teams_removals_held": "Team removals held because the team still has Components.",
        "teams_removals_blocked": "Team removals blocked until a mass removal is approved.",
        "teams_idp_up": "1 when ThunderID answered in the last pass.",
        "teams_last_pass_finished_timestamp_seconds": "Unix time the last pass finished.",
    }

    def __init__(self) -> None:
        self.lock = threading.Lock()
        self.counters: dict[str, dict[tuple[str, ...], float]] = {name: {} for name in self.COUNTERS}
        self.gauges: dict[str, float] = {name: 0.0 for name in self.GAUGES}

    def inc(self, name: str, *labels: str, by: float = 1.0) -> None:
        with self.lock:
            series = self.counters[name]
            series[labels] = series.get(labels, 0.0) + by

    def set(self, name: str, value: float) -> None:
        with self.lock:
            self.gauges[name] = float(value)

    def render(self) -> str:
        out: list[str] = []
        with self.lock:
            for name, (help_text, label_names) in self.COUNTERS.items():
                out += [f"# HELP {name} {help_text}", f"# TYPE {name} counter"]
                for labels, value in sorted(self.counters[name].items()):
                    pairs = ",".join(f'{k}="{_escape(v)}"' for k, v in zip(label_names, labels, strict=True))
                    out.append(f"{name}{{{pairs}}} {_number(value)}")
            for name, help_text in self.GAUGES.items():
                out += [f"# HELP {name} {help_text}", f"# TYPE {name} gauge", f"{name} {_number(self.gauges[name])}"]
        return "\n".join(out) + "\n"


def _escape(value: str) -> str:
    return value.replace("\\", "\\\\").replace('"', '\\"').replace("\n", "\\n")


def _number(value: float) -> str:
    return str(int(value)) if value.is_integer() else repr(value)


class Health:
    """Healthy while the last pass, skipped passes included, finished within three intervals."""

    def __init__(self, interval: float, clock: Callable[[], float] = time.time) -> None:
        self.interval = interval
        self.clock = clock
        self.started = clock()
        self.last = 0.0

    def mark(self) -> None:
        self.last = self.clock()

    def healthy(self) -> bool:
        reference = self.last or self.started
        return self.clock() - reference <= 3 * self.interval


def serve(health: Health, metrics: Metrics, port: int = 8080, host: str = "0.0.0.0") -> ThreadingHTTPServer:  # noqa: S104
    class Handler(BaseHTTPRequestHandler):
        def do_GET(self) -> None:  # noqa: N802 (http.server's name)
            if self.path == "/healthz":
                ok = health.healthy()
                body = "ok\n" if ok else "stale: no pass finished within three intervals\n"
                self._send(200 if ok else 503, "text/plain; charset=utf-8", body)
            elif self.path == "/metrics":
                self._send(200, "text/plain; version=0.0.4; charset=utf-8", metrics.render())
            else:
                self._send(404, "text/plain; charset=utf-8", "not found\n")

        def _send(self, code: int, content_type: str, body: str) -> None:
            data = body.encode()
            self.send_response(code)
            self.send_header("Content-Type", content_type)
            self.send_header("Content-Length", str(len(data)))
            self.end_headers()
            self.wfile.write(data)

        def log_message(self, format: str, *args: Any) -> None:  # noqa: A002 (http.server's signature)
            return

    server = ThreadingHTTPServer((host, port), Handler)
    threading.Thread(target=server.serve_forever, name="health", daemon=True).start()
    return server
