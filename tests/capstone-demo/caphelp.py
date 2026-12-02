"""Helpers for the capstone-demo unit tests (standard library only).

Importing this module puts scripts/capstone-demo on sys.path, so the tests import its modules by
name, and offers small fakes: a command runner that answers from a table, and a Kube that answers
kubectl JSON from a dictionary.
"""

from __future__ import annotations

import json
import pathlib
import sys
from collections.abc import Callable, Mapping, Sequence
from typing import Any

ROOT = pathlib.Path(__file__).resolve().parents[2]
SCRIPTS = ROOT / "scripts" / "capstone-demo"
FIXTURES = pathlib.Path(__file__).resolve().parent / "fixtures"
if str(SCRIPTS) not in sys.path:
    sys.path.insert(0, str(SCRIPTS))

import caplib  # noqa: E402


class FakeRunner:
    """A caplib.run stand-in: answers are matched on the joined argv by prefix, in order; every call
    is recorded."""

    def __init__(self, answers: Sequence[tuple[str, int, str]] | None = None, default: tuple[int, str] = (0, "")) -> None:
        self.answers = list(answers or [])
        self.default = default
        self.calls: list[list[str]] = []
        self.inputs: list[str | None] = []
        self.envs: list[Mapping[str, str] | None] = []

    def __call__(self, argv: Sequence[str], **kwargs: Any) -> caplib.Result:
        self.calls.append(list(argv))
        self.inputs.append(kwargs.get("input"))
        self.envs.append(kwargs.get("env"))
        joined = " ".join(argv)
        for prefix, code, out in self.answers:
            if joined.startswith(prefix):
                return caplib.Result(list(argv), code, out, "" if code == 0 else out)
        return caplib.Result(list(argv), self.default[0], self.default[1], "")


class FakeKube:
    """A cluster.Kube stand-in: `objects` maps 'get <args…>' to the JSON it answers."""

    def __init__(self, objects: Mapping[str, Any] | None = None, secrets: Mapping[str, str] | None = None) -> None:
        self.objects = dict(objects or {})
        self.secrets = dict(secrets or {})
        self.calls: list[tuple[str, ...]] = []
        self.here = True

    def _lookup(self, key: str) -> Any:
        if key in self.objects:
            return self.objects[key]
        return None

    def run(self, *args: str, input: str | None = None, timeout: float = 120) -> caplib.Result:
        self.calls.append(args)
        if args[:1] == ("apply",) or args[:1] == ("delete",) or args[:1] == ("patch",) or args[:1] == ("annotate",):
            return caplib.Result(list(args), 0, "", "")
        key = " ".join(a for a in args if a != "--ignore-not-found").replace(" -o json", "")
        value = self._lookup(key)
        if value is None:
            return caplib.Result(list(args), 0, "", "")
        return caplib.Result(list(args), 0, value if isinstance(value, str) else json.dumps(value), "")

    def json(self, *args: str, timeout: float = 120) -> Any:
        key = " ".join(args)
        self.calls.append(args)
        value = self._lookup(key)
        if value is None:
            raise caplib.CheckFailed(f"not found: {key}")
        return value

    def items(self, *args: str) -> list[dict[str, Any]]:
        value = self._lookup("get " + " ".join(args))
        self.calls.append(("get", *args))
        return list((value or {}).get("items", []))

    def get(self, *args: str) -> dict[str, Any] | None:
        self.calls.append(("get", *args))
        value = self._lookup("get " + " ".join(args))
        return value if isinstance(value, dict) else None

    def secret_value(self, namespace: str, name: str, key: str) -> str:
        value = self.secrets.get(f"{namespace}/{name}/{key}", "s3cr3t-value")
        caplib.add_secret(value)
        return value


def rows_of(text: str) -> list[dict[str, Any]]:
    return [json.loads(line) for line in text.splitlines() if line.strip()]


def call(fn: Callable[[], str]) -> tuple[str, str]:
    """Run a check function and return (status, detail) as run_checks would."""
    try:
        return "pass", fn()
    except caplib.CheckFailed as exc:
        return "fail", str(exc)
    except caplib.CheckSkipped as exc:
        return "skip", str(exc)
    except caplib.CheckManual as exc:
        return "manual", str(exc)
