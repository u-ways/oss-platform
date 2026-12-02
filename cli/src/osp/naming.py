"""Naming rules as linear character scans (no regular expressions on untrusted input)."""

from collections.abc import Iterable

from osp.errors import UsageError
from osp.settings import RESERVED_REPOSITORIES

LOWER = frozenset("abcdefghijklmnopqrstuvwxyz")
DIGITS = frozenset("0123456789")
ALNUM_LOWER = LOWER | DIGITS
ALNUM = ALNUM_LOWER | frozenset("ABCDEFGHIJKLMNOPQRSTUVWXYZ")
DESCRIPTION_MAX = 160


def _kebab_problem(value: str, low: int, high: int, what: str) -> str | None:
    """Lower-case letters, digits and single hyphens, starting with a letter, ending with a letter or digit."""
    rule = (
        f"{what} must be {low} to {high} characters of lower-case letters, digits and single hyphens, "
        "starting with a letter and ending with a letter or digit"
    )
    if not low <= len(value) <= high or value[0] not in LOWER or value[-1] not in ALNUM_LOWER:
        return rule
    previous = ""
    for char in value:
        if char not in ALNUM_LOWER and char != "-":
            return rule
        if char == "-" and previous == "-":
            return rule
        previous = char
    return None


def team_name_problem(name: str) -> str | None:
    return _kebab_problem(name, 2, 24, "a team name")


def app_name_problem(name: str) -> str | None:
    return _kebab_problem(name, 3, 40, "an app name")


def check_app_name(name: str, team_names: Iterable[str]) -> None:
    problem = app_name_problem(name)
    if problem:
        raise UsageError(f"invalid app name {name!r}: {problem}")
    if name in RESERVED_REPOSITORIES:
        raise UsageError(f"{name!r} is a reserved repository name ({', '.join(sorted(RESERVED_REPOSITORIES))})")
    if name in set(team_names):
        raise UsageError(f"app names must differ from team names: {name!r} is a team")


def handle_problem(handle: str) -> str | None:
    """A bare GitHub user handle: 1 to 39 letters, digits or single hyphens, not starting or ending with one."""
    rule = "a GitHub handle is 1 to 39 letters, digits or single hyphens, without @, not starting or ending with -"
    if not 1 <= len(handle) <= 39 or handle[0] == "-" or handle[-1] == "-":
        return rule
    previous = ""
    for char in handle:
        if char not in ALNUM and char != "-":
            return rule
        if char == "-" and previous == "-":
            return rule
        previous = char
    return None


def fold_description(text: str | None) -> str:
    """One line with single spaces, at most 160 characters."""
    folded = " ".join((text or "").split())
    if len(folded) > DESCRIPTION_MAX:
        raise UsageError(f"--description is {len(folded)} characters after folding; the limit is {DESCRIPTION_MAX}")
    return folded


def is_hex40(value: str) -> bool:
    return len(value) == 40 and all(c in "0123456789abcdef" for c in value)
