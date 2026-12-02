# shellcheck shell=bash
# Helpers for the runtime-security layer (design D13 of add-runtime-security). Source it after
# common.sh. It sets no shell options and talks to no cluster; rs_node_container and rs_check_btf
# call docker.
#
#   RS_ROOT                  the tree the layer reads (OSS_RUNTIME_SECURITY_ROOT overrides it in
#                            tests; default the repository)
#   RS_DIR                   platform/runtime-security under RS_ROOT
#   RS_VALUES, RS_FORWARDING_VALUES
#                            the chart values and the forwarding overlay (design D11)
#   RS_RULES_FILE            the platform rules file (design D5)
#   RS_RULES_KEY             its key in the chart's custom-rules ConfigMap, and its name under
#                            /etc/falco/rules.d/ in the Falco pod
#   RS_RULES_CONFIGMAP       falco-rules: the chart's custom-rules ConfigMap
#   RS_NS, RS_RELEASE        falco-system, falco
#   RS_DAEMONSET             falco; RS_SIDEKICK, the Falcosidekick Deployment and Service
#   RS_FALCO_SELECTOR        the label of the Falco pods
#   RS_ARTIFACTS_ANNOTATION  oss-platform.dev/artifacts: the pod annotation that carries a hash of
#                            the ruleset and container plugin references (design D12)
#   RS_CHART_CACHE           verified chart archives (OSS_CHART_CACHE; ~/.cache/oss-platform/charts)
#   RS_FALCO_CACHE           the stable rules file of the offline lint (OSS_FALCO_CACHE;
#                            ~/.cache/oss-platform/falco)
#   RS_KEYS                  the layer's keys in versions.env
#   RS_FORWARDING_CRDS       the Prometheus Operator CRDs that forwarding needs
#
#   rs_chart_archive         print the path of the verified chart archive: pulled into
#                            RS_CHART_CACHE when missing, then checked against FALCO_CHART_SHA256;
#                            a mismatch deletes it and dies naming both checksums, before
#                            anything else happens (call load_versions first)
#   rs_helm_args [rules-file]
#                            set the array RS_HELM_ARGS to the helm arguments that pin every
#                            image, the ruleset and the container plugin from versions.env, and
#                            load the rules file (default RS_RULES_FILE) as RS_RULES_KEY. The
#                            follow refs are pinned too, although the follow sidecar is off, so
#                            the rendered falcoctl config holds no floating reference. The chart
#                            puts both references only in the falcoctl ConfigMap, which no pod
#                            annotation checksums, so RS_ARTIFACTS_ANNOTATION carries their hash:
#                            a new reference changes the pod template and replaces the pods
#   rs_artifacts_hash        print the sha256 of FALCO_RULES_REF and FALCO_CONTAINER_PLUGIN_REF
#   rs_node_container        print the name of the k3d server node container (labels
#                            k3d.cluster=oss-platform and k3d.role=server); die unless there is
#                            exactly one
#   rs_check_btf             die, naming the file, unless /sys/kernel/btf/vmlinux is readable in
#                            the node container (the modern eBPF probe needs kernel BTF)
#   rs_check_helm            die unless `helm version` reports HELM_VERSION

# shellcheck disable=SC2034 # used by the scripts that source this file
{
  RS_ROOT="${OSS_RUNTIME_SECURITY_ROOT:-$ROOT}"
  RS_DIR="$RS_ROOT/platform/runtime-security"
  RS_VALUES="$RS_DIR/falco/values.yaml"
  RS_FORWARDING_VALUES="$RS_DIR/falco/values-forwarding.yaml"
  RS_RULES_FILE="$RS_DIR/falco/rules/oss-platform-rules.yaml"
  RS_RULES_KEY=oss-platform-rules.yaml
  RS_RULES_CONFIGMAP=falco-rules
  RS_NS=falco-system
  RS_RELEASE=falco
  RS_DAEMONSET=falco
  RS_SIDEKICK=falco-falcosidekick
  RS_FALCO_SELECTOR=app.kubernetes.io/name=falco,app.kubernetes.io/instance=falco
  RS_ARTIFACTS_ANNOTATION=oss-platform.dev/artifacts
  RS_CHART_CACHE="${OSS_CHART_CACHE:-$HOME/.cache/oss-platform/charts}"
  RS_FALCO_CACHE="${OSS_FALCO_CACHE:-$HOME/.cache/oss-platform/falco}"
  RS_KEYS=(FALCO_CHART_REPO FALCO_CHART_VERSION FALCO_CHART_SHA256 FALCO_VERSION FALCO_IMAGE_DIGEST
    FALCOCTL_VERSION FALCOCTL_IMAGE_DIGEST FALCOSIDEKICK_VERSION FALCOSIDEKICK_IMAGE_DIGEST
    FALCO_RULES_REF FALCO_RULES_FILE_URL FALCO_RULES_FILE_SHA256 FALCO_CONTAINER_PLUGIN_REF
    FALCO_TEST_IMAGE)
  RS_FORWARDING_CRDS=(servicemonitors.monitoring.coreos.com prometheusrules.monitoring.coreos.com)
}

rs_chart_archive() {
  local version="$FALCO_CHART_VERSION" archive tmp out actual
  archive="$RS_CHART_CACHE/falco-$version.tgz"
  if [[ ! -f "$archive" ]]; then
    mkdir -p "$RS_CHART_CACHE"
    tmp="$(mktemp -d "$RS_CHART_CACHE/.pull.XXXXXX")"
    if ! out="$(helm pull falco --repo "$FALCO_CHART_REPO" --version "$version" --destination "$tmp" 2>&1)"; then
      rm -rf "$tmp"
      die "cannot pull chart falco $version from $FALCO_CHART_REPO: ${out%%$'\n'*}"
    fi
    if [[ ! -f "$tmp/falco-$version.tgz" ]]; then
      rm -rf "$tmp"
      die "helm pull of falco $version did not write falco-$version.tgz"
    fi
    mv "$tmp/falco-$version.tgz" "$archive"
    rm -rf "$tmp"
  fi
  if ! printf '%s  %s\n' "$FALCO_CHART_SHA256" "$archive" | sha256sum -c --status 2>/dev/null; then
    actual="$(sha256sum "$archive" | cut -d' ' -f1)"
    rm -f "$archive"
    die "checksum mismatch for chart falco $version: expected $FALCO_CHART_SHA256, got $actual (the archive was deleted; nothing was installed)"
  fi
  printf '%s\n' "$archive"
}

rs_artifacts_hash() {
  printf '%s\n' "$FALCO_RULES_REF" "$FALCO_CONTAINER_PLUGIN_REF" | sha256sum | cut -c1-64
}

rs_helm_args() {
  local rules="${1:-$RS_RULES_FILE}" artifacts
  [[ -f "$rules" ]] || die "rules file not found: $rules"
  artifacts="$(rs_artifacts_hash)"
  # shellcheck disable=SC2034 # read by the caller
  RS_HELM_ARGS=(
    --set-string "image.tag=$FALCO_VERSION@$FALCO_IMAGE_DIGEST"
    --set-string "falcoctl.image.tag=$FALCOCTL_VERSION@$FALCOCTL_IMAGE_DIGEST"
    --set-string "falcosidekick.image.tag=$FALCOSIDEKICK_VERSION@$FALCOSIDEKICK_IMAGE_DIGEST"
    --set-json "falcoctl.config.artifact.install.refs=[\"$FALCO_RULES_REF\"]"
    --set-json "falcoctl.config.artifact.follow.refs=[\"$FALCO_RULES_REF\"]"
    --set-string "collectors.containerEngine.pluginRef=$FALCO_CONTAINER_PLUGIN_REF"
    --set-file "customRules.${RS_RULES_KEY//./\\.}=$rules"
    --set-string "podAnnotations.${RS_ARTIFACTS_ANNOTATION//./\\.}=$artifacts"
  )
}

rs_node_container() {
  local names=()
  mapfile -t names < <(docker ps --filter label=k3d.cluster=oss-platform --filter label=k3d.role=server \
    --format '{{.Names}}' 2>/dev/null || true)
  case "${#names[@]}" in
    1) printf '%s\n' "${names[0]}" ;;
    0) die "no running k3d server node container for cluster oss-platform (labels k3d.cluster=oss-platform, k3d.role=server); run \`just create-cluster\`" ;;
    *) die "several k3d server node containers for cluster oss-platform: ${names[*]}" ;;
  esac
}

rs_check_btf() {
  local node
  node="$(rs_node_container)"
  docker exec "$node" test -r /sys/kernel/btf/vmlinux ||
    die "/sys/kernel/btf/vmlinux is not readable in the k3d node container $node: Falco's modern eBPF probe needs a kernel built with BTF (CONFIG_DEBUG_INFO_BTF=y), and this platform does not use the kernel-module driver"
}

rs_check_helm() {
  local got
  got="$(helm version --template '{{.Version}}' 2>/dev/null)" || got=""
  [[ "${got#v}" == "${HELM_VERSION#v}" ]] ||
    die "helm reports '${got:-nothing}', not the pinned ${HELM_VERSION#v}; run \`just setup-server\` (or \`just install-tools\`) so the pinned helm comes first on PATH"
}
