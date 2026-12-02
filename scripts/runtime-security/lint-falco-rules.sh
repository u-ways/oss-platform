#!/usr/bin/env bash
# Validate a Falco rules file offline (design D13 of add-runtime-security), with no cluster:
#   1. download the pinned stable ruleset (FALCO_RULES_FILE_URL) into the cache, once, and check
#      it against FALCO_RULES_FILE_SHA256: the same file falcoctl installs in the cluster
#   2. fail when a name starting with oss_platform_ is used in a condition but not defined in the
#      file as a list or macro (Falco reads an unknown name inside in (…) as a literal string, so
#      validation alone would miss a misspelt list)
#   3. run `falco -V <stable> -V <file>` in the pinned Falco image, whose bundled container plugin
#      resolves the container.* and k8s.* fields (spike 1.6): any syntax error, unknown field or
#      undefined macro fails, named with the file
#
# Usage: scripts/runtime-security/lint-falco-rules.sh [rules-file]   (default: the platform's)
# Requires: docker (the Falco image is pulled once), curl, sha256sum, yq
# Output: "<file>: valid …" on success; otherwise the problems, naming the file.
# Exit codes: 0 valid; 1 invalid, or the stable ruleset could not be fetched or verified.
set -euo pipefail
# shellcheck source=scripts/lib/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/../lib/common.sh"
# shellcheck source=scripts/runtime-security/lib.sh
source "$ROOT/scripts/runtime-security/lib.sh"

(($# <= 1)) || die "usage: lint-falco-rules.sh [rules-file]"
rules="${1:-$RS_RULES_FILE}"
[[ -f "$rules" ]] || die "rules file not found: $rules"
rules="$(cd "$(dirname "$rules")" && pwd -P)/$(basename "$rules")"
shown="${rules#"$ROOT"/}"
load_versions FALCO_VERSION FALCO_IMAGE_DIGEST FALCO_RULES_FILE_URL FALCO_RULES_FILE_SHA256
require_cmd docker curl sha256sum yq

# stable_rules: print the path of the verified stable rules file, downloading it when missing
stable_rules() {
  local file="$RS_FALCO_CACHE/falco_rules-${FALCO_RULES_FILE_SHA256:0:12}.yaml" tmp actual
  if [[ ! -f "$file" ]]; then
    mkdir -p "$RS_FALCO_CACHE"
    tmp="$(mktemp "$RS_FALCO_CACHE/.download.XXXXXX")"
    curl -fsSL --retry 3 -o "$tmp" "$FALCO_RULES_FILE_URL" || {
      rm -f "$tmp"
      die "cannot download the stable Falco rules from $FALCO_RULES_FILE_URL"
    }
    mv "$tmp" "$file"
  fi
  if ! printf '%s  %s\n' "$FALCO_RULES_FILE_SHA256" "$file" | sha256sum -c --status 2>/dev/null; then
    actual="$(sha256sum "$file" | cut -d' ' -f1)"
    rm -f "$file"
    die "checksum mismatch for the stable Falco rules ($FALCO_RULES_FILE_URL): expected $FALCO_RULES_FILE_SHA256, got $actual (the file was deleted)"
  fi
  printf '%s\n' "$file"
}

# undefined_identifiers: every oss_platform_ name used in a condition but not defined in the file
undefined_identifiers() {
  local defined used name
  defined=" $(yq -N '.[] | (.list // .macro // "") | select(. != "")' "$rules" | tr '\n' ' ') "
  used="$(yq -N '.[] | select(has("condition")) | .condition' "$rules" |
    grep -oE '(^|[^A-Za-z0-9_])oss_platform_[A-Za-z0-9_]+' | sed -E 's/^[^o]//' | LC_ALL=C sort -u || true)"
  for name in $used; do
    [[ "$defined" == *" $name "* ]] || printf '%s\n' "$name"
  done
}

stable="$(stable_rules)"
status=0
yq -e 'type == "!!seq"' "$rules" >/dev/null 2>&1 || {
  printf '%s: not a YAML list of Falco rules items\n' "$shown"
  exit 1
}
while IFS= read -r name; do
  [[ -n "$name" ]] || continue
  printf '%s: %s is used in a condition but not defined in the file as a list or macro\n' "$shown" "$name"
  status=1
done < <(undefined_identifiers)

image="docker.io/falcosecurity/falco:$FALCO_VERSION@$FALCO_IMAGE_DIGEST"
out="$(docker run --rm --network none \
  -v "$stable:/lint/falco_rules.yaml:ro" -v "$rules:/lint/$(basename "$rules"):ro" \
  --entrypoint falco "$image" -V /lint/falco_rules.yaml -V "/lint/$(basename "$rules")" 2>&1)" || status=1
# Report from the validation on, with the container paths shown as repository paths.
report="$(printf '%s\n' "$out" | sed -n '/Validating rules file/,$p' | sed '/^Error: /,$d' |
  sed -e "s|/lint/$(basename "$rules")|$shown|g" -e "s|/lint/falco_rules.yaml|falco_rules.yaml (stable)|g")"
if ((status != 0)); then
  printf '%s\n' "${report:-$out}"
  exit 1
fi
warnings="$(grep -c 'LOAD_UNUSED\|Warnings:' <<<"$report" || true)"
printf '%s: valid (Falco %s, loaded after the stable falco_rules.yaml)%s\n' "$shown" "$FALCO_VERSION" \
  "$( ((warnings == 0)) || printf ', with warnings:\n%s' "$(sed -n '/Warnings:/,$p' <<<"$report")")"
