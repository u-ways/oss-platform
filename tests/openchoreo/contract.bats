#!/usr/bin/env bats
# The namespace and label contract file has its shape, and scripts/lib/kube.sh agrees with it
# (spec: Namespace and label contract).

load ../helpers
load fixture

setup() {
  common_setup
  make_root
  CONTRACT="$ROOT_COPY/platform/openchoreo/namespaces.yaml"
}

@test "the contract passes as committed" {
  run_checks contract
  [ "$status" -eq 0 ]
}

@test "the system namespaces include every namespace the layer installs into" {
  for ns in oss-platform-system cert-manager external-secrets openbao thunder openchoreo-control-plane openchoreo-data-plane openchoreo-observability-plane; do
    yq -e ".systemNamespaces[] | select(. == \"$ns\")" "$CONTRACT" >/dev/null
  done
  run bash -c "source '$REPO_ROOT/scripts/lib/common.sh'; source '$REPO_ROOT/scripts/openchoreo/lib.sh'; oc_releases | awk '{print \$2}' | sort -u"
  for ns in $output; do
    yq -e ".systemNamespaces[] | select(. == \"$ns\")" "$CONTRACT" >/dev/null
  done
}

@test "a missing key fails and is named" {
  yq -i 'del(.verificationNamespaces)' "$CONTRACT"
  run_checks contract
  [ "$status" -ne 0 ]
  [[ "$output" == *"namespaces.yaml has no .verificationNamespaces.label"* ]]
}

@test "a pattern that would match stray namespaces fails" {
  yq -i '.environmentNamespaces.namePattern = ".*"' "$CONTRACT"
  run_checks contract
  [ "$status" -ne 0 ]
  [[ "$output" == *"namePattern matches stray-test"* ]]
}

@test "kube.sh drifting from the contract fails and is named" {
  sed -i 's/^\(  VERIFY_NAMESPACE_LABEL=\).*/\1oss-platform.dev\/verification/' "$ROOT_COPY/scripts/lib/kube.sh"
  run_checks contract
  [ "$status" -ne 0 ]
  [[ "$output" == *"VERIFY_NAMESPACE_LABEL in scripts/lib/kube.sh is 'oss-platform.dev/verification'"* ]]
}

@test "the excluded pods pattern matches the metrics module's pods and nothing of this layer" {
  regex="$(yq -r '.excludedPods.nameRegex' "$CONTRACT")"
  for pod in prometheus-openchoreo-observability-0 alertmanager-openchoreo-observability-0 \
    prometheus-operator-6d8f9c7b5-x2x9k kube-state-metrics-7c9f8d6b4-abcde metrics-adapter-prometheus-5f6d7c8b9-q1w2e; do
    [[ "$pod" =~ $regex ]]
  done
  for pod in opensearch-master-0 observer-65b9b7896-f6hs6 opentelemetry-collector-5f5995f84d-phb8b fluent-bit-j2fhx; do
    [[ ! "$pod" =~ $regex ]]
  done
}
