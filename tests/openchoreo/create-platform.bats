#!/usr/bin/env bats
# Tests for scripts/openchoreo/create-platform.sh: the bring-up runs the cluster first, then
# each layer's install, and stops at the first failure. The steps are replaced by stubs in a
# copy of the tree.

load ../helpers

setup() {
  common_setup
  COPY="$BATS_TEST_TMPDIR/tree"
  mkdir -p "$COPY/scripts/lib" "$COPY/scripts/foundation" "$COPY/scripts/openchoreo" "$COPY/scripts/policies" \
    "$COPY/scripts/observability" "$COPY/scripts/progressive-delivery" "$COPY/scripts/runtime-security" \
    "$COPY/scripts/team-tenancy"
  cp "$REPO_ROOT/scripts/lib/common.sh" "$COPY/scripts/lib/"
  cp "$REPO_ROOT/scripts/openchoreo/create-platform.sh" "$COPY/scripts/openchoreo/"
  for step in foundation/create-cluster openchoreo/install-openchoreo policies/install-gatekeeper policies/apply-policies \
    runtime-security/install-falco observability/install-observability progressive-delivery/install-progressive-delivery \
    team-tenancy/seed-teams; do
    var="${step##*/}"
    printf '#!/usr/bin/env bash\necho "%s VERIFY_ROWS=${VERIFY_ROWS-unset}" >>"%s"\nexit "${FAIL_%s:-0}"\n' \
      "$step" "$CALLS" "${var//-/_}" >"$COPY/scripts/$step.sh"
    chmod +x "$COPY/scripts/$step.sh"
  done
}

@test "the cluster is created before OpenChoreo is installed, then Gatekeeper, the policies, Falco, observability, Falco again, delivery and the teams" {
  run "$COPY/scripts/openchoreo/create-platform.sh"
  [ "$status" -eq 0 ]
  [ "$(cat "$CALLS")" = "$(printf 'foundation/create-cluster VERIFY_ROWS=\nopenchoreo/install-openchoreo VERIFY_ROWS=\npolicies/install-gatekeeper VERIFY_ROWS=\npolicies/apply-policies VERIFY_ROWS=\nruntime-security/install-falco VERIFY_ROWS=\nobservability/install-observability VERIFY_ROWS=\nruntime-security/install-falco VERIFY_ROWS=\nprogressive-delivery/install-progressive-delivery VERIFY_ROWS=\nteam-tenancy/seed-teams VERIFY_ROWS=')" ]
  [[ "$output" == *"==> create-cluster.sh"*"==> install-openchoreo.sh"*"==> install-gatekeeper.sh"*"==> apply-policies.sh"*"==> install-falco.sh"*"==> install-observability.sh"*"==> install-falco.sh"*"==> install-progressive-delivery.sh"*"==> seed-teams.sh"* ]]
}

@test "a failing Falco install stops the bring-up before observability" {
  export FAIL_install_falco=5
  run "$COPY/scripts/openchoreo/create-platform.sh"
  [ "$status" -eq 5 ]
  [ "$(tail -1 "$CALLS")" = "runtime-security/install-falco VERIFY_ROWS=" ]
  run ! grep -q observability "$CALLS"
}

@test "a failing Gatekeeper install stops the bring-up before the policies" {
  export FAIL_install_gatekeeper=4
  run "$COPY/scripts/openchoreo/create-platform.sh"
  [ "$status" -eq 4 ]
  [ "$(tail -1 "$CALLS")" = "policies/install-gatekeeper VERIFY_ROWS=" ]
}

@test "a failing step stops the rest with its status" {
  export FAIL_create_cluster=3
  run "$COPY/scripts/openchoreo/create-platform.sh"
  [ "$status" -eq 3 ]
  [ "$(cat "$CALLS")" = "foundation/create-cluster VERIFY_ROWS=" ]
}

@test "arguments are refused" {
  run "$COPY/scripts/openchoreo/create-platform.sh" now
  [ "$status" -ne 0 ]
  [ ! -s "$CALLS" ]
}
