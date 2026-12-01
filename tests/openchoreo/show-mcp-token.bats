#!/usr/bin/env bats
# Tests for scripts/openchoreo/show-mcp-token.sh: the client secret reaches curl only in a
# 0600 config file, and the token is printed alone.

load ../helpers

setup() {
  common_setup
  mkdir -p "$XDG_STATE_HOME/oss-platform" "$BATS_TEST_TMPDIR/seen"
  printf 'apiVersion: v1\nkind: Config\n' >"$XDG_STATE_HOME/oss-platform/kubeconfig"
  export SECRET="s3cr3t-Value_for-the-mcp-client-0123456789" SEEN="$BATS_TEST_TMPDIR/seen"
  fake kubectl 'case "$*" in
  "config current-context") echo k3d-oss-platform ;;
  "get --raw /readyz"*) echo ok ;;
  "get nodes -o name"*) echo node/k3d-oss-platform-server-0 ;;
  *"get secret openchoreo-credentials -o json")
    printf "{\"data\":{\"service-mcp-client-secret\":\"%s\"}}" "$(printf %s "$SECRET" | base64 -w0)" ;;
esac'
  # fake curl: keep a copy of the -K file and its mode, answer with a token
  fake curl 'while (($#)); do if [[ "$1" == -K ]]; then cp "$2" "$SEEN/config"; stat -c %a "$2" >"$SEEN/mode"; shift; fi; shift; done
printf "{\"access_token\":\"%s\",\"expires_in\":3600}" "${FAKE_TOKEN:-eyJ.token.sig}"'
}

@test "prints the token alone and keeps the secret out of every argument" {
  run "$REPO_ROOT/scripts/openchoreo/show-mcp-token.sh"
  [ "$status" -eq 0 ]
  [ "$output" = "eyJ.token.sig" ]
  run ! grep -qF "$SECRET" "$CALLS"
  grep -qF "user = \"service_mcp_client:$SECRET\"" "$SEEN/config"
  [ "$(cat "$SEEN/mode")" = 600 ]
  grep -q 'grant_type=client_credentials http://thunder.openchoreo.localhost:8180/oauth2/token' "$CALLS"
}

@test "a refused client fails with ThunderID's reason" {
  fake curl 'printf "{\"error\":\"invalid_client\",\"error_description\":\"client authentication failed\"}"'
  run "$REPO_ROOT/scripts/openchoreo/show-mcp-token.sh"
  [ "$status" -ne 0 ]
  [[ "$output" == *"ThunderID refused the service MCP client: client authentication failed"* ]]
}

@test "arguments are refused" {
  run "$REPO_ROOT/scripts/openchoreo/show-mcp-token.sh" --resource x
  [ "$status" -ne 0 ]
  [[ "$output" == *"usage: show-mcp-token.sh"* ]]
}
