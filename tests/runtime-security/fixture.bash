# shellcheck shell=bash
# Shared set-up of the runtime-security bats tests (load ../helpers first).
#
#   RS_REAL_CHART_CACHE    the contributor's chart cache, read before common_setup moves HOME
#   RS_REAL_FALCO_CACHE    the contributor's stable-rules cache, likewise
#   rs_setup               common_setup, a kubeconfig file where kube.sh expects it, and the real
#                          caches through OSS_CHART_CACHE and OSS_FALCO_CACHE (render and lint
#                          download into them once, as `just check` does)
#   rs_versions            write a versions file with fake pins to $OSS_PLATFORM_VERSIONS_FILE;
#                          FAKE_CHART_SUM is the chart checksum (default: of $FAKE_CHART)

RS_REAL_CHART_CACHE="${OSS_CHART_CACHE:-$HOME/.cache/oss-platform/charts}"
RS_REAL_FALCO_CACHE="${OSS_FALCO_CACHE:-$HOME/.cache/oss-platform/falco}"
export RS_REAL_CHART_CACHE RS_REAL_FALCO_CACHE

rs_setup() {
  common_setup
  mkdir -p "$XDG_STATE_HOME/oss-platform"
  printf 'apiVersion: v1\nkind: Config\n' >"$XDG_STATE_HOME/oss-platform/kubeconfig"
  export OSS_CHART_CACHE="$RS_REAL_CHART_CACHE" OSS_FALCO_CACHE="$RS_REAL_FALCO_CACHE"
  unset OSS_RUNTIME_SECURITY_ROOT RS_ROLLOUT_TIMEOUT RS_RULES_WAIT RS_TESTS_DIR
}

# rs_hex <character>: that character 64 times
rs_hex() {
  printf '%*s' 64 '' | tr ' ' "$1"
}

rs_versions() {
  export OSS_PLATFORM_VERSIONS_FILE="$BATS_TEST_TMPDIR/versions.env"
  cat >"$OSS_PLATFORM_VERSIONS_FILE" <<VERSIONS
HELM_VERSION=4.3.2
FALCO_CHART_REPO=https://charts.example.test/falco
FALCO_CHART_VERSION=0.0.1
FALCO_CHART_SHA256=${FAKE_CHART_SUM:-$(rs_hex a)}
FALCO_VERSION=0.0.2
FALCO_IMAGE_DIGEST=sha256:$(rs_hex b)
FALCOCTL_VERSION=0.0.3
FALCOCTL_IMAGE_DIGEST=sha256:$(rs_hex c)
FALCOSIDEKICK_VERSION=0.0.4
FALCOSIDEKICK_IMAGE_DIGEST=sha256:$(rs_hex d)
FALCO_RULES_REF=ghcr.io/example/rules/falco-rules:0.0.5@sha256:$(rs_hex e)
FALCO_RULES_FILE_URL=https://rules.example.test/falco_rules.yaml
FALCO_RULES_FILE_SHA256=$(rs_hex f)
FALCO_CONTAINER_PLUGIN_REF=ghcr.io/example/plugins/plugin/container:0.0.6@sha256:$(rs_hex 1)
FALCO_TEST_IMAGE=docker.io/library/busybox:0.0.7@sha256:$(rs_hex 2)
VERSIONS
}
