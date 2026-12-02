#!/usr/bin/env bats
# Tests for scripts/runtime-security/uninstall-falco.sh (task 4.6): it removes the release, then
# falco-test and falco-system; with nothing installed it changes nothing.
# covers: scripts/runtime-security/uninstall-falco.sh

load ../helpers
load fixture

setup() {
  rs_recipe_setup
}

@test "uninstall removes the release, then falco-test and falco-system" {
  export FAKE_NAMESPACES="falco-test falco-system"
  fake helm
  run "$REPO_ROOT/scripts/runtime-security/uninstall-falco.sh"
  [ "$status" -eq 0 ]
  grep -qxF "helm uninstall falco --namespace falco-system --wait --timeout 300s" "$CALLS"
  [ "$(grep '^kubectl delete namespace' "$CALLS" | cut -d' ' -f4)" = "$(printf 'falco-test\nfalco-system')" ]
}

@test "uninstall with nothing installed changes nothing" {
  export FAKE_HELM_STATUS=1
  fake helm
  run "$REPO_ROOT/scripts/runtime-security/uninstall-falco.sh"
  [ "$status" -eq 0 ]
  [[ "$output" == *"no release falco in falco-system"* ]]
  run ! grep -qE '^helm uninstall|^kubectl delete' "$CALLS"
}
