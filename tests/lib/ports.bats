#!/usr/bin/env bats
# Tests for scripts/lib/ports.sh, the port registry parser.

load ../helpers

setup() {
  common_setup
  # shellcheck source=scripts/lib/common.sh
  source "$REPO_ROOT/scripts/lib/common.sh"
  # shellcheck source=scripts/lib/ports.sh
  source "$REPO_ROOT/scripts/lib/ports.sh"
  export OSS_PLATFORM_PORTS_FILE="$BATS_TEST_TMPDIR/ports.tsv"
  printf '# name\tserver\tnode\tkind\tworkstation\tdefault\towner\turl\tcheck\n\n' >"$OSS_PLATFORM_PORTS_FILE"
  row api 6550 6443 kube-api - no add-platform-foundation https://127.0.0.1:6550 -
  row web 8180 8180 loadbalancer 8180 yes add-openchoreo-core http://openchoreo.localhost:8180 -
  row ui 3000 30030 nodeport 3000 yes add-observability http://localhost:3000 http://localhost:3000/api/health
  row probe 30000 30000 nodeport 30000 no add-platform-foundation http://127.0.0.1:30000/healthz -
}

# row <nine fields>: append one tab-separated row to the scratch registry
row() {
  local IFS=$'\t'
  printf '%s\n' "$*" >>"$OSS_PLATFORM_PORTS_FILE"
}

@test "ports_load skips comments and blank lines and keeps every row" {
  ports_load
  [ "${#PORTS_ROWS[@]}" -eq 4 ]
  run ports_names
  [ "$output" = "$(printf 'api\nweb\nui\nprobe')" ]
}

@test "ports_rows and ports_names filter by kind" {
  ports_load
  run ports_names nodeport
  [ "$output" = "$(printf 'ui\nprobe')" ]
  run ports_names loadbalancer nodeport
  [ "$output" = "$(printf 'web\nui\nprobe')" ]
  run ports_rows kube-api
  [ "$output" = "$(printf 'api\t6550\t6443\tkube-api\t-\tno\tadd-platform-foundation\thttps://127.0.0.1:6550\t-')" ]
}

@test "ports_field prints one column of a named row and fails for an unknown name" {
  ports_load
  run ports_field ui node
  [ "$output" = 30030 ]
  run ports_field ui check
  [ "$output" = "http://localhost:3000/api/health" ]
  run ports_field nonesuch server
  [ "$status" -eq 1 ]
  [[ "$output" == *"no port registry row named nonesuch"* ]]
  run ports_field ui colour
  [ "$status" -eq 1 ]
}

@test "ports_default_names lists the rows marked yes" {
  ports_load
  run ports_default_names
  [ "$output" = "$(printf 'web\nui')" ]
}

@test "a row without nine fields is named with its line number" {
  printf 'short\t1\t2\n' >>"$OSS_PLATFORM_PORTS_FILE"
  run ports_load
  [ "$status" -eq 1 ]
  [[ "$output" == *"ports.tsv:7: expected 9 tab-separated fields"*"found 3"* ]]
}

@test "an empty field counts as malformed" {
  printf 'gap\t1\t\tnodeport\t-\tno\tx\thttp://x\t-\n' >>"$OSS_PLATFORM_PORTS_FILE"
  run ports_load
  [ "$status" -eq 1 ]
  [[ "$output" == *"ports.tsv:7: expected 9 tab-separated fields"* ]]
}

@test "a missing registry fails clearly" {
  rm "$OSS_PLATFORM_PORTS_FILE"
  run ports_load
  [ "$status" -eq 1 ]
  [[ "$output" == *"the port registry is missing"* ]]
}

@test "ports_reserved defaults to the workstation's list and honours the override" {
  run ports_reserved
  [ "$(printf '%s' "$output" | tr '\n' ' ')" = "8080 8085 18080 18888 2222 4317 4318 3333 631" ]
  OSS_WORKSTATION_RESERVED_PORTS="3000,4000 5000" run ports_reserved
  [ "$output" = "$(printf '3000\n4000\n5000')" ]
}

@test "ports_url_host strips the scheme, port and path" {
  run ports_url_host "http://*.openchoreoapis.localhost:19080"
  [ "$output" = "*.openchoreoapis.localhost" ]
  run ports_url_host "http://localhost:3100/rollouts"
  [ "$output" = "localhost" ]
  run ports_url_host "https://openchoreo.localhost/path"
  [ "$output" = "openchoreo.localhost" ]
}

@test "the repository's registry loads with nine fields on every row" {
  unset OSS_PLATFORM_PORTS_FILE
  ports_load
  [ "${#PORTS_ROWS[@]}" -ge 10 ]
  run ports_field openchoreo server
  [ "$output" = 8180 ]
}
