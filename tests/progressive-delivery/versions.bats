#!/usr/bin/env bats
# The layer's pins in versions.env (task 1.2 of add-progressive-delivery): every new key exists in
# its format, kustomize has an installer row in both tool groups, and no key that an earlier layer
# owns is defined a second time.

load ../helpers

setup() {
  common_setup
  VERSIONS="$REPO_ROOT/versions.env"
}

value() {
  sed -n "s/^$1=//p" "$VERSIONS"
}

@test "the manifest checksums are 64 lower-case hex digits" {
  for key in ARGO_ROLLOUTS_INSTALL_YAML_SHA256 ARGO_ROLLOUTS_DASHBOARD_INSTALL_YAML_SHA256 KUSTOMIZE_SHA256_LINUX_AMD64; do
    [[ "$(value "$key")" =~ ^[0-9a-f]{64}$ ]] || { echo "$key"; false; }
  done
}

@test "the image digests are sha256:<64 hex>" {
  for key in ARGO_ROLLOUTS_CONTROLLER_IMAGE_DIGEST ARGO_ROLLOUTS_DASHBOARD_IMAGE_DIGEST; do
    [[ "$(value "$key")" =~ ^sha256:[0-9a-f]{64}$ ]] || { echo "$key"; false; }
  done
  for key in ROLLOUT_PROBE_GO_IMAGE ROLLOUT_PROBE_BASE_IMAGE; do
    [[ "$(value "$key")" =~ ^[^@]+:[^@:/]+@sha256:[0-9a-f]{64}$ ]] || { echo "$key"; false; }
  done
  [[ "$(value ROLLOUT_PROBE_IMAGE)" =~ ^ghcr\.io/u-ways/oss-platform/rollout-probe:[0-9a-f]{40}@sha256:[0-9a-f]{64}$ ]]
}

@test "kustomize is pinned, in both tool groups and in the installer table" {
  [ "$(value KUSTOMIZE_VERSION)" = 5.8.3 ]
  [[ " $(value TOOLS_CHECK | tr -d '"') " == *" kustomize "* ]]
  [[ " $(value TOOLS_SERVER | tr -d '"') " == *" kustomize "* ]]
  run "$REPO_ROOT/scripts/install-tools.sh" --list
  [[ " ${lines[*]} " == *" kustomize "* ]]
  run "$REPO_ROOT/scripts/install-tools.sh" --print-keys kustomize
  [ "$output" = "kustomize KUSTOMIZE_VERSION KUSTOMIZE_SHA256_LINUX_AMD64" ]
}

@test "keys owned by earlier layers are defined once" {
  for key in ARGO_ROLLOUTS_VERSION KUBECTL_ARGO_ROLLOUTS_SHA256_LINUX_AMD64 KUBECTL_ARGO_ROLLOUTS_VERSION_KEY \
    PROMTOOL_VERSION PROMTOOL_SHA256_LINUX_AMD64 ARGO_ROLLOUTS_GRAFANA_DASHBOARD_SHA256 GATEKEEPER_VERSION OPENCHOREO_VERSION; do
    [ "$(grep -c "^$key=" "$VERSIONS")" -eq 1 ] || { echo "$key"; false; }
  done
}

@test "the controller and the plugin share one version" {
  [ "$(value KUBECTL_ARGO_ROLLOUTS_VERSION_KEY)" = ARGO_ROLLOUTS_VERSION ]
  [ "$(value ARGO_ROLLOUTS_VERSION)" = 1.10.2 ]
}
