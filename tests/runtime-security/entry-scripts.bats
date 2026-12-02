#!/usr/bin/env bats
# Tests for the runtime-security recipes' entry scripts (task 4.6): uninstall removes the release
# and the namespaces.
# covers: scripts/runtime-security/uninstall-falco.sh

load ../helpers
load fixture

setup() {
  rs_setup
  rs_versions
  fake docker
  fake script
  fake yq
  export FAKE_LOG="$REPO_ROOT/tests/runtime-security/fixtures/falco-log.txt"
  fake kubectl '
case "$*" in
  "config current-context") echo k3d-oss-platform ;;
  "get --raw /readyz"*) echo ok ;;
  "get nodes -o name"*) echo node/k3d-oss-platform-server-0 ;;
  *" logs "*) cat "$FAKE_LOG" ;;
  "get namespace "*) [[ " ${FAKE_NAMESPACES:-} " == *" $3 "* ]] ;;
esac'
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
