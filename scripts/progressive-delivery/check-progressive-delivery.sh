#!/usr/bin/env bash
# The offline checks of the progressive-delivery layer (design D14 of add-progressive-delivery),
# part of `just check` and CI. No cluster and no kubeconfig are needed; the two Argo Rollouts
# release manifests are the only download, and only when the cache is cold. Every check runs,
# even after another fails.
#
# Usage: scripts/progressive-delivery/check-progressive-delivery.sh [--no-bats] [check…]   (default: all)
# Checks:
#   pins        the layer's keys in versions.env are present and well formed, and kustomize is in
#               TOOLS_CHECK and TOOLS_SERVER
#   probe-pins  the tag in ROLLOUT_PROBE_IMAGE equals probe-tag.sh (else a probe change was not
#               published and pinned), and the guardrails hold scan data for that image and a
#               coverage entry of at least 80 for that tag
#   releases    every release record under releases/ passes validate_record, and every other
#               snapshot beside it passes validate_snapshot (releases.sh), so a malformed or
#               smuggled object never reaches `just apply-releases`
#   fetch       the Argo Rollouts release manifests are cached and match their SHA-256 pins
#   unittest    python3 -m unittest over tests/progressive-delivery (component type, analysis
#               query with promtool, drill logic, kube launcher); fails on zero tests
#   bats        bats tests/progressive-delivery; fails on zero tests
#   guardrails  gator test: the root-prevention policy against the rendered controller and
#               dashboard placed in a production-labelled namespace
#   probe       the probe Dockerfile's test stage (gofmt, vet, tests, 80% coverage floor)
# Options: --no-bats leaves out the bats check (the bats tests call the script this way)
# Exit codes: 0 every check passed; 1 a check failed or an unknown check was named.
set -euo pipefail
# shellcheck source=scripts/lib/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/../lib/common.sh"
# shellcheck source=scripts/lib/report.sh
source "$ROOT/scripts/lib/report.sh"
# shellcheck source=scripts/progressive-delivery/lib.sh
source "$ROOT/scripts/progressive-delivery/lib.sh"
# shellcheck source=scripts/progressive-delivery/releases.sh
source "$ROOT/scripts/progressive-delivery/releases.sh"

CHECKS=(pins probe-pins releases fetch unittest bats guardrails probe)
TESTS_DIR="$PD_ROOT/tests/progressive-delivery"
POLICY_DIR="$PD_ROOT/policies/root-prevention"
KEYS=(ARGO_ROLLOUTS_VERSION ARGO_ROLLOUTS_INSTALL_YAML_SHA256 ARGO_ROLLOUTS_DASHBOARD_INSTALL_YAML_SHA256
  ARGO_ROLLOUTS_CONTROLLER_IMAGE_DIGEST ARGO_ROLLOUTS_DASHBOARD_IMAGE_DIGEST KUSTOMIZE_VERSION
  KUSTOMIZE_SHA256_LINUX_AMD64 ROLLOUT_PROBE_GO_IMAGE ROLLOUT_PROBE_BASE_IMAGE ROLLOUT_PROBE_IMAGE)
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

check_pins() {
  local key status=0
  load_versions
  for key in "${KEYS[@]}"; do
    [[ -n "${!key:-}" ]] || { printf 'versions.env: missing %s\n' "$key"; status=1; }
  done
  ((status == 0)) || return 1
  for key in ARGO_ROLLOUTS_INSTALL_YAML_SHA256 ARGO_ROLLOUTS_DASHBOARD_INSTALL_YAML_SHA256 KUSTOMIZE_SHA256_LINUX_AMD64; do
    [[ "${!key}" =~ ^[0-9a-f]{64}$ ]] || { printf 'versions.env: %s must be 64 lower-case hex digits\n' "$key"; status=1; }
  done
  for key in ARGO_ROLLOUTS_CONTROLLER_IMAGE_DIGEST ARGO_ROLLOUTS_DASHBOARD_IMAGE_DIGEST; do
    [[ "${!key}" =~ ^sha256:[0-9a-f]{64}$ ]] || { printf 'versions.env: %s must be sha256:<64 lower-case hex digits>\n' "$key"; status=1; }
  done
  for key in ARGO_ROLLOUTS_VERSION KUSTOMIZE_VERSION; do
    [[ "${!key}" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { printf 'versions.env: %s=%s must be a bare version N.N.N\n' "$key" "${!key}"; status=1; }
  done
  for key in ROLLOUT_PROBE_GO_IMAGE ROLLOUT_PROBE_BASE_IMAGE; do
    [[ "${!key}" =~ ^[^@[:space:]]+:[^@:/[:space:]]+@sha256:[0-9a-f]{64}$ ]] ||
      { printf 'versions.env: %s must be <repository>:<tag>@sha256:<64 hex digits>\n' "$key"; status=1; }
  done
  [[ "$ROLLOUT_PROBE_IMAGE" =~ ^${PROBE_REPOSITORY//./\\.}:[0-9a-f]{40}@sha256:[0-9a-f]{64}$ ]] ||
    { printf 'versions.env: ROLLOUT_PROBE_IMAGE must be %s:<40 hex>@sha256:<64 hex>\n' "$PROBE_REPOSITORY"; status=1; }
  [[ " ${TOOLS_CHECK:-} " == *" kustomize "* ]] || { printf 'versions.env: kustomize is not in TOOLS_CHECK\n'; status=1; }
  [[ " ${TOOLS_SERVER:-} " == *" kustomize "* ]] || { printf 'versions.env: kustomize is not in TOOLS_SERVER\n'; status=1; }
  return "$status"
}

check_probe_pins() {
  local want pinned tag status=0 coverage scanned
  require_cmd yq
  load_versions ROLLOUT_PROBE_IMAGE
  want="$("$ROOT/scripts/progressive-delivery/probe-tag.sh")" || return 1
  pinned="${ROLLOUT_PROBE_IMAGE%@*}"
  tag="${pinned##*:}"
  if [[ "$tag" != "$want" ]]; then
    printf 'ROLLOUT_PROBE_IMAGE pins tag %s, but the probe sources give %s: publish it (push the branch; .github/workflows/rollout-probe.yml) and pin %s:%s@<digest>\n' \
      "$tag" "$want" "$PROBE_REPOSITORY" "$want"
    status=1
  fi
  coverage="$(yq -r ".spec.parameters.coverageData[\"$tag\"] // \"\"" "$PD_ROOT/policies/code-coverage/constraint.yaml")"
  if [[ -z "$coverage" ]]; then
    printf 'policies/code-coverage/constraint.yaml has no coverage entry for the probe tag %s\n' "$tag"
    status=1
  elif ! awk -v c="$coverage" 'BEGIN { exit !(c >= 80) }'; then
    printf 'the probe tag %s has coverage %s in policies/code-coverage/constraint.yaml, below 80\n' "$tag" "$coverage"
    status=1
  fi
  scanned="$(yq -r ".spec.parameters.vulnerabilityData | has(\"$pinned\") or has(\"$PROBE_REPOSITORY\")" "$PD_ROOT/policies/vulnerability-scan/constraint.yaml")"
  if [[ "$scanned" != true ]]; then
    printf 'policies/vulnerability-scan/constraint.yaml has no scan data for %s\n' "$pinned"
    status=1
  fi
  return "$status"
}

check_releases() {
  local dir rel ns component file out status=0
  require_cmd yq
  [[ -d "$RELEASES_DIR" ]] || return 0
  while IFS= read -r dir; do
    rel="${dir#"$RELEASES_DIR"/}"
    ns="${rel%%/*}"
    component="${rel#*/}"
    if ! [[ "$ns" =~ $DNS_LABEL && "$component" =~ $DNS_LABEL ]]; then
      printf 'releases/%s: the namespace and component folders must be DNS labels\n' "$rel"
      status=1
      continue
    fi
    out="$(validate_record "$component" "$ns")" || { printf '%s\n' "$out"; status=1; }
    for file in "$dir"/*.yaml; do
      [[ -f "$file" && "${file##*/}" != production.yaml ]] || continue
      out="$(validate_snapshot "$file" "$component" "$ns")" || { printf '%s\n' "$out"; status=1; }
    done
  done < <(find "$RELEASES_DIR" -mindepth 2 -maxdepth 2 -type d | LC_ALL=C sort)
  return "$status"
}

check_fetch() {
  "$ROOT/scripts/progressive-delivery/fetch.sh" >/dev/null
}

check_unittest() {
  local out status=0
  require_cmd python3 yq
  out="$(python3 -B -m unittest discover -s "$TESTS_DIR" -p 'test_*.py' 2>&1)" || status=$?
  if grep -qE '^Ran 0 tests' <<<"$out"; then
    printf 'unittest found no tests in %s\n' "$TESTS_DIR"
    return 1
  fi
  ((status == 0)) || { printf '%s\n' "$out"; return 1; }
}

check_bats() {
  local count out
  require_cmd bats
  count="$(bats --count "$TESTS_DIR" 2>/dev/null)" || count=0
  [[ "$count" =~ ^[0-9]+$ && "$count" -gt 0 ]] || { printf 'bats found no tests in %s\n' "$TESTS_DIR"; return 1; }
  out="$(bats "$TESTS_DIR" 2>&1)" || {
    grep -E '^not ok' <<<"$out" || true
    printf '%s\n' "$out"
    return 1
  }
}

# The rendered controller and dashboard, moved into a namespace labelled like OpenChoreo's
# production environment, must pass root prevention as if the guardrails applied to them. A
# control case, the controller without its pod runAsUser, must be denied, which proves the
# constraint really selected the namespace.
check_guardrails() {
  local rendered="$WORK/rendered.yaml" suite="$WORK/guardrails" name
  require_cmd gator yq
  "$ROOT/scripts/progressive-delivery/render.sh" >"$rendered" || return 1
  mkdir -p "$suite"
  cp "$POLICY_DIR/template.yaml" "$POLICY_DIR/constraint.yaml" "$suite/"
  printf 'apiVersion: v1\nkind: Namespace\nmetadata:\n  name: pd-guardrails\n  labels:\n    openchoreo.dev/environment: production\n' >"$suite/namespace.yaml"
  for name in argo-rollouts argo-rollouts-dashboard; do
    yq "select(.kind == \"Deployment\" and .metadata.name == \"$name\") | .metadata.namespace = \"pd-guardrails\"" "$rendered" >"$suite/$name.yaml"
    [[ -s "$suite/$name.yaml" ]] || { printf 'the render has no Deployment %s\n' "$name"; return 1; }
  done
  yq 'del(.spec.template.spec.securityContext.runAsUser)' "$suite/argo-rollouts.yaml" >"$suite/control.yaml"
  cat >"$suite/suite.yaml" <<'SUITE'
kind: Suite
apiVersion: test.gatekeeper.sh/v1alpha1
metadata:
  name: progressive-delivery-root-prevention
tests:
  - name: rollouts-components
    template: template.yaml
    constraint: constraint.yaml
    cases:
      - name: controller-passes
        object: argo-rollouts.yaml
        inventory: [namespace.yaml]
        assertions:
          - violations: "no"
      - name: dashboard-passes
        object: argo-rollouts-dashboard.yaml
        inventory: [namespace.yaml]
        assertions:
          - violations: "no"
      - name: control-controller-without-run-as-user-is-denied
        object: control.yaml
        inventory: [namespace.yaml]
        assertions:
          - violations: "yes"
SUITE
  gator verify "$suite" 2>&1 || {
    printf 'root prevention and the rendered Argo Rollouts Deployments disagree (gator verify above)\n'
    return 1
  }
}

check_probe() {
  "$ROOT/scripts/progressive-delivery/build-rollout-probe.sh" --test-only >/dev/null
}

run_bats=1
selected=()
for arg in "$@"; do
  case "$arg" in
    --no-bats) run_bats="" ;;
    *) selected+=("$arg") ;;
  esac
done
((${#selected[@]} > 0)) || selected=("${CHECKS[@]}")
for name in "${selected[@]}"; do
  if [[ " ${CHECKS[*]} " != *" $name "* ]]; then
    printf 'FAIL %s: unknown check (known: %s)\n' "$name" "${CHECKS[*]}"
    REPORT_FAILED=$((REPORT_FAILED + 1))
    continue
  fi
  if [[ "$name" == bats && -z "$run_bats" ]]; then continue; fi
  check "$name" "check_${name//-/_}"
done
report_exit
