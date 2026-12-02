#!/usr/bin/env bash
# The offline checks of the team layer (add-team-tenancy), part of `just check` and CI. No cluster
# and no kubectl are needed. Every check runs, even after another fails.
#
# Usage: scripts/team-tenancy/check-teams.sh [--no-bats] [check…]   (default: all)
# Checks:
#   validate  validate-teams.sh: teams/*.yaml against the controller's model and the JSON Schema
#   unittest  the unittest modules of tests/team-tenancy (model, schema parity, planning, adapters,
#             reporting, commands, manifests)
#   bats      the bats tests of the layer's scripts
#   lint      ruff over the controller package and scripts/team-tenancy
#   types     mypy (strict) over the same, with the configuration in tools/pyproject.toml
#   render    kustomize build platform/team-tenancy (the pinned standalone kustomize)
#   gator     the rendered controller Deployment in a fixture namespace labelled
#             openchoreo.dev/environment=production passes the root-prevention guardrail, and a
#             root copy of it is denied (design D17)
#   journey   every recipe the team journey in docs/team-tenancy.md names is a recipe
# Options: --no-bats leaves out the bats check (its own tests call the script this way)
# Exit codes: 0 every check passed; 1 a check failed or an unknown check was named.
set -euo pipefail
# shellcheck source=scripts/lib/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/../lib/common.sh"
# shellcheck source=scripts/lib/report.sh
source "$ROOT/scripts/lib/report.sh"

CHECKS=(validate unittest bats lint types render gator journey)
VENV="$ROOT/tools/.venv/bin"
PY_PATHS=("$ROOT/platform/team-tenancy/controller" "$ROOT/scripts/team-tenancy")

check_validate() {
  "$ROOT/scripts/team-tenancy/validate-teams.sh" >/dev/null
}

check_unittest() {
  "$ROOT/scripts/team-tenancy/test-team-model.sh" unittest >/dev/null
}

check_bats() {
  "$ROOT/scripts/team-tenancy/test-team-model.sh" bats >/dev/null
}

check_lint() {
  [[ -x "$VENV/ruff" ]] || { printf 'tools/.venv/bin/ruff not found; run just install-tools\n'; return 1; }
  "$VENV/ruff" check --config "$ROOT/tools/pyproject.toml" --no-cache --quiet --output-format=concise "${PY_PATHS[@]}"
}

check_types() {
  [[ -x "$VENV/mypy" ]] || { printf 'tools/.venv/bin/mypy not found; run just install-tools\n'; return 1; }
  MYPYPATH="${PY_PATHS[0]}:${PY_PATHS[1]}" "$VENV/mypy" --config-file "$ROOT/tools/pyproject.toml" \
    "${PY_PATHS[0]}/teams_controller" "${PY_PATHS[1]}"
}

check_render() {
  require_cmd kustomize
  kustomize build "$ROOT/platform/team-tenancy" >/dev/null
}

check_gator() {
  local dir out
  require_cmd gator kustomize yq
  dir="$(mktemp -d)"
  # shellcheck disable=SC2064 # expand dir now
  trap "rm -rf '$dir'" RETURN
  cp "$ROOT/policies/root-prevention/template.yaml" "$ROOT/policies/root-prevention/constraint.yaml" "$dir/"
  printf 'apiVersion: v1\nkind: Namespace\nmetadata:\n  name: dp-team-fixture-production-0a1b2c3d\n  labels:\n    openchoreo.dev/environment: production\n' \
    >"$dir/namespace.yaml"
  kustomize build "$ROOT/platform/team-tenancy" |
    yq 'select(.kind == "Deployment") | .metadata.namespace = "dp-team-fixture-production-0a1b2c3d"' >"$dir/controller.yaml"
  [[ -s "$dir/controller.yaml" ]] || { printf 'the render holds no Deployment\n'; return 1; }
  yq '.spec.template.spec.securityContext.runAsUser = 0 | .spec.template.spec.containers[0].securityContext.runAsUser = 0 |
      .spec.template.spec.securityContext.runAsNonRoot = false | .spec.template.spec.containers[0].securityContext.runAsNonRoot = false' \
    "$dir/controller.yaml" >"$dir/controller-root.yaml"
  cat >"$dir/suite.yaml" <<'SUITE'
kind: Suite
apiVersion: test.gatekeeper.sh/v1alpha1
metadata:
  name: teams-controller-guardrails
tests:
  - name: enforce-falco-root-prevention
    template: template.yaml
    constraint: constraint.yaml
    cases:
      - name: teams-controller-in-production
        object: controller.yaml
        inventory: [namespace.yaml]
        assertions:
          - violations: "no"
      - name: root-copy-is-denied
        object: controller-root.yaml
        inventory: [namespace.yaml]
        assertions:
          - violations: "yes"
SUITE
  out="$(cd "$dir" && gator verify . </dev/null 2>&1)" || { printf '%s\n' "$out"; return 1; }
}

check_journey() {
  local doc="$ROOT/docs/team-tenancy.md" recipes missing=()
  [[ -f "$doc" ]] || { printf '%s is missing\n' "${doc#"$ROOT"/}"; return 1; }
  require_cmd just
  recipes=" $(just --justfile "$ROOT/justfile" --summary) "
  mapfile -t named < <(awk '/^## Team journey/ { on = 1; next } /^## / { on = 0 } on' "$doc" |
    grep -oE 'just [a-z][a-z0-9-]*' | awk '{ print $2 }' | sort -u)
  ((${#named[@]} > 0)) || { printf 'the "## Team journey" section of docs/team-tenancy.md names no recipe\n'; return 1; }
  for r in "${named[@]}"; do
    [[ "$recipes" == *" $r "* ]] || missing+=("$r")
  done
  ((${#missing[@]} == 0)) || { printf 'the team journey names recipes that do not exist: %s\n' "${missing[*]}"; return 1; }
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
