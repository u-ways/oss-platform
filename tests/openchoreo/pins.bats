#!/usr/bin/env bats
# `just check` fails, naming the variable, on a missing or malformed pin of the OpenChoreo
# core, or a second HELM_VERSION (spec: Pinned OpenChoreo release and dependencies).

load ../helpers
load fixture

setup() {
  common_setup
  make_root
}

@test "the pins pass as committed" {
  run_checks pins
  [ "$status" -eq 0 ]
}

@test "a missing chart checksum fails and is named" {
  sed -i '/^OPENCHOREO_DP_CHART_SHA256=/d' "$ROOT_COPY/versions.env"
  run_checks pins
  [ "$status" -ne 0 ]
  [[ "$output" == *"OPENCHOREO_DP_CHART_SHA256 is missing from versions.env"* ]]
}

@test "a missing Gateway API checksum fails and is named" {
  sed -i '/^GATEWAY_CRDS_SHA256=/d' "$ROOT_COPY/versions.env"
  run_checks pins
  [ "$status" -ne 0 ]
  [[ "$output" == *"GATEWAY_CRDS_SHA256 is missing"* ]]
}

@test "a version with a leading v fails and is named" {
  sed -i 's/^KGATEWAY_VERSION=.*/KGATEWAY_VERSION=v2.3.11/' "$ROOT_COPY/versions.env"
  run_checks pins
  [ "$status" -ne 0 ]
  [[ "$output" == *"KGATEWAY_VERSION is 'v2.3.11', not a bare N.N.N version"* ]]
}

@test "a short checksum fails and is named" {
  sed -i 's/^THUNDERID_CHART_SHA256=.*/THUNDERID_CHART_SHA256=abc123/' "$ROOT_COPY/versions.env"
  run_checks pins
  [ "$status" -ne 0 ]
  [[ "$output" == *"THUNDERID_CHART_SHA256 is not 64 lower-case hexadecimal characters"* ]]
}

@test "a second HELM_VERSION fails and is named" {
  printf 'HELM_VERSION=3.19.0\n' >>"$ROOT_COPY/versions.env"
  run_checks pins
  [ "$status" -ne 0 ]
  [[ "$output" == *"HELM_VERSION appears 2 times in versions.env"* ]]
}
