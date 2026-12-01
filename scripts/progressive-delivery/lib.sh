# shellcheck shell=bash
# Shared helpers of the progressive-delivery layer (OpenSpec change add-progressive-delivery).
# Source it after scripts/lib/common.sh. It sets no shell options and never talks to a cluster
# by itself; the cluster helpers below need scripts/lib/kube.sh sourced first.
#
#   PD_ROOT          the tree to work on (OSS_PD_ROOT, default ROOT; tests point it at a copy)
#   PD_DIR           platform/progressive-delivery in PD_ROOT
#   PROBE_DIR        the probe's sources
#   PROBE_REPOSITORY the probe image's repository on GHCR
#   ROLLOUTS_NS      argo-rollouts
#   FIELD_MANAGER    oss-platform: every apply of this layer is server-side with this manager
#
#   rollouts_cache                 print the folder of the verified upstream manifests,
#                                  ${XDG_CACHE_HOME:-~/.cache}/oss-platform/argo-rollouts/
#                                  <ARGO_ROLLOUTS_VERSION> (call load_versions first)
#   probe_inputs                   print the files that make up the probe image, relative to
#                                  PROBE_DIR and sorted (byte order): Dockerfile, .dockerignore,
#                                  go.mod, go.sum when present and every *.go file
#   find_rollout <component> [ns]  set ROLLOUT_NS and ROLLOUT_NAME to the single production
#                                  Rollout labelled openchoreo.dev/component=<component>,
#                                  openchoreo.dev/namespace=<ns> (default "default") and
#                                  openchoreo.dev/environment=production; return 1 and print
#                                  what was found (none, or every match) when it is not exactly one

# shellcheck disable=SC2034 # used by the scripts that source this file
{
  PD_ROOT="${OSS_PD_ROOT:-$ROOT}"
  PD_DIR="$PD_ROOT/platform/progressive-delivery"
  PROBE_DIR="$PD_DIR/probe"
  PROBE_REPOSITORY=ghcr.io/u-ways/oss-platform/rollout-probe
  ROLLOUTS_NS=argo-rollouts
  FIELD_MANAGER=oss-platform
  PD_PRODUCTION_ENV=production
  PD_DEFAULT_NAMESPACE=default
}

rollouts_cache() {
  printf '%s/oss-platform/argo-rollouts/%s\n' "${XDG_CACHE_HOME:-$HOME/.cache}" "${ARGO_ROLLOUTS_VERSION:?load_versions first}"
}

probe_inputs() {
  (
    cd "$PROBE_DIR" || exit 1
    for f in Dockerfile .dockerignore go.mod go.sum; do
      if [[ -f "$f" ]]; then printf '%s\n' "$f"; fi
    done
    find . -maxdepth 1 -type f -name '*.go' | sed 's|^\./||'
  ) | LC_ALL=C sort -u
}

find_rollout() {
  local component=$1 ns=${2:-$PD_DEFAULT_NAMESPACE} out lines=()
  out="$(kubectl get rollouts.argoproj.io -A \
    -l "openchoreo.dev/component=$component,openchoreo.dev/namespace=$ns,openchoreo.dev/environment=$PD_PRODUCTION_ENV" \
    -o 'jsonpath={range .items[*]}{.metadata.namespace}{" "}{.metadata.name}{"\n"}{end}')" || {
    printf 'cannot list Rollouts (is Argo Rollouts installed? run "just install-progressive-delivery")\n'
    return 1
  }
  mapfile -t lines < <(sed '/^$/d' <<<"$out")
  if ((${#lines[@]} == 0)); then
    printf 'no production Rollout for component %s in OpenChoreo namespace %s\n' "$component" "$ns"
    return 1
  fi
  if ((${#lines[@]} > 1)); then
    printf 'several production Rollouts for component %s in OpenChoreo namespace %s:\n' "$component" "$ns"
    printf '  %s\n' "${lines[@]}"
    return 1
  fi
  # shellcheck disable=SC2034 # read by the caller
  read -r ROLLOUT_NS ROLLOUT_NAME <<<"${lines[0]}"
}
