#!/usr/bin/env bats
# Tests for scripts/runtime-security/install-falco.sh against fake docker, helm and kubectl
# (tasks 4.2, 4.3 and 7.1): missing BTF, a wrong helm and a chart checksum mismatch each stop
# before any cluster call; forwarding on without the CRDs stops before Helm; auto and off decide
# the overlay; the install applies the namespace and the NetworkPolicy before Helm, pins every
# artefact and returns only once the new pod logged the platform rules.
# covers: scripts/runtime-security/install-falco.sh

load ../helpers
load fixture

setup() {
  rs_setup
  export KUBE_POLL_INTERVAL=0 RS_RULES_WAIT=0
  export OSS_CHART_CACHE="$BATS_TEST_TMPDIR/charts"
  mkdir -p "$OSS_CHART_CACHE"
  printf 'chart archive\n' >"$BATS_TEST_TMPDIR/chart.tgz"
  export FAKE_CHART="$BATS_TEST_TMPDIR/chart.tgz"
  FAKE_CHART_SUM="$(sha256sum "$FAKE_CHART" | cut -d' ' -f1)"
  export FAKE_CHART_SUM
  rs_versions
  export FAKE_HELM_VERSION=v4.3.2 FAKE_BTF_STATUS=0 FAKE_CRDS="servicemonitors.monitoring.coreos.com prometheusrules.monitoring.coreos.com"
  fake docker '
case "$1" in
  ps) echo k3d-oss-platform-server-0 ;;
  exec) exit "$FAKE_BTF_STATUS" ;;
esac'
  fake helm '
case "$1" in
  version) echo "$FAKE_HELM_VERSION" ;;
  pull) while (($#)); do if [[ "$1" == --destination ]]; then cp "$FAKE_CHART" "$2/falco-0.0.1.tgz"; fi; shift; done ;;
esac'
  fake kubectl '
case "$*" in
  "config current-context") echo k3d-oss-platform ;;
  "get --raw /readyz"*) echo ok ;;
  "get nodes -o name"*) echo node/k3d-oss-platform-server-0 ;;
  "get crd "*) [[ " $FAKE_CRDS " == *" $3 "* ]] ;;
  *"get daemonset falco -o json") echo "{\"spec\":{\"template\":{\"metadata\":{\"annotations\":{\"checksum/rules\":\"new\"}}}}}" ;;
  *"get pods -l"*) echo "{\"items\":[{\"metadata\":{\"name\":\"falco-old\",\"annotations\":{\"checksum/rules\":\"old\"},\"deletionTimestamp\":\"x\"}},{\"metadata\":{\"name\":\"falco-new\",\"annotations\":{\"checksum/rules\":\"new\"}}}]}" ;;
  *"logs falco-new -c falco")
    echo "Loading rules from:"
    if [[ -z "${FAKE_NO_RULES_LINE:-}" ]]; then echo "   /etc/falco/rules.d/oss-platform-rules.yaml | schema validation: ok"; fi ;;
esac'
}

install() {
  run "$REPO_ROOT/scripts/runtime-security/install-falco.sh" "$@"
}

@test "a fresh install applies the namespace and NetworkPolicy, then upgrades from the verified archive with every pin" {
  install
  [ "$status" -eq 0 ]
  b="$(rs_hex b)" c="$(rs_hex c)" d="$(rs_hex d)" e="$(rs_hex e)" one="$(rs_hex 1)"
  upgrade="$(grep '^helm upgrade' "$CALLS")"
  [ "$upgrade" = "helm upgrade --install falco $OSS_CHART_CACHE/falco-0.0.1.tgz --namespace falco-system --values $REPO_ROOT/platform/runtime-security/falco/values.yaml --values $REPO_ROOT/platform/runtime-security/falco/values-forwarding.yaml --set-string image.tag=0.0.2@sha256:$b --set-string falcoctl.image.tag=0.0.3@sha256:$c --set-string falcosidekick.image.tag=0.0.4@sha256:$d --set-json falcoctl.config.artifact.install.refs=[\"ghcr.io/example/rules/falco-rules:0.0.5@sha256:$e\"] --set-json falcoctl.config.artifact.follow.refs=[\"ghcr.io/example/rules/falco-rules:0.0.5@sha256:$e\"] --set-string collectors.containerEngine.pluginRef=ghcr.io/example/plugins/plugin/container:0.0.6@sha256:$one --set-file customRules.oss-platform-rules\\.yaml=$REPO_ROOT/platform/runtime-security/falco/rules/oss-platform-rules.yaml" ]
  [[ "$upgrade" != *--wait* && "$upgrade" != *--create-namespace* ]]
  grep -q "^helm pull falco --repo https://charts.example.test/falco --version 0.0.1 --destination " "$CALLS"
  line() { grep -nF -- "$1" "$CALLS" | head -1 | cut -d: -f1; }
  ns="$(line "kubectl apply -f $REPO_ROOT/platform/runtime-security/namespace.yaml")"
  netpol="$(line "kubectl apply -f $REPO_ROOT/platform/runtime-security/networkpolicy-falcosidekick.yaml")"
  helm="$(line "helm upgrade")"
  ds="$(line "kubectl -n falco-system rollout status daemonset/falco --timeout=300s")"
  sk="$(line "kubectl -n falco-system rollout status deployment/falco-falcosidekick --timeout=300s")"
  [[ -n "$ns" && -n "$netpol" && -n "$helm" && -n "$ds" && -n "$sk" ]]
  ((ns < netpol && netpol < helm && helm < ds && ds < sk))
  [[ "$output" == *"falco-new: /etc/falco/rules.d/oss-platform-rules.yaml | schema validation: ok"* ]]
}

@test "missing BTF stops before any Kubernetes API or Helm call" {
  export FAKE_BTF_STATUS=1
  install
  [ "$status" -ne 0 ]
  [[ "$output" == *"/sys/kernel/btf/vmlinux is not readable in the k3d node container k3d-oss-platform-server-0"* ]]
  [[ "$output" == *"needs a kernel built with BTF"* ]]
  run ! grep -qE '^(kubectl|helm)' "$CALLS"
}

@test "a helm other than the pinned one stops before the chart and the cluster" {
  export FAKE_HELM_VERSION=v4.3.0
  install
  [ "$status" -ne 0 ]
  [[ "$output" == *"helm reports 'v4.3.0', not the pinned 4.3.2; run \`just setup-server\`"* ]]
  run ! grep -qE '^kubectl|^helm (pull|upgrade)' "$CALLS"
}

@test "a chart checksum mismatch names both checksums, deletes the archive and changes nothing" {
  printf 'tampered\n' >"$OSS_CHART_CACHE/falco-0.0.1.tgz"
  actual="$(sha256sum "$OSS_CHART_CACHE/falco-0.0.1.tgz" | cut -d' ' -f1)"
  install
  [ "$status" -ne 0 ]
  [[ "$output" == *"checksum mismatch for chart falco 0.0.1: expected $FAKE_CHART_SUM, got $actual"* ]]
  [ ! -e "$OSS_CHART_CACHE/falco-0.0.1.tgz" ]
  run ! grep -qE '^kubectl|^helm upgrade' "$CALLS"
}

@test "forwarding on without the CRDs stops before Helm and names the CRD" {
  export FAKE_CRDS=""
  install --forwarding on
  [ "$status" -ne 0 ]
  [[ "$output" == *"CRD servicemonitors.monitoring.coreos.com is missing"* ]]
  run ! grep -qE '^helm upgrade|^kubectl apply' "$CALLS"
}

@test "forwarding auto without the CRDs installs without the overlay and says so" {
  export FAKE_CRDS=""
  install
  [ "$status" -eq 0 ]
  [[ "$output" == *"forwarding is off until the observability stack is installed"* ]]
  grep -q '^helm upgrade' "$CALLS"
  run ! grep -q 'values-forwarding.yaml' "$CALLS"
}

@test "forwarding auto with only one CRD stays off" {
  export FAKE_CRDS="servicemonitors.monitoring.coreos.com"
  install --forwarding=auto
  [ "$status" -eq 0 ]
  [[ "$output" == *"missing CRD prometheusrules.monitoring.coreos.com"* ]]
  run ! grep -q 'values-forwarding.yaml' "$CALLS"
}

@test "forwarding off leaves the overlay out even when the CRDs exist" {
  install --forwarding off
  [ "$status" -eq 0 ]
  run ! grep -q 'values-forwarding.yaml' "$CALLS"
  run ! grep -q '^kubectl get crd' "$CALLS"
}

@test "the install fails when the new pod never logs the platform rules" {
  export FAKE_NO_RULES_LINE=1
  install
  [ "$status" -ne 0 ]
  [[ "$output" == *"did not log '/etc/falco/rules.d/oss-platform-rules.yaml | schema validation: ok' within 0s"* ]]
}

@test "an unknown mode or argument is refused before anything runs" {
  install --forwarding maybe
  [ "$status" -eq 2 ]
  [[ "$output" == *"unknown forwarding mode 'maybe'"* ]]
  install --now
  [ "$status" -eq 2 ]
  [ ! -s "$CALLS" ]
}
