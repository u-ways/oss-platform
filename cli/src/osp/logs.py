"""Logs on stderr: one JSON object per line, or short `level: message (k=v)` lines in a terminal (design D9).

Named logs.py so the standard `logging` module is never shadowed. Every record carries an `event`
(`<command>.<step>.<outcome>`) and the run's `run_id`; registered secret values are masked in every record.
"""

import json
import logging
import time
import uuid
from collections.abc import Mapping
from typing import IO, Any

LOGGER_NAME = "osp"
MASK = "***"
_LEVELS = {logging.DEBUG: "debug", logging.INFO: "info", logging.WARNING: "warning", logging.ERROR: "error"}
_COLOURS = {"debug": "\033[2m", "info": "\033[36m", "warning": "\033[33m", "error": "\033[31m", "hint": "\033[32m"}
_RESET = "\033[0m"


class Masker:
    """The secret values of a run. Values shorter than 8 characters are not secrets worth masking."""

    def __init__(self) -> None:
        self._values: set[str] = set()

    def add(self, value: str | None) -> None:
        if value and len(value) >= 8:
            self._values.add(value)

    def mask(self, text: str) -> str:
        for value in sorted(self._values, key=len, reverse=True):
            if value in text:
                text = text.replace(value, MASK)
        return text

    def mask_value(self, value: object) -> object:
        if isinstance(value, str):
            return self.mask(value)
        if isinstance(value, Mapping):
            return {k: self.mask_value(v) for k, v in value.items()}
        if isinstance(value, list | tuple):
            return [self.mask_value(v) for v in value]
        return value


def _fields(record: logging.LogRecord) -> dict[str, Any]:
    fields = getattr(record, "fields", None)
    return dict(fields) if isinstance(fields, Mapping) else {}


class JsonFormatter(logging.Formatter):
    def __init__(self, run_id: str, masker: Masker) -> None:
        super().__init__()
        self.run_id = run_id
        self.masker = masker

    def format(self, record: logging.LogRecord) -> str:
        doc: dict[str, Any] = {
            "time": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(record.created)),
            "level": _LEVELS.get(record.levelno, "info"),
            "event": getattr(record, "event", "osp.log"),
            "run_id": self.run_id,
            "message": record.getMessage(),
        }
        for key, value in _fields(record).items():
            doc.setdefault(key, value)
        if record.exc_info:
            doc["traceback"] = self.formatException(record.exc_info)
        masked = self.masker.mask_value(doc)
        return json.dumps(masked, sort_keys=False, default=str)


class PrettyFormatter(logging.Formatter):
    def __init__(self, masker: Masker, colour: bool) -> None:
        super().__init__()
        self.masker = masker
        self.colour = colour

    def _prefix(self, level: str) -> str:
        if self.colour:
            return f"{_COLOURS[level]}{level}:{_RESET}"
        return f"{level}:"

    def format(self, record: logging.LogRecord) -> str:
        level = _LEVELS.get(record.levelno, "info")
        fields = _fields(record)
        hint = fields.pop("hint", None) if getattr(record, "event", "") == "osp.failed" else None
        extras = " ".join(f"{k}={v}" for k, v in fields.items() if v is not None and v != "")
        line = f"{self._prefix(level)} {record.getMessage()}" + (f" ({extras})" if extras else "")
        if hint:
            line += f"\n{self._prefix('hint')} {hint}"
        if record.exc_info:
            line += "\n" + self.formatException(record.exc_info)
        return self.masker.mask(line)


def configure(
    stream: IO[str],
    *,
    verbosity: int,
    env: Mapping[str, str],
    is_tty: bool,
    masker: Masker,
    run_id: str | None = None,
) -> logging.Logger:
    """Configure the `osp` logger for one run and return it."""
    fmt = env.get("OSP_LOG_FORMAT", "").strip().lower()
    pretty = fmt == "pretty" or (fmt != "json" and is_tty)
    colour = pretty and not env.get("NO_COLOR") and (is_tty or bool(env.get("FORCE_COLOR")))
    rid = run_id or uuid.uuid4().hex
    handler = logging.StreamHandler(stream)
    handler.setFormatter(PrettyFormatter(masker, colour) if pretty else JsonFormatter(rid, masker))
    logger = logging.getLogger(LOGGER_NAME)
    for old in list(logger.handlers):
        logger.removeHandler(old)
    logger.addHandler(handler)
    logger.propagate = False
    logger.setLevel(logging.WARNING if verbosity <= 0 else logging.INFO if verbosity == 1 else logging.DEBUG)
    return logger


def event(logger: logging.Logger, level: int, name: str, message: str, **fields: Any) -> None:
    """Log one record with an event name and structured fields."""
    logger.log(level, message, extra={"event": name, "fields": fields})
