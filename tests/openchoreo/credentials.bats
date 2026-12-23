#!/usr/bin/env bats
# Tests for scripts/openchoreo/credentials.py (design D6) and its entry point
# scripts/openchoreo/show-openchoreo-credentials.sh. A fake kubectl keeps the Secrets as JSON
# files: `get secret` reads them, `apply -f -` writes every Secret of the List it is sent.
# covers: scripts/openchoreo/show-openchoreo-credentials.sh

load ../helpers

setup() {
  common_setup
  STATE="$BATS_TEST_TMPDIR/state"
  mkdir -p "$STATE" "$XDG_STATE_HOME/oss-platform"
  printf 'apiVersion: v1\nkind: Config\n' >"$XDG_STATE_HOME/oss-platform/kubeconfig"
  export STATE
  fake kubectl 'case "$*" in
  "config current-context") echo k3d-oss-platform ;;
  "get --raw /readyz"*) echo ok ;;
  "get nodes -o name"*) echo node/k3d-oss-platform-server-0 ;;
  "-n "*" get secret "*" -o json")
    f="$STATE/$2_$5.json"
    [[ -f "$f" ]] || { echo "Error from server (NotFound): secrets \"$5\" not found" >&2; exit 1; }
    cat "$f" ;;
  "apply --server-side --field-manager=oss-platform -f -")
    printf "%s" "$FAKE_STDIN" | jq -c ".items[] | select(.kind == \"Secret\")" | while IFS= read -r s; do
      printf "%s" "$s" | jq . >"$STATE/$(jq -r .metadata.namespace <<<"$s")_$(jq -r .metadata.name <<<"$s").json"
    done
    echo "secret serverside-applied" ;;
  *) exit 1 ;;
esac'
  TOOL=(python3 "$REPO_ROOT/scripts/openchoreo/credentials.py")
}

# value <namespace> <secret> <key>: a stored value, decoded
value() {
  jq -r --arg k "$3" '.data[$k]' "$STATE/$1_$2.json" | base64 -d
}

@test "the first run creates the namespaces, the source Secret with every key and the derived Secrets" {
  run "${TOOL[@]}" ensure
  [ "$status" -eq 0 ]
  [[ "$output" == *"generated 14 key(s) in oss-platform-system/openchoreo-credentials"* ]]
  [ "$(jq '.data | length' "$STATE/oss-platform-system_openchoreo-credentials.json")" -eq 14 ]
  for s in thunder_thunder-bootstrap-secrets openchoreo-control-plane_backstage-secrets \
    openchoreo-observability-plane_opensearch-admin-credentials openchoreo-observability-plane_observer-secret; do
    [ -f "$STATE/$s.json" ]
    [ "$(jq -r '.metadata.annotations["oss-platform.dev/derived-from"]' "$STATE/$s.json")" = oss-platform-system/openchoreo-credentials ]
  done
  for ns in oss-platform-system thunder openchoreo-control-plane openchoreo-observability-plane; do
    jq -e --arg ns "$ns" '.items[] | select(.kind == "Namespace" and .metadata.name == $ns
      and .metadata.labels["app.kubernetes.io/managed-by"] == "oss-platform")' <<<"$(sed '/^---$/,$d' "$KUBECTL_STDIN_LOG")" >/dev/null
  done
}

@test "every value meets the strength rule and derived values equal their source" {
  "${TOOL[@]}" ensure >/dev/null
  for key in $(jq -r '.data | keys[]' "$STATE/oss-platform-system_openchoreo-credentials.json"); do
    v="$(value oss-platform-system openchoreo-credentials "$key")"
    [[ ${#v} -ge 32 && "$v" =~ [A-Z] && "$v" =~ [a-z] && "$v" =~ [0-9] && "$v" =~ [-_] && "$v" =~ ^[A-Za-z0-9_-]+$ ]]
  done
  [ "$(value thunder thunder-bootstrap-secrets OC_BACKSTAGE_CLIENT_SECRET)" = "$(value oss-platform-system openchoreo-credentials backstage-client-secret)" ]
  [ "$(value openchoreo-control-plane backstage-secrets client-secret)" = "$(value oss-platform-system openchoreo-credentials backstage-client-secret)" ]
  [ "$(value thunder thunder-bootstrap-secrets THUNDER_ADMIN_PASSWORD)" = "$(value oss-platform-system openchoreo-credentials thunder-console-admin-password)" ]
  [ "$(value openchoreo-observability-plane opensearch-admin-credentials password)" = "$(value oss-platform-system openchoreo-credentials opensearch-admin-password)" ]
  [ "$(value openchoreo-observability-plane opensearch-admin-credentials username)" = admin ]
  [ "$(value openchoreo-observability-plane observer-secret UID_RESOLVER_OAUTH_CLIENT_SECRET)" = "$(value oss-platform-system openchoreo-credentials observer-client-secret)" ]
}

@test "100 generated values all meet the strength rule" {
  run python3 -I -c '
import runpy, sys
m = runpy.run_path(sys.argv[1])
values = [m["generate"]() for _ in range(100)]
assert all(m["strong"](v) and len(v) >= 32 for v in values), "weak value"
assert len(set(values)) == 100, "repeated value"
print("ok")' "$REPO_ROOT/scripts/openchoreo/credentials.py"
  [ "$status" -eq 0 ]
  [ "$output" = ok ]
}

@test "a re-run adds a missing key and changes no other value" {
  "${TOOL[@]}" ensure >/dev/null
  before="$(jq -S '.data' "$STATE/oss-platform-system_openchoreo-credentials.json")"
  jq 'del(.data["observer-client-secret"])' "$STATE/oss-platform-system_openchoreo-credentials.json" >"$STATE/tmp" &&
    mv "$STATE/tmp" "$STATE/oss-platform-system_openchoreo-credentials.json"
  run "${TOOL[@]}" ensure
  [ "$status" -eq 0 ]
  [[ "$output" == *"generated 1 key(s)"*"observer-client-secret"* ]]
  after="$(jq -S '.data' "$STATE/oss-platform-system_openchoreo-credentials.json")"
  [ "$(jq -S 'del(.["observer-client-secret"])' <<<"$before")" = "$(jq -S 'del(.["observer-client-secret"])' <<<"$after")" ]
  [ "$(jq -r '.["observer-client-secret"]' <<<"$before")" != "$(jq -r '.["observer-client-secret"]' <<<"$after")" ]
}

@test "manifests carry data only, and an unchanged re-run sends the same bytes" {
  "${TOOL[@]}" ensure >/dev/null
  "${TOOL[@]}" ensure >"$BATS_TEST_TMPDIR/second.out"
  grep -q 'kept every key' "$BATS_TEST_TMPDIR/second.out"
  run grep -c stringData "$KUBECTL_STDIN_LOG"
  [ "$output" = 0 ]
  first="$(awk 'BEGIN{n=1} /^---$/{n++; next} n==1' "$KUBECTL_STDIN_LOG")"
  second="$(awk 'BEGIN{n=1} /^---$/{n++; next} n==2' "$KUBECTL_STDIN_LOG")"
  [ -n "$first" ]
  [ "$first" = "$second" ]
}

@test "no generated value reaches kubectl's arguments or the tool's output" {
  "${TOOL[@]}" ensure >"$BATS_TEST_TMPDIR/ensure.out"
  for key in $(jq -r '.data | keys[]' "$STATE/oss-platform-system_openchoreo-credentials.json"); do
    v="$(value oss-platform-system openchoreo-credentials "$key")"
    run grep -cF -- "$v" "$CALLS" "$BATS_TEST_TMPDIR/ensure.out"
    [[ "$output" != *":"[1-9]* ]]
  done
}

@test "a stored published default is refused without printing it" {
  "${TOOL[@]}" ensure >/dev/null
  published="$(awk '$1 == "secret" {print $2; exit}' "$REPO_ROOT/platform/openchoreo/published-defaults.txt")"
  jq --arg v "$(printf %s "$published" | base64 -w0)" '.data["user-sre-password"] = $v' \
    "$STATE/oss-platform-system_openchoreo-credentials.json" >"$STATE/tmp" && mv "$STATE/tmp" "$STATE/oss-platform-system_openchoreo-credentials.json"
  run "${TOOL[@]}" ensure
  [ "$status" -ne 0 ]
  [[ "$output" == *"key user-sre-password holds a published default"* ]]
  [[ "$output" != *"$published"* ]]
}

@test "get prints exactly one value" {
  "${TOOL[@]}" ensure >/dev/null
  run "${TOOL[@]}" get automation-client-secret
  [ "$status" -eq 0 ]
  [ "$output" = "$(value oss-platform-system openchoreo-credentials automation-client-secret)" ]
  run "${TOOL[@]}" get no-such-key
  [ "$status" -ne 0 ]
}

@test "show prints only the console and ThunderID console logins; --all adds every user" {
  "${TOOL[@]}" ensure >/dev/null
  run "${TOOL[@]}" show
  [ "$status" -eq 0 ]
  [[ "$output" == *"http://openchoreo.localhost:8180"* && "$output" == *"admin@openchoreo.dev"* ]]
  [[ "$output" == *"$(value oss-platform-system openchoreo-credentials user-admin-password)"* ]]
  [[ "$output" == *"$(value oss-platform-system openchoreo-credentials thunder-console-admin-password)"* ]]
  [[ "$output" != *"$(value oss-platform-system openchoreo-credentials user-developer-password)"* ]]
  [[ "$output" != *"$(value oss-platform-system openchoreo-credentials automation-client-secret)"* ]]
  run "${TOOL[@]}" show --all
  [[ "$output" == *"developer@openchoreo.dev"*"$(value oss-platform-system openchoreo-credentials user-developer-password)"* ]]
  [[ "$output" == *"sre@openchoreo.dev"* ]]
}

@test "check passes after ensure and names a derived value that drifted" {
  "${TOOL[@]}" ensure >/dev/null
  run "${TOOL[@]}" check
  [ "$status" -eq 0 ]
  jq '.data["client-secret"] = "ZHJpZnQ="' "$STATE/openchoreo-control-plane_backstage-secrets.json" >"$STATE/tmp" &&
    mv "$STATE/tmp" "$STATE/openchoreo-control-plane_backstage-secrets.json"
  run "${TOOL[@]}" check
  [ "$status" -ne 0 ]
  [[ "$output" == *"openchoreo-control-plane/backstage-secrets key client-secret differs from source key backstage-client-secret"* ]]
}

@test "check fails when ThunderID generated its own console password" {
  "${TOOL[@]}" ensure >/dev/null
  printf '{"data":{"password":"eA=="}}' >"$STATE/thunder_thunder-admin-credentials.json"
  run "${TOOL[@]}" check
  [ "$status" -ne 0 ]
  [[ "$output" == *"thunder/thunder-admin-credentials exists"* ]]
}

@test "the recipe's entry point checks the cluster, then shows the logins" {
  "${TOOL[@]}" ensure >/dev/null
  run "$REPO_ROOT/scripts/openchoreo/show-openchoreo-credentials.sh"
  [ "$status" -eq 0 ]
  [[ "$output" == *"admin@openchoreo.dev"* ]]
  grep -q '^kubectl get --raw /readyz' "$CALLS"
  run "$REPO_ROOT/scripts/openchoreo/show-openchoreo-credentials.sh" --everything
  [ "$status" -ne 0 ]
  [[ "$output" == *"usage: show-openchoreo-credentials.sh [--all]"* ]]
}

@test "core credential reconciliation preserves optional receipt material without displaying or distributing it" {
  "${TOOL[@]}" ensure >/dev/null
  source_file="$STATE/oss-platform-system_openchoreo-credentials.json"
  jq '.data["receipt-queue-tls"] = ("synthetic-receipt-material" | @base64)' "$source_file" >"$STATE/tmp"
  mv "$STATE/tmp" "$source_file"
  run "${TOOL[@]}" ensure
  [ "$status" -eq 0 ]
  [[ "$output" != *'synthetic-receipt-material'* ]]
  [ "$(value oss-platform-system openchoreo-credentials receipt-queue-tls)" = synthetic-receipt-material ]
  [ "$(grep -l 'receipt-queue-tls' "$STATE/"*.json)" = "$source_file" ]
  run "${TOOL[@]}" show --all
  [ "$status" -eq 0 ]
  [[ "$output" != *'synthetic-receipt-material'* ]]
}
