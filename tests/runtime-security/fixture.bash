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
#   rs_recipe_setup        rs_setup and rs_versions, fake docker, script and yq, and a fake
#                          kubectl for a healthy cluster whose `logs` print $FAKE_LOG (default the
#                          committed fixtures/falco-log.txt) and whose `get namespace <name>` finds
#                          only the names in FAKE_NAMESPACES (the recipe scripts' tests)
#   rs_fake_python         a python3 that appends its arguments and the exported FALCO_VERSION
#                          and FALCO_TEST_IMAGE to $CALLS.python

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

rs_recipe_setup() {
  rs_setup
  rs_versions
  fake docker
  fake script
  fake yq
  export FAKE_LOG="$REPO_ROOT/tests/runtime-security/fixtures/falco-log.txt"
  # shellcheck disable=SC2016 # the fake's body is bash source
  fake kubectl '
case "$*" in
  "config current-context") echo k3d-oss-platform ;;
  "get --raw /readyz"*) echo ok ;;
  "get nodes -o name"*) echo node/k3d-oss-platform-server-0 ;;
  *" logs "*) cat "$FAKE_LOG" ;;
  "get namespace "*) [[ " ${FAKE_NAMESPACES:-} " == *" $3 "* ]] ;;
esac'
}

rs_fake_python() {
  # shellcheck disable=SC2016 # the fake's body is bash source
  fake python3 'printf "python3 %s FALCO_VERSION=%s FALCO_TEST_IMAGE=%s\n" "$*" "$FALCO_VERSION" "$FALCO_TEST_IMAGE" >>"$CALLS.python"'
}
