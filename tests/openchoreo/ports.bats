#!/usr/bin/env bats
# The gateway rows of the port registry stay on 8180, 11080 and 19080 with their check URLs.

load ../helpers
load fixture

setup() {
  common_setup
  make_root
}

@test "the registry rows pass as committed" {
  run_checks ports
  [ "$status" -eq 0 ]
}

@test "a moved observer port fails and is named" {
  sed -i 's/^observer\t11080\t11080\t\(.*\)\t11080\t/observer\t11081\t11081\t\1\t11081\t/' "$ROOT_COPY/platform/foundation/ports.tsv"
  run_checks ports
  [ "$status" -ne 0 ]
  [[ "$output" == *"row observer is '11081 11081 11081"* ]]
}

@test "a missing portal check URL fails" {
  sed -i 's|\thttp://openchoreo.localhost:8180/$|\t-|' "$ROOT_COPY/platform/foundation/ports.tsv"
  run_checks ports
  [ "$status" -ne 0 ]
  [[ "$output" == *"row openchoreo is '8180 8180 8180 -'"* ]]
}

@test "the apps row keeps no check URL" {
  run awk -F'\t' '$1 == "apps" {print $9}' "$REPO_ROOT/platform/foundation/ports.tsv"
  [ "$output" = "-" ]
}

@test "open-portal forwards exactly 8180, 11080 and 19080, on 127.0.0.1 at both ends" {
  grep -qx '    @just open-tunnels openchoreo observer apps' "$REPO_ROOT/just/openchoreo.just"
  fake hostname
  run "$REPO_ROOT/scripts/foundation/open-tunnels.sh" --print openchoreo observer apps
  [ "$status" -eq 0 ]
  [ "$(grep -o -- '-L [^ ]*' <<<"$output" | tr '\n' ' ')" = "-L 127.0.0.1:8180:127.0.0.1:8180 -L 127.0.0.1:11080:127.0.0.1:11080 -L 127.0.0.1:19080:127.0.0.1:19080 " ]
}
