"""The app repository's descriptors: CODEOWNERS rebuild, catalog-info.yaml edit, workload.yaml conversion (D7, D11)."""

import io
from collections.abc import Callable, Iterable, Mapping
from dataclasses import dataclass, field
from pathlib import PurePosixPath
from typing import Any

from ruamel.yaml import YAML
from ruamel.yaml.error import YAMLError

from osp.errors import OspError
from osp.settings import DEFAULT_ENDPOINT, DEFAULT_PORT, SLUG_ANNOTATION


class DescriptorError(OspError):
    """A descriptor osp will not repair; `line` is 1-based."""

    def __init__(self, message: str, *, line: int = 1, hint: str | None = None) -> None:
        super().__init__(message, hint=hint)
        self.line = line


# --- CODEOWNERS -------------------------------------------------------------------------------------------------


@dataclass(frozen=True)
class OwnerRule:
    index: int  # 0-based line index
    pattern: str
    owners: tuple[str, ...]


def _rules(lines: list[str]) -> list[OwnerRule]:
    rules = []
    for index, line in enumerate(lines):
        body = line.strip()
        if not body or body.startswith("#"):
            continue
        body = body.split(" #", 1)[0].split("\t#", 1)[0]
        tokens = body.split()
        rules.append(OwnerRule(index, tokens[0], tuple(tokens[1:])))
    return rules


def dedupe(owners: Iterable[str]) -> list[str]:
    """Case-insensitive de-duplication that keeps the first spelling."""
    seen: set[str] = set()
    out = []
    for owner in owners:
        if owner.lower() not in seen:
            seen.add(owner.lower())
            out.append(owner)
    return out


def default_rule_problems(text: str) -> list[tuple[int, str]]:
    """Problems with the `*` rule, as (1-based line, message): it must be the first rule, and the only one."""
    rules = _rules(text.replace("\r\n", "\n").split("\n"))
    stars = [r for r in rules if r.pattern == "*"]
    problems = []
    if not rules or not stars:
        line = rules[0].index + 1 if rules else 1
        problems.append((line, "CODEOWNERS has no default rule `*`; it must be the first rule"))
    elif stars[0].index != rules[0].index:
        problems.append(
            (stars[0].index + 1, f"the default rule `*` must be the first rule, not after line {rules[0].index + 1}")
        )
    problems.extend((extra.index + 1, "a second default rule `*`; keep exactly one, first") for extra in stars[1:])
    return problems


def default_owners(text: str) -> tuple[tuple[str, ...], int] | None:
    rules = _rules(text.replace("\r\n", "\n").split("\n"))
    if rules and rules[0].pattern == "*":
        return rules[0].owners, rules[0].index + 1
    return None


def rebuild_codeowners(text: str, owners: Iterable[str]) -> str:
    """Make the first rule `* <owners>`, keeping every other line, the indentation and the newline style."""
    wanted = dedupe(owners)
    newline = "\r\n" if "\r\n" in text else "\n"
    lines = text.split(newline)
    rules = _rules(lines)
    stars = [r for r in rules if r.pattern == "*"]
    if stars and (stars[0].index != rules[0].index or len(stars) > 1):
        line, message = default_rule_problems(text)[0]
        raise DescriptorError(
            f".github/CODEOWNERS line {line}: {message}; osp will not move it",
            line=line,
            hint="make `*` the first and only default rule by hand (GitHub applies the last matching pattern)",
        )
    owners_text = " ".join(wanted)
    if stars:
        index = stars[0].index
        current = lines[index]
        indent = current[: len(current) - len(current.lstrip())]
        rest = current.lstrip()[1:]
        separator = rest[: len(rest) - len(rest.lstrip())] or " "
        comment = ""
        for marker in (" #", "\t#"):
            if marker in rest:
                cut = rest.index(marker)
                body = rest[:cut]
                comment = body[len(body.rstrip()) :] + rest[cut:]
                break
        lines[index] = f"{indent}*{separator}{owners_text}{comment}"
    elif rules:
        lines.insert(rules[0].index, f"* {owners_text}")
    else:
        if text == "":
            return f"* {owners_text}{newline}"
        position = len(lines) - 1 if text.endswith(newline) else len(lines)
        lines.insert(position, f"* {owners_text}")
        if not text.endswith(newline):
            return newline.join(lines) + newline
    return newline.join(lines)


def path_owner(text: str, path: str) -> tuple[str, ...]:
    """The owners GitHub applies to a path: the last matching rule (directory prefixes and `*` only)."""
    result: tuple[str, ...] = ()
    for rule in _rules(text.replace("\r\n", "\n").split("\n")):
        pattern = rule.pattern
        if pattern == "*" or (pattern.endswith("/") and ("/" + path.lstrip("/")).startswith(pattern)):
            result = rule.owners
    return result


# --- catalog-info.yaml ------------------------------------------------------------------------------------------


def _yaml() -> YAML:
    yaml = YAML(typ="rt")
    yaml.preserve_quotes = True
    yaml.width = 4096
    yaml.indent(mapping=2, sequence=4, offset=2)
    return yaml


def load(text: str, file: str) -> Any:
    try:
        return _yaml().load(text)
    except YAMLError as exc:
        raise DescriptorError(f"{file} is not valid YAML: {exc}") from exc


def line_of(node: Any, key: str) -> int:
    try:
        return int(node.lc.key(key)[0]) + 1
    except AttributeError, KeyError, TypeError:
        return 1


def catalog_facts(text: str) -> tuple[str | None, str | None, str | None]:
    """(metadata.name, spec.owner, project-slug) of catalog-info.yaml."""
    doc = load(text, "catalog-info.yaml")
    if not isinstance(doc, Mapping):
        raise DescriptorError("catalog-info.yaml is not a mapping")
    metadata = doc.get("metadata") or {}
    spec = doc.get("spec") or {}
    annotations = metadata.get("annotations") or {} if isinstance(metadata, Mapping) else {}
    name = metadata.get("name") if isinstance(metadata, Mapping) else None
    owner = spec.get("owner") if isinstance(spec, Mapping) else None
    slug = annotations.get(SLUG_ANNOTATION) if isinstance(annotations, Mapping) else None
    return (
        str(name) if name is not None else None,
        str(owner) if owner is not None else None,
        str(slug) if slug is not None else None,
    )


def edit_catalog(text: str, app: str, owner: str, slug: str) -> str:
    """Set spec.owner and the project-slug annotation, changing nothing else. Unchanged text when already right.

    The two values are replaced where they stand, so every other byte (document markers, indentation, quoting,
    comments) stays as the team wrote it; only a missing key makes osp re-emit the document."""
    name, current_owner, current_slug = catalog_facts(text)
    if name != app:
        raise DescriptorError(
            f"catalog-info.yaml names {name!r}, not {app!r}; osp will not adopt another app's repository",
            hint="check the repository name, or fix metadata.name by hand",
        )
    if current_owner == owner and current_slug == slug:
        return text
    doc = load(text, "catalog-info.yaml")
    wanted = []
    if current_owner != owner:
        wanted.append((doc.get("spec"), "owner", owner))
    if current_slug != slug:
        metadata = doc.get("metadata")
        wanted.append((metadata.get("annotations") if isinstance(metadata, Mapping) else None, SLUG_ANNOTATION, slug))
    edited = _edit_in_place(text, wanted)
    expected = _with_values(doc, owner, slug)
    if edited is not None and _plain(load(edited, "catalog-info.yaml")) == _plain(expected):
        return edited
    return _dump(text, expected)


def _edit_in_place(text: str, wanted: list[tuple[Any, str, str]]) -> str | None:
    """Replace existing scalar values at their recorded positions, or None when one cannot be edited that way."""
    lines = text.splitlines(keepends=True)
    edits = []
    for node, key, value in wanted:
        if not isinstance(node, Mapping) or not isinstance(node.get(key), str):
            return None
        try:
            line, column = node.lc.value(key)  # type: ignore[attr-defined]
        except AttributeError, KeyError, TypeError:
            return None
        edits.append((int(line), int(column), value))
    for line, column, value in sorted(edits, reverse=True):
        replaced = _replace_scalar(lines[line], column, value) if line < len(lines) else None
        if replaced is None:
            return None
        lines[line] = replaced
    return "".join(lines)


def _replace_scalar(line: str, column: int, value: str) -> str | None:
    """`line` with the single-line scalar at `column` replaced by `value`, keeping its quotes and what follows."""
    rest = line[column:]
    quote = rest[:1]
    if quote in ("'", '"'):
        end = rest.find(quote, 1)
        if end < 0 or quote in value or "\\" in value:
            return None
        return line[:column] + quote + value + quote + rest[end + 1 :]
    body = rest.rstrip("\r\n")
    cut = len(body)
    for marker in (" #", "\t#"):
        if marker in body:
            cut = min(cut, body.index(marker))
    token = body[:cut].rstrip()
    if not token or token[0] in "|>&*!{[":
        return None
    return line[:column] + value + rest[len(token) :]


def _with_values(doc: Any, owner: str, slug: str) -> Any:
    """The parsed document as it should read after the edit."""
    spec = doc.setdefault("spec", {})
    spec["owner"] = owner
    metadata = doc.setdefault("metadata", {})
    annotations = metadata.get("annotations")
    if annotations is None:
        metadata["annotations"] = {SLUG_ANNOTATION: slug}
    else:
        annotations[SLUG_ANNOTATION] = slug
    return doc


def _layout(text: str) -> tuple[int, int]:
    """(mapping indent, dash offset of block sequences) as the source writes them; (2, 2) when it does not say."""
    mapping = offset = None
    previous = ""
    for line in text.splitlines():
        body = line.lstrip()
        if not body or body.startswith("#"):
            continue
        indent = len(line) - len(body)
        parent = len(previous) - len(previous.lstrip())
        if previous.rstrip().endswith(":") and indent > parent:
            if body.startswith("- "):
                offset = indent - parent if offset is None else offset
            elif mapping is None:
                mapping = indent - parent
        elif body.startswith("- ") and previous.rstrip().endswith(":") and indent == parent and offset is None:
            offset = 0
        previous = line
    return mapping or 2, 2 if offset is None else offset


def _dump(text: str, doc: Any) -> str:
    """Re-emit the document in the source's own layout: its indentation and its `---` start marker."""
    round_trip = _yaml()
    mapping, offset = _layout(text)
    round_trip.indent(mapping=mapping, sequence=offset + 2, offset=offset)
    first = next((line.strip() for line in text.splitlines() if line.strip() and not line.startswith("#")), "")
    round_trip.explicit_start = first == "---"
    out = io.StringIO()
    round_trip.dump(doc, out)
    return out.getvalue()


# --- workload.yaml ----------------------------------------------------------------------------------------------


@dataclass
class WorkloadParts:
    endpoints: dict[str, dict[str, Any]] = field(default_factory=dict)
    env: list[dict[str, Any]] = field(default_factory=list)
    warnings: list[str] = field(default_factory=list)


def _plain(value: Any) -> Any:
    """ruamel nodes to plain Python values."""
    if isinstance(value, Mapping):
        return {str(k): _plain(v) for k, v in value.items()}
    if isinstance(value, list):
        return [_plain(v) for v in value]
    if isinstance(value, bool | int | float) or value is None:
        return value
    return str(value)


def convert_workload(
    text: str | None, app: str, issuer: str, jwks_url: str, read_file: Callable[[str], str | None] | None = None
) -> WorkloadParts:
    """OpenChoreo's workload descriptor to Workload spec parts, plus the identity settings it does not set."""
    parts = WorkloadParts()
    doc: Mapping[str, Any] = {}
    if text is not None:
        loaded = _plain(load(text, "workload.yaml"))
        if not isinstance(loaded, Mapping):
            raise DescriptorError("workload.yaml is not a mapping")
        doc = loaded
    endpoints = doc.get("endpoints") or []
    if not isinstance(endpoints, list):
        raise DescriptorError("workload.yaml endpoints must be a list")
    for endpoint in endpoints:
        if not isinstance(endpoint, Mapping) or not endpoint.get("name"):
            raise DescriptorError("every workload.yaml endpoint needs a name")
        entry: dict[str, Any] = {"type": endpoint.get("type", "HTTP"), "port": endpoint.get("port", DEFAULT_PORT)}
        for key in ("targetPort", "visibility", "basePath", "displayName"):
            if endpoint.get(key) is not None:
                entry[key] = endpoint[key]
        if entry["type"] == "HTTP" and "schemaFile" in endpoint:
            name = endpoint["schemaFile"]
            path = PurePosixPath(name) if isinstance(name, str) else None
            if not path or not path.name.strip() or path.is_absolute() or ".." in path.parts:
                raise DescriptorError(f"workload.yaml schemaFile must be a repository-relative path, got {name!r}")
            try:
                content = read_file(str(path)) if read_file else None
            except OSError, ValueError:
                raise DescriptorError(f"cannot read workload.yaml schemaFile {name!r} as UTF-8") from None
            if not content or not content.strip():
                raise DescriptorError(f"workload.yaml schemaFile {name!r} is missing or empty")
            entry["schema"] = {"type": "openapi", "content": content}
        parts.endpoints[str(endpoint["name"])] = entry
    if not parts.endpoints:
        parts.endpoints[DEFAULT_ENDPOINT] = {"type": "HTTP", "port": DEFAULT_PORT, "visibility": ["external"]}
    configurations = doc.get("configurations") or {}
    if not isinstance(configurations, Mapping):
        raise DescriptorError("workload.yaml configurations must be a mapping")
    for item in configurations.get("env") or []:
        if not isinstance(item, Mapping) or not item.get("name"):
            raise DescriptorError("every workload.yaml env entry needs a name")
        env: dict[str, Any] = {"key": str(item["name"])}
        value_from = item.get("valueFrom")
        if isinstance(value_from, Mapping) and isinstance(value_from.get("secretKeyRef"), Mapping):
            env["valueFrom"] = {"secretKeyRef": dict(value_from["secretKeyRef"])}
        else:
            env["value"] = "" if item.get("value") is None else str(item["value"])
        parts.env.append(env)
    if configurations.get("files"):
        parts.warnings.append("workload.yaml configurations.files is not supported by osp yet and was ignored")
    if doc.get("dependencies"):
        parts.warnings.append("workload.yaml dependencies are not supported by osp yet and were ignored")
    present = {e["key"] for e in parts.env}
    for key, value in (("OIDC_ISSUER", issuer), ("OIDC_AUDIENCE", app), ("OIDC_JWKS_URL", jwks_url)):
        if key not in present:
            parts.env.append({"key": key, "value": value})
    return parts


def http_port(endpoints: Mapping[str, Mapping[str, Any]]) -> int:
    """The port of the endpoint named http, else of the only endpoint, else 8080."""
    chosen = endpoints.get(DEFAULT_ENDPOINT)
    if chosen is None and len(endpoints) == 1:
        chosen = next(iter(endpoints.values()))
    port = chosen.get("port") if chosen else None
    return int(port) if isinstance(port, int) else DEFAULT_PORT
