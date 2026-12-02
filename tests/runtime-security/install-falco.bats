#!/usr/bin/env bats
# Tests for scripts/runtime-security/install-falco.sh against fake docker, helm and kubectl
# (tasks 4.2, 4.3, 4.5 and 7.1): missing BTF, a wrong helm and a chart checksum mismatch each stop
# before any cluster call; forwarding on without the CRDs stops before Helm; auto and off decide
# the overlay; the install applies the namespace and both NetworkPolicies before Helm, pins every
# artefact and returns only once the new pod logged the platform rules, also when a long log
# follows the line; a pod that was already there is judged without its log, by the template's
# annotations, its readiness and the rules ConfigMap.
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
  export FAKE_UPGRADED="$BATS_TEST_TMPDIR/upgraded" FAKE_FALCO_LOG="$BATS_TEST_TMPDIR/falco.log"
  printf 'Loading rules from:\n   /etc/falco/rules.d/oss-platform-rules.yaml | schema validation: ok\n' >"$FAKE_FALCO_LOG"
  # Before the upgrade the cluster runs pod falco-old (uid u-old) from an older template; after it,
  # falco-old is being deleted and falco-new (uid u-new) carries the template's annotations. With
  # FAKE_UNCHANGED set, falco-old already carries them and stays.
  pods_json "$BATS_TEST_TMPDIR/pods-before.json" '[{"name": "falco-old", "uid": "u-old", "rules": "old", "art": "a-old"}]'
  pods_json "$BATS_TEST_TMPDIR/pods-after.json" '[{"name": "falco-old", "uid": "u-old", "rules": "old", "art": "a-old", "deleting": true},
    {"name": "falco-new", "uid": "u-new", "rules": "new", "art": "a-new"}]'
  pods_json "$BATS_TEST_TMPDIR/pods-unchanged.json" '[{"name": "falco-old", "uid": "u-old", "rules": "new", "art": "a-new"}]'
  jq -n --rawfile rules "$REPO_ROOT/platform/runtime-security/falco/rules/oss-platform-rules.yaml" \
    '{data: {"oss-platform-rules.yaml": $rules}}' >"$BATS_TEST_TMPDIR/configmap.json"
  fake docker '
case "$1" in
  ps) echo k3d-oss-platform-server-0 ;;
  exec) exit "$FAKE_BTF_STATUS" ;;
esac'
  fake helm '
case "$1" in
  version) echo "$FAKE_HELM_VERSION" ;;
  pull) while (($#)); do if [[ "$1" == --destination ]]; then cp "$FAKE_CHART" "$2/falco-0.0.1.tgz"; fi; shift; done ;;
  upgrade) touch "$FAKE_UPGRADED" ;;
esac'
  fake kubectl '
case "$*" in
  "config current-context") echo k3d-oss-platform ;;
  "get --raw /readyz"*) echo ok ;;
  "get nodes -o name"*) echo node/k3d-oss-platform-server-0 ;;
  "get crd "*) [[ " $FAKE_CRDS " == *" $3 "* ]] ;;
  *"get daemonset falco -o json") echo "{\"spec\":{\"template\":{\"metadata\":{\"annotations\":{\"checksum/rules\":\"new\",\"oss-platform.dev/artifacts\":\"a-new\"}}}}}" ;;
  *"get pods -l"*)
    if [[ -n "${FAKE_UNCHANGED:-}" ]]; then cat "$BATS_TEST_TMPDIR/pods-unchanged.json"
    elif [[ -e "$FAKE_UPGRADED" ]]; then cat "$BATS_TEST_TMPDIR/pods-after.json"
    else cat "$BATS_TEST_TMPDIR/pods-before.json"; fi ;;
  *"get configmap falco-rules -o json") cat "$BATS_TEST_TMPDIR/configmap.json" ;;
  *"logs falco-new -c falco") cat "$FAKE_FALCO_LOG" ;;
  *" logs "*) echo "Loading rules from:" ;;
esac'
}

# pods_json <file> <pods>: a pod list from [{name, uid, rules, art, deleting}]
pods_json() {
  jq -n --argjson pods "$2" '{items: [$pods[] | {
    metadata: ({name, uid, annotations: {"checksum/rules": .rules, "oss-platform.dev/artifacts": .art}}
      + (if .deleting then {deletionTimestamp: "2099-12-02T02:00:00Z"} else {} end)),
    status: {conditions: [{type: "Ready", status: (.ready // "True")}]}}]}' >"$1"
}

install() {
  run "$REPO_ROOT/scripts/runtime-security/install-falco.sh" "$@"
}

@test "a fresh install applies the namespace and both NetworkPolicies, then upgrades from the verified archive with every pin" {
  install
  [ "$status" -eq 0 ]
  b="$(rs_hex b)" c="$(rs_hex c)" d="$(rs_hex d)" e="$(rs_hex e)" one="$(rs_hex 1)"
  art="$(printf '%s\n' "ghcr.io/example/rules/falco-rules:0.0.5@sha256:$e" "ghcr.io/example/plugins/plugin/container:0.0.6@sha256:$one" | sha256sum | cut -c1-64)"
  upgrade="$(grep '^helm upgrade' "$CALLS")"
  [ "$upgrade" = "helm upgrade --install falco $OSS_CHART_CACHE/falco-0.0.1.tgz --namespace falco-system --values $REPO_ROOT/platform/runtime-security/falco/values.yaml --values $REPO_ROOT/platform/runtime-security/falco/values-forwarding.yaml --set-string image.tag=0.0.2@sha256:$b --set-string falcoctl.image.tag=0.0.3@sha256:$c --set-string falcosidekick.image.tag=0.0.4@sha256:$d --set-json falcoctl.config.artifact.install.refs=[\"ghcr.io/example/rules/falco-rules:0.0.5@sha256:$e\"] --set-json falcoctl.config.artifact.follow.refs=[\"ghcr.io/example/rules/falco-rules:0.0.5@sha256:$e\"] --set-string collectors.containerEngine.pluginRef=ghcr.io/example/plugins/plugin/container:0.0.6@sha256:$one --set-file customRules.oss-platform-rules\\.yaml=$REPO_ROOT/platform/runtime-security/falco/rules/oss-platform-rules.yaml --set-string podAnnotations.oss-platform\\.dev/artifacts=$art" ]
  [[ "$upgrade" != *--wait* && "$upgrade" != *--create-namespace* ]]
  grep -q "^helm pull falco --repo https://charts.example.test/falco --version 0.0.1 --destination " "$CALLS"
  line() { grep -nF -- "$1" "$CALLS" | head -1 | cut -d: -f1; }
  ns="$(line "kubectl apply -f $REPO_ROOT/platform/runtime-security/namespace.yaml")"
  falco="$(line "kubectl apply -f $REPO_ROOT/platform/runtime-security/networkpolicy-falco.yaml")"
  netpol="$(line "kubectl apply -f $REPO_ROOT/platform/runtime-security/networkpolicy-falcosidekick.yaml")"
  pods="$(line "kubectl -n falco-system get pods -l")"
  helm="$(line "helm upgrade")"
  ds="$(line "kubectl -n falco-system rollout status daemonset/falco --timeout=300s")"
  sk="$(line "kubectl -n falco-system rollout status deployment/falco-falcosidekick --timeout=300s")"
  [[ -n "$ns" && -n "$falco" && -n "$netpol" && -n "$pods" && -n "$helm" && -n "$ds" && -n "$sk" ]]
  ((ns < falco && falco < netpol && netpol < pods && pods < helm && helm < ds && ds < sk))
  [[ "$output" == *"falco-new: /etc/falco/rules.d/oss-platform-rules.yaml | schema validation: ok"* ]]
}

@test "a new pod's rules line is found although a long log follows it" {
  # 2 MB after the line: piped into grep -q under pipefail, the writer would die of SIGPIPE
  head -c 2000000 /dev/zero | tr '\0' 'x' | fold -w 1000 >>"$FAKE_FALCO_LOG"
  [ "$(wc -c <"$FAKE_FALCO_LOG")" -gt 2000000 ]
  install
  [ "$status" -eq 0 ]
  [[ "$output" == *"falco-new: /etc/falco/rules.d/oss-platform-rules.yaml | schema validation: ok"* ]]
}

@test "an unchanged pod passes without its log: template annotations, Ready, and the rules ConfigMap" {
  export FAKE_UNCHANGED=1
  install
  [ "$status" -eq 0 ]
  [[ "$output" == *"falco-old: unchanged (template annotations, Ready, and the rules ConfigMap equals the repository file)"* ]]
  run ! grep -q ' logs ' "$CALLS"
}

@test "an unchanged pod fails when the rules ConfigMap differs from the repository file" {
  export FAKE_UNCHANGED=1
  printf '{"data":{"oss-platform-rules.yaml":"- list: stale\\n"}}\n' >"$BATS_TEST_TMPDIR/configmap.json"
  install
  [ "$status" -ne 0 ]
  [[ "$output" == *"oss-platform-rules.yaml in ConfigMap falco-system/falco-rules differs from $REPO_ROOT/platform/runtime-security/falco/rules/oss-platform-rules.yaml within 0s"* ]]
}

@test "an unchanged pod that is not Ready fails" {
  export FAKE_UNCHANGED=1
  pods_json "$BATS_TEST_TMPDIR/pods-unchanged.json" '[{"name": "falco-old", "uid": "u-old", "rules": "new", "art": "a-new", "ready": "False"}]'
  install
  [ "$status" -ne 0 ]
  [[ "$output" == *"the unchanged pod falco-old is not Ready within 0s"* ]]
}

@test "a pod with the old artefacts annotation is not taken for the current one" {
  pods_json "$BATS_TEST_TMPDIR/pods-after.json" '[{"name": "falco-new", "uid": "u-new", "rules": "new", "art": "a-old"}]'
  install
  [ "$status" -ne 0 ]
  [[ "$output" == *"no Falco pod carries the DaemonSet template's annotations within 0s"* ]]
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
  printf 'Loading rules from:\n' >"$FAKE_FALCO_LOG"
  install
  [ "$status" -ne 0 ]
  [[ "$output" == *"the new Falco pod falco-new did not log '/etc/falco/rules.d/oss-platform-rules.yaml | schema validation: ok' within 0s"* ]]
}

@test "an unknown mode or argument is refused before anything runs" {
  install --forwarding maybe
  [ "$status" -eq 2 ]
  [[ "$output" == *"unknown forwarding mode 'maybe'"* ]]
  install --now
  [ "$status" -eq 2 ]
  [ ! -s "$CALLS" ]
}
