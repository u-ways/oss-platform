#!/usr/bin/env bash
# Check the format of versions.env and its tool pin rules (design D5):
#   - every line is blank, a comment, or KEY=value with KEY matching [A-Z][A-Z0-9_]*, and the
#     value is a plain word or a double-quoted string without $, ` or \
#   - each key appears once
#   - *_SHA256_* keys end in LINUX_AMD64, LINUX_ARM64 or ANY and hold 64 lower-case hex
#     digits; *_COMMIT keys hold 40
#   - a *_VERSION_KEY names a key that exists
#   - every tool in a TOOLS_* group has <TOOL>_VERSION or <TOOL>_VERSION_KEY (not both), a
#     checksum or commit key, and a row in the installer table (install-tools.sh --list)
#
# Usage: scripts/check-versions.sh [file]   (default: versions.env at the top level)
# Output: one "<file>:<line>: <problem>" line per problem on stdout.
# Exit codes: 0 no problem; 1 problems found or the file is missing.
set -euo pipefail
# shellcheck source=scripts/lib/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib/common.sh"

file="${1:-$ROOT/versions.env}"
[[ -f "$file" ]] || die "versions file not found: $file"
name="${file#"$ROOT"/}"

declare -A line_of=() value_of=()
keys=()
problems=0

problem() {
  printf '%s:%s: %s\n' "$name" "$1" "$2"
  problems=$((problems + 1))
}

n=0
while IFS= read -r line || [[ -n "$line" ]]; do
  n=$((n + 1))
  [[ -z "${line//[[:space:]]/}" || "$line" =~ ^[[:space:]]*# ]] && continue
  if [[ ! "$line" =~ ^([A-Z][A-Z0-9_]*)=(.*)$ ]]; then
    problem "$n" "expected KEY=value, a comment or a blank line: $line"
    continue
  fi
  key="${BASH_REMATCH[1]}"
  raw="${BASH_REMATCH[2]}"
  if [[ "$raw" =~ ^\"([^\"\$\`\\]*)\"$ ]]; then
    value="${BASH_REMATCH[1]}"
  elif [[ "$raw" =~ ^[A-Za-z0-9._:/@+-]*$ ]]; then
    value="$raw"
  else
    problem "$n" "$key: the value must be a plain word or a double-quoted string without \$, \` or \\"
    continue
  fi
  if [[ -n "${line_of[$key]:-}" ]]; then
    problem "$n" "duplicate key $key on lines ${line_of[$key]} and $n"
    continue
  fi
  line_of[$key]=$n
  value_of[$key]="$value"
  keys+=("$key")
done <"$file"

for key in "${keys[@]}"; do
  n=${line_of[$key]}
  value=${value_of[$key]}
  if [[ "$key" == *_SHA256_* ]]; then
    [[ "$key" =~ _SHA256_(LINUX_AMD64|LINUX_ARM64|ANY)$ ]] ||
      problem "$n" "$key: the platform suffix must be LINUX_AMD64, LINUX_ARM64 or ANY"
    [[ "$value" =~ ^[0-9a-f]{64}$ ]] ||
      problem "$n" "$key: a SHA-256 must be 64 lower-case hex digits (got ${#value} characters)"
  fi
  if [[ "$key" == *_COMMIT ]]; then
    [[ "$value" =~ ^[0-9a-f]{40}$ ]] ||
      problem "$n" "$key: a commit must be 40 lower-case hex digits (got ${#value} characters)"
  fi
  if [[ "$key" == *_VERSION_KEY ]]; then
    [[ -n "${line_of[$value]:-}" ]] || problem "$n" "$key names $value, which is not set"
  fi
done

installer="$ROOT/scripts/install-tools.sh"
mapfile -t table < <("$installer" --list)

for key in "${keys[@]}"; do
  [[ "$key" =~ ^TOOLS_[A-Z0-9_]+$ ]] || continue
  n=${line_of[$key]}
  read -ra tools <<<"${value_of[$key]}"
  for tool in "${tools[@]}"; do
    upper="${tool^^}"
    upper="${upper//-/_}"
    has_version=${line_of[${upper}_VERSION]:-}
    has_key=${line_of[${upper}_VERSION_KEY]:-}
    if [[ -n "$has_version" && -n "$has_key" ]]; then
      problem "$n" "$tool ($key): set ${upper}_VERSION or ${upper}_VERSION_KEY, not both"
    elif [[ -z "$has_version" && -z "$has_key" ]]; then
      problem "$n" "$tool ($key): missing ${upper}_VERSION (or ${upper}_VERSION_KEY)"
    fi
    if [[ -z "${line_of[${upper}_SHA256_LINUX_AMD64]:-}${line_of[${upper}_SHA256_ANY]:-}${line_of[${upper}_COMMIT]:-}" ]]; then
      problem "$n" "$tool ($key): missing ${upper}_SHA256_LINUX_AMD64 (or ${upper}_SHA256_ANY, or ${upper}_COMMIT for a tool fetched from git)"
    fi
    if [[ " ${table[*]} " != *" $tool "* ]]; then
      problem "$n" "$tool ($key): not in the installer table; add a row to scripts/install-tools.sh"
    fi
  done
done

((problems == 0))
