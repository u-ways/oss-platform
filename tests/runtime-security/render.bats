#!/usr/bin/env bats
# Tests for scripts/runtime-security/render.sh and lib.sh (tasks 4.1 and 7.1): the release as
# `just install-falco` installs it, rendered from the verified chart with the pinned arguments, and
# the manifests installed beside it (both NetworkPolicies) and kept out of it (no port).
# covers: scripts/runtime-security/lib.sh

load ../helpers
load fixture

setup_file() {
  export OSS_CHART_CACHE="$RS_REAL_CHART_CACHE"
  BASE="$BATS_FILE_TMPDIR/base.yaml" FWD="$BATS_FILE_TMPDIR/forwarding.yaml" OVERLAY="$BATS_FILE_TMPDIR/overlay.yaml"
  export BASE FWD OVERLAY
  "$REPO_ROOT/scripts/runtime-security/render.sh" >"$BASE"
  "$REPO_ROOT/scripts/runtime-security/render.sh" --forwarding >"$FWD"
  "$REPO_ROOT/scripts/runtime-security/render.sh" --overlay-only >"$OVERLAY"
}

setup() {
  rs_setup
  set -a
  # shellcheck source=versions.env
  source "$REPO_ROOT/versions.env"
  set +a
}

# kinds <file>: "<kind> <name>" per object
kinds() {
  yq -N '[.kind, .metadata.name] | join(" ")' "$1"
}

# falco_yaml <file>: the rendered falco.yaml
falco_yaml() {
  yq 'select(.kind == "ConfigMap" and .metadata.name == "falco") | .data["falco.yaml"]' "$1"
}

@test "the base render holds Falco, one Falcosidekick and nothing for the observability stack" {
  run kinds "$BASE"
  [[ "$output" == *"DaemonSet falco"* ]]
  [[ "$output" == *"Deployment falco-falcosidekick"* ]]
  [[ "$output" != *ServiceMonitor* && "$output" != *PrometheusRule* ]]
  [[ "$output" != *grafana-dashboard* ]]
  [ "$(yq 'select(.kind == "Deployment" and .metadata.name == "falco-falcosidekick") | .spec.replicas' "$BASE")" = 1 ]
}

@test "no UI, no Redis and only ClusterIP Services" {
  run kinds "$BASE"
  [[ "$output" != *-ui* && "$output" != *redis* ]]
  [ -z "$(yq -N 'select(.kind == "Service" and .spec.type != "ClusterIP" and .spec.type != null) | .metadata.name' "$BASE")" ]
  [ -z "$(yq -N 'select(.kind == "Ingress" or .kind == "HTTPRoute") | .metadata.name' "$BASE")" ]
}

@test "falco.yaml: modern eBPF, JSON output, the priority floor and every rule matching" {
  run falco_yaml "$BASE"
  [ "$(yq '.engine.kind' <<<"$output")" = modern_ebpf ]
  [ "$(yq '.json_output' <<<"$output")" = true ]
  [ "$(yq '.priority' <<<"$output")" = warning ]
  [ "$(yq '.rule_matching' <<<"$output")" = all ]
  [ "$(yq '.stdout_output.enabled' <<<"$output")" = true ]
  [ "$(yq '.http_output.url' <<<"$output")" = http://falco-falcosidekick:2801 ]
  [ "$(yq '.load_plugins | join(",")' <<<"$output")" = container ]
}

@test "the DaemonSet runs falco and the install init container only: no follow sidecar, no driver loader" {
  [ "$(yq -N 'select(.kind == "DaemonSet") | .spec.template.spec.containers[].name' "$BASE")" = falco ]
  [ "$(yq -N 'select(.kind == "DaemonSet") | .spec.template.spec.initContainers[].name' "$BASE")" = falcoctl-artifact-install ]
}

@test "every image is pinned as tag@sha256 from versions.env" {
  run yq -N '.. | select(has("image")) | .image' "$BASE"
  [ -n "$output" ]
  while IFS= read -r image; do
    [[ "$image" =~ ^[^@]+:[^@:/]+@sha256:[0-9a-f]{64}$ ]] || { echo "not pinned: $image"; false; }
  done <<<"$output"
  [[ "$output" == *"falco:$FALCO_VERSION@$FALCO_IMAGE_DIGEST"* ]]
  [[ "$output" == *"falcoctl:$FALCOCTL_VERSION@$FALCOCTL_IMAGE_DIGEST"* ]]
  [[ "$output" == *"falcosidekick:$FALCOSIDEKICK_VERSION@$FALCOSIDEKICK_IMAGE_DIGEST"* ]]
}

@test "falcoctl installs and would follow only the pinned ruleset and container plugin" {
  config="$(yq 'select(.kind == "ConfigMap" and .metadata.name == "falco-falcoctl") | .data["falcoctl.yaml"]' "$BASE")"
  [ "$(yq '.artifact.install.refs | join(" ")' <<<"$config")" = "$FALCO_RULES_REF $FALCO_CONTAINER_PLUGIN_REF" ]
  [ "$(yq '.artifact.follow.refs | join(" ")' <<<"$config")" = "$FALCO_RULES_REF" ]
}

@test "no Helm test hook is rendered" {
  [ -z "$(yq -N 'select(.metadata.annotations["helm.sh/hook"] == "test") | .metadata.name' "$BASE")" ]
  [ -z "$(yq -N 'select(.metadata.name == "*test-connection*") | .metadata.name' "$BASE")" ]
}

@test "the platform rules are in ConfigMap falco-rules, exactly as committed" {
  got="$(yq 'select(.kind == "ConfigMap" and .metadata.name == "falco-rules") | .data["oss-platform-rules.yaml"]' "$BASE")"
  [ "$got" = "$(cat "$REPO_ROOT/platform/runtime-security/falco/rules/oss-platform-rules.yaml")" ]
}

@test "the checksum/rules pod annotation changes when the rules change" {
  copy="$BATS_TEST_TMPDIR/rules.yaml"
  cp "$REPO_ROOT/platform/runtime-security/falco/rules/oss-platform-rules.yaml" "$copy"
  printf '# a changed comment\n' >>"$copy"
  before="$(yq 'select(.kind == "DaemonSet") | .spec.template.metadata.annotations["checksum/rules"]' "$BASE")"
  after="$("$REPO_ROOT/scripts/runtime-security/render.sh" --rules "$copy" |
    yq 'select(.kind == "DaemonSet") | .spec.template.metadata.annotations["checksum/rules"]')"
  [[ "$before" =~ ^[0-9a-f]{64}$ && "$after" =~ ^[0-9a-f]{64}$ ]]
  [ "$before" != "$after" ]
}

@test "the artefacts pod annotation changes when the ruleset reference changes" {
  versions="$BATS_TEST_TMPDIR/versions.env"
  sed 's|^FALCO_RULES_REF=\(.*\):\([^:@]*\)@sha256:.*$|FALCO_RULES_REF=\1:9.9.9@sha256:'"$(rs_hex 9)"'|' \
    "$REPO_ROOT/versions.env" >"$versions"
  [ "$(grep -c "^FALCO_RULES_REF=.*:9.9.9@sha256:$(rs_hex 9)\$" "$versions")" -eq 1 ]
  annotations() { yq -o=json -I=0 'select(.kind == "DaemonSet") | .spec.template.metadata.annotations' "$1"; }
  before="$(annotations "$BASE")"
  after="$(OSS_PLATFORM_VERSIONS_FILE="$versions" "$REPO_ROOT/scripts/runtime-security/render.sh" >"$BATS_TEST_TMPDIR/new.yaml" &&
    annotations "$BATS_TEST_TMPDIR/new.yaml")"
  old="$(jq -r '.["oss-platform.dev/artifacts"]' <<<"$before")" new="$(jq -r '.["oss-platform.dev/artifacts"]' <<<"$after")"
  [[ "$old" =~ ^[0-9a-f]{64}$ && "$new" =~ ^[0-9a-f]{64}$ ]]
  [ "$old" != "$new" ]
  # the chart's own checksums do not see the reference: only the annotation rolls the pods
  [ "$(jq -c 'del(.["oss-platform.dev/artifacts"])' <<<"$before")" = "$(jq -c 'del(.["oss-platform.dev/artifacts"])' <<<"$after")" ]
}

@test "Falcosidekick runs non-root, read-only, without capabilities or privilege escalation" {
  spec="$(yq -o=json -I=0 'select(.kind == "Deployment" and .metadata.name == "falco-falcosidekick") | .spec.template.spec' "$BASE")"
  jq -e '.securityContext | .runAsNonRoot == true and .runAsUser == 1234 and .fsGroup == 1234
    and .seccompProfile.type == "RuntimeDefault"' <<<"$spec"
  jq -e '.containers[0].securityContext | .allowPrivilegeEscalation == false and .readOnlyRootFilesystem == true
    and .capabilities.drop == ["ALL"]' <<<"$spec"
}

@test "Falco has requests, a 1Gi memory limit and no CPU limit; Falcosidekick has a memory limit" {
  resources="$(yq 'select(.kind == "DaemonSet") | .spec.template.spec.containers[0].resources' "$BASE")"
  [ "$(yq '.limits.memory' <<<"$resources")" = 1Gi ]
  [ "$(yq '.limits.cpu' <<<"$resources")" = null ]
  [ "$(yq '.requests.cpu' <<<"$resources")" = 100m ]
  [ "$(yq 'select(.kind == "Deployment") | .spec.template.spec.containers[0].resources.limits.memory' "$BASE")" = 128Mi ]
}

@test "the NetworkPolicy selects the rendered Falcosidekick pods and admits the rendered Falco pods" {
  policy="$REPO_ROOT/platform/runtime-security/networkpolicy-falcosidekick.yaml"
  sidekick="$(yq -o=json -I=0 'select(.kind == "Deployment") | .spec.template.metadata.labels' "$BASE")"
  falco="$(yq -o=json -I=0 'select(.kind == "DaemonSet") | .spec.template.metadata.labels' "$BASE")"
  yq -o=json -I=0 '.spec.podSelector.matchLabels' "$policy" | jq -e --argjson pod "$sidekick" 'to_entries | all($pod[.key] == .value)'
  yq -o=json -I=0 '.spec.ingress[0].from[0].podSelector.matchLabels' "$policy" | jq -e --argjson pod "$falco" 'to_entries | all($pod[.key] == .value)'
  [ "$(yq '.spec.ingress[].ports[].port' "$policy" | sort -u)" = 2801 ]
}

@test "the Falco NetworkPolicy selects the rendered Falco pods and admits nothing" {
  policy="$REPO_ROOT/platform/runtime-security/networkpolicy-falco.yaml"
  falco="$(yq -o=json -I=0 'select(.kind == "DaemonSet") | .spec.template.metadata.labels' "$BASE")"
  yq -o=json -I=0 '.spec.podSelector.matchLabels' "$policy" | jq -e --argjson pod "$falco" 'length > 0 and (to_entries | all($pod[.key] == .value))'
  [ "$(yq -o=json -I=0 '.spec.policyTypes' "$policy")" = '["Ingress"]' ]
  [ "$(yq '.spec.ingress' "$policy")" = null ]
  [ "$(yq '.metadata.namespace' "$policy")" = falco-system ]
}

@test "the port registry has no Falco or Falcosidekick row" {
  run grep -qiE 'falco|sidekick' "$REPO_ROOT/platform/foundation/ports.tsv"
  [ "$status" -eq 1 ]
}

@test "with forwarding: a ServiceMonitor, a PrometheusRule and the dashboard in the Security folder" {
  run kinds "$FWD"
  [[ "$output" == *"ServiceMonitor falco-falcosidekick"* ]]
  [[ "$output" == *"PrometheusRule falco-falcosidekick"* ]]
  dashboard="$(yq -o=json -I=0 'select(.kind == "ConfigMap" and .metadata.labels.grafana_dashboard == "1") | .metadata' "$FWD")"
  [ "$(jq -r '.namespace' <<<"$dashboard")" = falco-system ]
  [ "$(jq -r '.annotations.grafana_folder' <<<"$dashboard")" = Security ]
  [ "$(yq 'select(.kind == "ServiceMonitor") | .spec.endpoints[0].interval' "$FWD")" = 30s ]
}

@test "the overlay without the monitoring.coreos.com/v1 capability renders no ServiceMonitor" {
  run kinds "$OVERLAY"
  [[ "$output" != *ServiceMonitor* ]]
}

@test "render refuses unknown arguments" {
  run "$REPO_ROOT/scripts/runtime-security/render.sh" --bogus
  [ "$status" -ne 0 ]
  [[ "$output" == *"usage: render.sh"* ]]
}
