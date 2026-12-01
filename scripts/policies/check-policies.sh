#!/usr/bin/env bash
# The offline checks of the policy guardrails (design D9 of add-policy-guardrails), part of
# `just check` and CI. They need no cluster: gator runs the policies against the examples.
# Every check runs, even after another fails.
#
# Usage: scripts/policies/check-policies.sh [check…]   (default: all of them, in this order)
# Checks:
#   tools     gator reports the pinned version (v$GATEKEEPER_VERSION); yq v4 and jq are present
#   pins      the layer's keys are in versions.env and well formed (bare version, 64-hex chart
#             checksum, sha256 image digests)
#   layout    scripts/policies/check-layout.sh (folders, templates, constraints, suites,
#             examples, the README catalogue and the data keys)
#   suites    gator verify on every policy folder, examples/reviews/ included
#   isolation the cross-policy check: every top-level example against all policies together;
#             an allowed example raises nothing, a denied one only its own constraint
#   render    the chart rendered with the values file and the pins runs every image by the
#             pinned tag@digest (network only on a cold chart cache)
# Environment: OSS_POLICIES_DIR, OSS_GATEKEEPER_DIR, OSS_PLATFORM_VERSIONS_FILE (tests)
# Exit codes: 0 every check passed; 1 a check failed or an unknown check was named.
set -euo pipefail
# shellcheck source=scripts/lib/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/../lib/common.sh"
# shellcheck source=scripts/lib/report.sh
source "$ROOT/scripts/lib/report.sh"
# shellcheck source=scripts/policies/lib.sh
source "$ROOT/scripts/policies/lib.sh"

CHECKS=(tools pins layout suites isolation render)
# shellcheck disable=SC2016 # the backticks are part of the message
HINT='run `just install-tools`'
KEYS=(GATEKEEPER_VERSION GATEKEEPER_CHART_REPO GATEKEEPER_CHART_SHA256 GATEKEEPER_IMAGE_DIGEST
  GATEKEEPER_CRDS_IMAGE_DIGEST GATEKEEPER_PROBE_IMAGE_VERSION GATEKEEPER_PROBE_IMAGE_DIGEST)

check_tools() {
  local out status=0
  load_versions GATEKEEPER_VERSION
  if ! command -v gator >/dev/null 2>&1; then
    printf 'gator is not installed (pinned v%s); %s\n' "${GATEKEEPER_VERSION#v}" "$HINT"
    status=1
  else
    out="$(gator --version 2>&1 </dev/null)" || out=""
    if [[ ! "$out" =~ ^gator\ version\ v${GATEKEEPER_VERSION#v}[[:space:]] ]]; then
      printf 'gator reports "%s", but v%s is pinned; %s\n' "${out%%$'\n'*}" "${GATEKEEPER_VERSION#v}" "$HINT"
      status=1
    fi
  fi
  if ! command -v yq >/dev/null 2>&1 || [[ ! "$(yq --version 2>&1)" =~ version\ v?4\. ]]; then
    printf 'yq v4 is not installed; %s\n' "$HINT"
    status=1
  fi
  if ! command -v jq >/dev/null 2>&1; then
    printf 'jq is not installed\n'
    status=1
  fi
  return "$status"
}

check_pins() {
  local key status=0
  load_versions
  for key in "${KEYS[@]}"; do
    if [[ -z "${!key:-}" ]]; then
      printf 'versions.env: missing %s\n' "$key"
      status=1
    fi
  done
  ((status == 0)) || return 1
  [[ "$GATEKEEPER_VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] ||
    { printf 'versions.env: GATEKEEPER_VERSION=%s must be a bare version N.N.N\n' "$GATEKEEPER_VERSION"; status=1; }
  [[ "$GATEKEEPER_PROBE_IMAGE_VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] ||
    { printf 'versions.env: GATEKEEPER_PROBE_IMAGE_VERSION=%s must be a version N.N.N\n' "$GATEKEEPER_PROBE_IMAGE_VERSION"; status=1; }
  [[ "$GATEKEEPER_CHART_SHA256" =~ ^[0-9a-f]{64}$ ]] ||
    { printf 'versions.env: GATEKEEPER_CHART_SHA256 must be 64 lower-case hex digits\n'; status=1; }
  [[ "$GATEKEEPER_CHART_REPO" == https://* ]] ||
    { printf 'versions.env: GATEKEEPER_CHART_REPO must be an https URL\n'; status=1; }
  for key in GATEKEEPER_IMAGE_DIGEST GATEKEEPER_CRDS_IMAGE_DIGEST GATEKEEPER_PROBE_IMAGE_DIGEST; do
    [[ "${!key}" =~ ^sha256:[0-9a-f]{64}$ ]] ||
      { printf 'versions.env: %s must be sha256:<64 lower-case hex digits>\n' "$key"; status=1; }
  done
  return "$status"
}

check_layout() {
  "$ROOT/scripts/policies/check-layout.sh" "$POLICIES_DIR"
}

check_suites() {
  local suites=()
  mapfile -t suites < <(find "$POLICIES_DIR" -name suite.yaml -type f | LC_ALL=C sort)
  ((${#suites[@]} > 0)) || return 0
  # gator reads stdin when it is not a terminal and would wait on an open pipe
  (cd "$POLICIES_DIR" && gator verify ./... </dev/null)
}

check_isolation() {
  local dirs=() args=() d own example out names status=0 rel
  mapfile -t dirs < <(policy_dirs)
  ((${#dirs[@]} > 0)) || return 0
  for d in "${dirs[@]}"; do
    args+=(-f "$d/template.yaml" -f "$d/constraint.yaml")
  done
  for d in "${dirs[@]}"; do
    own="$(yq '.metadata.name' "$d/constraint.yaml")"
    while IFS= read -r example; do
      rel="${example#"$(dirname "$POLICIES_DIR")"/}"
      out="$(gator test "${args[@]}" -f "$POLICIES_DIR/_fixtures/namespaces.yaml" -f "$example" -o json </dev/null 2>&1)" || true
      if ! names="$(jq -c '[(. // [])[].constraint.metadata.name] | unique' <<<"$out" 2>/dev/null)"; then
        printf '%s: gator test failed: %s\n' "$rel" "${out%%$'\n'*}"
        status=1
        continue
      fi
      case "${example##*/}" in
        allowed-*)
          if [[ "$names" != "[]" ]]; then
            printf '%s: an allowed example, but denied by %s\n' "$rel" "$(jq -r 'join(", ")' <<<"$names")"
            status=1
          fi
          ;;
        denied-*)
          if [[ "$names" != "$(jq -cn --arg c "$own" '[$c]')" ]]; then
            printf '%s: must be denied by %s only, but was denied by [%s]\n' "$rel" "$own" "$(jq -r 'join(", ")' <<<"$names")"
            status=1
          fi
          ;;
      esac
    done < <(policy_examples "$d")
  done
  return "$status"
}

check_render() {
  local archive out bad pair args=()
  load_versions "${KEYS[@]}"
  require_cmd helm
  archive="$(gk_chart_archive)" || return 1
  while IFS= read -r pair; do
    args+=(--set-string "$pair")
  done < <(gk_image_args)
  out="$(helm template gatekeeper "$archive" --namespace "$GK_NS" --values "$GK_DIR/values.yaml" "${args[@]}")" || return 1
  bad="$(yq -N '.. | select(tag == "!!map" and has("image")) | .image | select(tag == "!!str")' <<<"$out" |
    grep -vE '^[^@[:space:]]+:[^@:/[:space:]]+@sha256:[0-9a-f]{64}$' || true)"
  if [[ -n "$bad" ]]; then
    printf 'images not pinned by tag@digest: %s\n' "${bad//$'\n'/ }"
    return 1
  fi
  for pair in "openpolicyagent/gatekeeper:v${GATEKEEPER_VERSION#v}@$GATEKEEPER_IMAGE_DIGEST" \
    "openpolicyagent/gatekeeper-crds:v${GATEKEEPER_VERSION#v}@$GATEKEEPER_CRDS_IMAGE_DIGEST" \
    "curlimages/curl:$GATEKEEPER_PROBE_IMAGE_VERSION@$GATEKEEPER_PROBE_IMAGE_DIGEST"; do
    grep -qF -- "$pair" <<<"$out" || {
      printf 'the rendered chart does not run %s\n' "$pair"
      return 1
    }
  done
  if grep -q '^kind: MutatingWebhookConfiguration' <<<"$out"; then
    printf 'the rendered chart installs a mutating webhook; set disableMutation: true\n'
    return 1
  fi
}

selected=("$@")
((${#selected[@]} > 0)) || selected=("${CHECKS[@]}")
# Name the gator that runs the suites, so a CI log shows the version it used
if command -v gator >/dev/null 2>&1; then
  log "$(gator --version 2>&1 </dev/null | head -n 1 || true)"
fi
for c in "${selected[@]}"; do
  [[ " ${CHECKS[*]} " == *" $c "* ]] || die "unknown check '$c' (checks: ${CHECKS[*]})"
done
for c in "${selected[@]}"; do
  check "$c" "check_$c"
done
report_exit
