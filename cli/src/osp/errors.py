"""The two failures osp knows: a usage error (exit 2) and everything else (exit 1)."""


class UsageError(Exception):
    """Arguments that break a naming rule, found before any network call (exit 2)."""


class OspError(Exception):
    """A failure after argument parsing (exit 1). `step` names where it happened; `hint` says what to do."""

    def __init__(self, message: str, *, step: str | None = None, hint: str | None = None) -> None:
        super().__init__(message)
        self.message = message
        self.step = step
        self.hint = hint


class Conflict(OspError):
    """The remote state changed under us (HTTP 409, a moved branch head); observing again resolves it."""


class NotFound(OspError):
    """A remote object that does not exist (used where absence is not an error for the caller)."""
