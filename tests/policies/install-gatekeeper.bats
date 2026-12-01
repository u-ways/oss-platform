#!/usr/bin/env bats
# Tests for scripts/policies/install-gatekeeper.sh against fake helm and kubectl: the chart is
# verified before any cluster call, Helm is skipped only for a deployed release with the same
# chart and values, a pending release is recovered first (the fake refuses to upgrade it, as Helm
# does), and the ignore label, Config and webhook checks run on every path.

load ../helpers

setup() {
  common_setup
  export KUBE_POLL_INTERVAL=0 GK_ENDPOINT_SECONDS=0
  mkdir -p "$XDG_STATE_HOME/oss-platform"
  printf 'apiVersion: v1\nkind: Config\n' >"$XDG_STATE_HOME/oss-platform/kubeconfig"
  export OSS_CHART_CACHE="$BATS_TEST_TMPDIR/charts"
  mkdir -p "$OSS_CHART_CACHE"
  printf 'chart archive\n' >"$BATS_TEST_TMPDIR/chart.tgz"
  SUM="$(sha256sum "$BATS_TEST_TMPDIR/chart.tgz" | cut -d' ' -f1)"
  export OSS_PLATFORM_VERSIONS_FILE="$BATS_TEST_TMPDIR/versions.env"
  cat >"$OSS_PLATFORM_VERSIONS_FILE" <<EOF
GATEKEEPER_VERSION=3.23.1
GATEKEEPER_CHART_REPO=https://charts.example.test/gatekeeper
GATEKEEPER_CHART_SHA256=$SUM
GATEKEEPER_IMAGE_DIGEST=sha256:$(printf 'a%.0s' {1..64})
GATEKEEPER_CRDS_IMAGE_DIGEST=sha256:$(printf 'b%.0s' {1..64})
GATEKEEPER_PROBE_IMAGE_VERSION=8.20.0
GATEKEEPER_PROBE_IMAGE_DIGEST=sha256:$(printf 'c%.0s' {1..64})
EOF
  export FAKE_CHART="$BATS_TEST_TMPDIR/chart.tgz"
  # helm: pull copies the fake chart; get metadata/values and history answer from
  # FAKE_HELM_META/VALUES/HISTORY. A rollback leaves the release deployed and an uninstall
  # removes it ($HELM_STATE); an upgrade of a pending release fails as Helm 4.3 fails it.
  export HELM_STATE="$BATS_TEST_TMPDIR/helm-state"
  fake helm '
meta="${FAKE_HELM_META:-}"
state="$(cat "$HELM_STATE" 2>/dev/null || true)"
case "$state" in
  uninstalled) meta="" ;;
  deployed) meta="$(jq -c ".status = \"deployed\"" <<<"$meta")" ;;
esac
case "$1 $2" in
  "pull gatekeeper")
    while (($#)); do if [[ "$1" == --destination ]]; then cp "$FAKE_CHART" "$2/gatekeeper-3.23.1.tgz"; fi; shift; done ;;
  "get metadata")
    if [[ -z "$meta" ]]; then echo "Error: release: not found" >&2; exit 1; fi
    printf "%s\n" "$meta" ;;
  "get values") printf "%s\n" "${FAKE_HELM_VALUES:-null}" ;;
  "history gatekeeper") printf "%s\n" "${FAKE_HELM_HISTORY:-[]}" ;;
  "rollback gatekeeper")
    [[ "${FAKE_HELM_ROLLBACK_STATUS:-0}" == 0 ]] || exit "$FAKE_HELM_ROLLBACK_STATUS"
    echo deployed >"$HELM_STATE" ;;
  "uninstall gatekeeper") echo uninstalled >"$HELM_STATE" ;;
  "upgrade --install")
    if [[ -n "$meta" && "$(jq -r ".status" <<<"$meta")" == pending-* ]]; then
      echo "Error: UPGRADE FAILED: another operation (install/upgrade/rollback) is in progress" >&2
      exit 1
    fi
    exit "${FAKE_HELM_UPGRADE_STATUS:-0}" ;;
esac'
  export FAKE_READY_ENDPOINTS=2 FAKE_POLICY=Ignore FAKE_TIMEOUT=3 FAKE_MUTATING=""
  fake kubectl '
case "$*" in
  "config current-context") echo k3d-oss-platform ;;
  "get --raw /readyz"*) echo ok ;;
  "get nodes -o name"*) echo node/k3d-oss-platform-server-0 ;;
  *"get endpointslices"*)
    eps=""
    for ((i = 0; i < FAKE_READY_ENDPOINTS; i++)); do eps+="${eps:+,}{\"conditions\":{\"ready\":true}}"; done
    printf "{\"items\":[{\"endpoints\":[%s]}]}\n" "$eps" ;;
  *"get validatingwebhookconfiguration"*)
    printf "{\"webhooks\":[{\"name\":\"validation.gatekeeper.sh\",\"failurePolicy\":\"Ignore\",\"timeoutSeconds\":3},{\"name\":\"check-ignore-label.gatekeeper.sh\",\"failurePolicy\":\"%s\",\"timeoutSeconds\":%s}]}\n" "$FAKE_POLICY" "$FAKE_TIMEOUT" ;;
  *"get mutatingwebhookconfigurations"*) if [[ -n "$FAKE_MUTATING" ]]; then echo "$FAKE_MUTATING"; fi ;;
esac'
}

# deployed_with <values json>: a deployed release of the pinned chart with those values
deployed_with() {
  export FAKE_HELM_META='{"name":"gatekeeper","version":"3.23.1","status":"deployed","revision":1}'
  export FAKE_HELM_VALUES="$1"
}

# expected_values: what the script expects Helm to report
expected_values() {
  bash -c 'source "$REPO_ROOT/scripts/lib/common.sh"; source "$REPO_ROOT/scripts/policies/lib.sh"
load_versions; gk_expected_values'
}

@test "a fresh install upgrades from the local archive with every image pinned by tag@digest" {
  run "$REPO_ROOT/scripts/policies/install-gatekeeper.sh"
  [ "$status" -eq 0 ]
  upgrade="$(grep '^helm upgrade' "$CALLS")"
  a="$(printf 'a%.0s' {1..64})" b="$(printf 'b%.0s' {1..64})" c="$(printf 'c%.0s' {1..64})"
  [ "$upgrade" = "helm upgrade --install gatekeeper $OSS_CHART_CACHE/gatekeeper-3.23.1.tgz --namespace gatekeeper-system --create-namespace --values $REPO_ROOT/platform/gatekeeper/values.yaml --set-string image.release=v3.23.1@sha256:$a --set-string preInstall.crdRepository.image.repository=openpolicyagent/gatekeeper-crds --set-string preInstall.crdRepository.image.tag=v3.23.1@sha256:$b --set-string postInstall.labelNamespace.image.tag=v3.23.1@sha256:$b --set-string postInstall.probeWebhook.image.tag=8.20.0@sha256:$c" ]
  [[ "$upgrade" != *--wait* ]]
  grep -q '^helm pull gatekeeper --repo https://charts.example.test/gatekeeper --version 3.23.1 --destination ' "$CALLS"
  grep -q '^kubectl -n gatekeeper-system rollout status deployment/gatekeeper-controller-manager --timeout=300s$' "$CALLS"
  grep -q '^kubectl -n gatekeeper-system rollout status deployment/gatekeeper-audit --timeout=300s$' "$CALLS"
}

@test "a checksum mismatch deletes the archive and stops before any cluster call" {
  printf 'tampered\n' >"$OSS_CHART_CACHE/gatekeeper-3.23.1.tgz"
  run "$REPO_ROOT/scripts/policies/install-gatekeeper.sh"
  [ "$status" -ne 0 ]
  [[ "$output" == *"checksum mismatch for chart gatekeeper 3.23.1: expected $SUM"* ]]
  [ ! -e "$OSS_CHART_CACHE/gatekeeper-3.23.1.tgz" ]
  run ! grep -q '^kubectl' "$CALLS"
  run ! grep -q '^helm \(get\|upgrade\)' "$CALLS"
}

@test "a deployed release with the same chart and values is not upgraded" {
  deployed_with "$(expected_values)"
  run "$REPO_ROOT/scripts/policies/install-gatekeeper.sh"
  [ "$status" -eq 0 ]
  [[ "$output" == *"helm skipped"* ]]
  run ! grep -q '^helm upgrade' "$CALLS"
}

@test "a failed release with the same pins is upgraded" {
  FAKE_HELM_VALUES="$(expected_values)"
  export FAKE_HELM_META='{"version":"3.23.1","status":"failed"}' FAKE_HELM_VALUES
  run "$REPO_ROOT/scripts/policies/install-gatekeeper.sh"
  [ "$status" -eq 0 ]
  [[ "$output" == *"is 'failed', so it is upgraded"* ]]
  grep -q '^helm upgrade --install gatekeeper' "$CALLS"
  run ! grep -qE '^helm (rollback|uninstall)' "$CALLS"
}

@test "an upgrade of a pending release fails, as it does in Helm" {
  # the fake's behaviour that the recovery below relies on, proven against Helm 4.3 on the server
  export FAKE_HELM_META='{"version":"3.23.1","status":"pending-upgrade"}'
  run helm upgrade --install gatekeeper chart.tgz
  [ "$status" -ne 0 ]
  [[ "$output" == *"another operation (install/upgrade/rollback) is in progress"* ]]
}

@test "a release left pending by an interrupted upgrade is rolled back to its last deployed revision" {
  for state in pending-upgrade pending-rollback; do
    : >"$CALLS"
    rm -f "$HELM_STATE"
    FAKE_HELM_VALUES="$(expected_values)"
    export FAKE_HELM_META="{\"version\":\"3.23.1\",\"status\":\"$state\",\"revision\":3}" FAKE_HELM_VALUES
    export FAKE_HELM_HISTORY='[{"revision":1,"status":"superseded"},{"revision":2,"status":"deployed"},{"revision":3,"status":"'"$state"'"}]'
    run "$REPO_ROOT/scripts/policies/install-gatekeeper.sh"
    [ "$status" -eq 0 ]
    [[ "$output" == *"release gatekeeper is '$state' (an interrupted run); rolling back to revision 2"* ]]
    grep -q '^helm rollback gatekeeper 2 --namespace gatekeeper-system$' "$CALLS"
    # the rollback restored the pinned chart and values, so the converge step has nothing to do
    [[ "$output" == *"helm skipped"* ]]
    grep -q '^kubectl label namespace gatekeeper-system admission.gatekeeper.sh/ignore=no-self-managing --overwrite$' "$CALLS"
  done
  # with --force-upgrade the upgrade runs after the rollback, and succeeds
  : >"$CALLS"
  rm -f "$HELM_STATE"
  run "$REPO_ROOT/scripts/policies/install-gatekeeper.sh" --force-upgrade
  [ "$status" -eq 0 ]
  [ "$(grep -nE '^helm (rollback|upgrade)' "$CALLS" | cut -d' ' -f2 | tr '\n' ' ')" = "rollback upgrade " ]
}

@test "an interrupted first install is uninstalled and installed again" {
  export FAKE_HELM_META='{"version":"3.23.1","status":"pending-install","revision":1}'
  export FAKE_HELM_HISTORY='[{"revision":1,"status":"pending-install"}]'
  run "$REPO_ROOT/scripts/policies/install-gatekeeper.sh"
  [ "$status" -eq 0 ]
  [[ "$output" == *"release gatekeeper is 'pending-install' with no deployed revision (an interrupted first install); uninstalling it"* ]]
  [ "$(grep -E '^helm (rollback|uninstall|upgrade)' "$CALLS" | cut -d' ' -f2 | tr '\n' ' ')" = "uninstall upgrade " ]
  grep -q '^helm uninstall gatekeeper --namespace gatekeeper-system$' "$CALLS"
}

@test "a failed recovery stops the install with the command that repairs it" {
  export FAKE_HELM_META='{"version":"3.23.1","status":"pending-upgrade","revision":3}' FAKE_HELM_ROLLBACK_STATUS=1
  export FAKE_HELM_HISTORY='[{"revision":2,"status":"deployed"},{"revision":3,"status":"pending-upgrade"}]'
  run "$REPO_ROOT/scripts/policies/install-gatekeeper.sh"
  [ "$status" -ne 0 ]
  [[ "$output" == *"release gatekeeper is 'pending-upgrade' and the rollback to revision 2 failed; run \`helm rollback gatekeeper 2 -n gatekeeper-system\`, then this recipe again"* ]]
  run ! grep -q '^helm upgrade' "$CALLS"
}

@test "changed values or another chart version upgrade the release" {
  deployed_with '{"replicas":3}'
  run "$REPO_ROOT/scripts/policies/install-gatekeeper.sh"
  [ "$status" -eq 0 ]
  grep -q '^helm upgrade --install gatekeeper' "$CALLS"
  : >"$CALLS"
  FAKE_HELM_VALUES="$(expected_values)"
  export FAKE_HELM_META='{"version":"3.22.0","status":"deployed"}' FAKE_HELM_VALUES
  run "$REPO_ROOT/scripts/policies/install-gatekeeper.sh"
  [ "$status" -eq 0 ]
  [[ "$output" == *"runs chart 3.22.0"* ]]
  grep -q '^helm upgrade --install gatekeeper' "$CALLS"
}

@test "--force-upgrade upgrades a current release" {
  deployed_with "$(expected_values)"
  run "$REPO_ROOT/scripts/policies/install-gatekeeper.sh" --force-upgrade
  [ "$status" -eq 0 ]
  [ "$(grep -c '^helm upgrade --install gatekeeper' "$CALLS")" -eq 1 ]
}

@test "the ignore label, the Config and the webhook checks run on every path" {
  for path in fresh skip; do
    : >"$CALLS"
    if [[ "$path" == skip ]]; then deployed_with "$(expected_values)"; fi
    run "$REPO_ROOT/scripts/policies/install-gatekeeper.sh"
    [ "$status" -eq 0 ]
    grep -q '^kubectl label namespace gatekeeper-system admission.gatekeeper.sh/ignore=no-self-managing --overwrite$' "$CALLS"
    grep -q "^kubectl apply --server-side --field-manager=policy-guardrails -f $REPO_ROOT/platform/gatekeeper/config.yaml$" "$CALLS"
    grep -q '^kubectl get validatingwebhookconfiguration gatekeeper-validating-webhook-configuration -o json$' "$CALLS"
    grep -q '^kubectl get mutatingwebhookconfigurations -l gatekeeper.sh/system=yes -o name$' "$CALLS"
  done
}

@test "a failed upgrade stops the install and names the release" {
  export FAKE_HELM_UPGRADE_STATUS=1
  run "$REPO_ROOT/scripts/policies/install-gatekeeper.sh"
  [ "$status" -ne 0 ]
  [[ "$output" == *"helm upgrade of release gatekeeper failed"* ]]
}

@test "a webhook that fails closed is reported" {
  export FAKE_POLICY=Fail
  run "$REPO_ROOT/scripts/policies/install-gatekeeper.sh"
  [ "$status" -ne 0 ]
  [[ "$output" == *"webhook check-ignore-label.gatekeeper.sh has failurePolicy 'Fail' and timeoutSeconds '3', not Ignore and 3"* ]]
}

@test "a Gatekeeper mutating webhook is reported" {
  export FAKE_MUTATING=mutatingwebhookconfiguration.admissionregistration.k8s.io/gatekeeper-mutating-webhook-configuration
  run "$REPO_ROOT/scripts/policies/install-gatekeeper.sh"
  [ "$status" -ne 0 ]
  [[ "$output" == *"a Gatekeeper mutating webhook is installed"* ]]
}

@test "fewer than two ready webhook endpoints time out" {
  export FAKE_READY_ENDPOINTS=1
  run "$REPO_ROOT/scripts/policies/install-gatekeeper.sh"
  [ "$status" -ne 0 ]
  [[ "$output" == *"has 1 ready endpoints, not 2"* ]]
  run ! grep -q '^kubectl label' "$CALLS"
}

@test "an unknown argument is refused before anything runs" {
  run "$REPO_ROOT/scripts/policies/install-gatekeeper.sh" --now
  [ "$status" -ne 0 ]
  [[ "$output" == *"usage: install-gatekeeper.sh [--force-upgrade]"* ]]
  [ ! -s "$CALLS" ]
}

@test "the cluster guard runs before helm touches the release" {
  export FAKE_KUBE_CONTEXT=kind-lab
  fake kubectl
  run "$REPO_ROOT/scripts/policies/install-gatekeeper.sh"
  [ "$status" -ne 0 ]
  [[ "$output" == *'run `just create-cluster`'* ]]
  run ! grep -q '^helm \(get\|upgrade\)' "$CALLS"
}
