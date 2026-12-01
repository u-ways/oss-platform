#!/usr/bin/env bash
# Offline consistency checks of the platform foundation (design D14). They read only files in
# the repository and the installer's --print-keys output, so they need no cluster and no server.
#
# Usage: scripts/foundation/check-foundation.sh [--root <dir>] [check…]
#   --root <dir>  check another tree with the same layout (tests); default: this repository
#   check         run only these checks (default: all of them, in the order of CHECKS)
# Environment: OSS_WORKSTATION_RESERVED_PORTS (see scripts/lib/ports.sh)
# Output: "PASS <check>" or "FAIL <check>: <first problem>" per check, the other problems
#   indented on stderr, then a summary line.
# Exit codes: 0 every check passed; 1 a check failed or an unknown check was named.
set -euo pipefail
# shellcheck source=scripts/lib/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/../lib/common.sh"
# shellcheck source=scripts/lib/report.sh
source "$ROOT/scripts/lib/report.sh"
# shellcheck source=scripts/lib/ports.sh
source "$ROOT/scripts/lib/ports.sh"

CHECKS=(pins installer-keys kubectl-skew registry gateway-rows hairpin-rows owners access-docs no-8080-urls tunnels-only node-ports k3d-config coredns probe)

# Contract C0: every foundation pin, the bare versions among them, and the image pins.
FOUNDATION_KEYS=(
  K3D_VERSION K3D_SHA256_LINUX_AMD64 KUBECTL_VERSION KUBECTL_SHA256_LINUX_AMD64
  HELM_VERSION HELM_SHA256_LINUX_AMD64 ARGO_ROLLOUTS_VERSION
  KUBECTL_ARGO_ROLLOUTS_SHA256_LINUX_AMD64 GATEKEEPER_VERSION GATOR_SHA256_LINUX_AMD64
  OPENCHOREO_VERSION OCC_SHA256_LINUX_AMD64 K3S_IMAGE PROBE_IMAGE K3D_PROXY_IMAGE K3D_TOOLS_IMAGE
)
BARE_VERSION_KEYS=(K3D_VERSION KUBECTL_VERSION HELM_VERSION ARGO_ROLLOUTS_VERSION GATEKEEPER_VERSION OPENCHOREO_VERSION)
IMAGE_KEYS=(K3S_IMAGE PROBE_IMAGE K3D_PROXY_IMAGE K3D_TOOLS_IMAGE)
# k3d's helper images carry k3d's own version as their tag
K3D_HELPER_IMAGE_KEYS=(K3D_PROXY_IMAGE K3D_TOOLS_IMAGE)
# CLIs that share their controller's version (design D7)
declare -A SHARED_VERSION=([kubectl-argo-rollouts]=ARGO_ROLLOUTS_VERSION [gator]=GATEKEEPER_VERSION [occ]=OPENCHOREO_VERSION)

root="$ROOT"
selected=()
while (($#)); do
  case "$1" in
    --root)
      (($# >= 2)) || die "--root needs a directory"
      root="$(cd "$2" && pwd -P)"
      shift
      ;;
    -*) die "unknown option $1" ;;
    *) selected+=("$1") ;;
  esac
  shift
done
((${#selected[@]} > 0)) || selected=("${CHECKS[@]}")
for c in "${selected[@]}"; do
  [[ " ${CHECKS[*]} " == *" $c "* ]] || die "unknown check '$c' (checks: ${CHECKS[*]})"
done

VERSIONS_FILE="$root/versions.env"
export OSS_PLATFORM_PORTS_FILE="$root/platform/foundation/ports.tsv"
GATEWAY_ROWS=(openchoreo apps observer)
HAIRPIN_DOMAINS=(openchoreo.localhost openchoreoapis.localhost)
NODEPORT_MIN=30000
NODEPORT_MAX=30085

# V[key]=value for every KEY=value line of versions.env, without sourcing it
declare -A V=()
if [[ -f "$VERSIONS_FILE" ]]; then
  while IFS= read -r line || [[ -n "$line" ]]; do
    [[ "$line" =~ ^([A-Z][A-Z0-9_]*)=(.*)$ ]] || continue
    value="${BASH_REMATCH[2]}"
    value="${value#\"}"
    V[${BASH_REMATCH[1]}]="${value%\"}"
  done <"$VERSIONS_FILE"
fi

# image_tag <repo:tag@sha256:…>: the tag part
image_tag() {
  local ref="${1%@*}"
  printf '%s' "${ref##*:}"
}

# minor_of <version or tag>: "1.36" for 1.36.6, v1.36.6 or v1.36.6-k3s1
minor_of() {
  [[ "$1" =~ ^v?([0-9]+)\.([0-9]+)\. ]] || return 1
  printf '%s.%s' "${BASH_REMATCH[1]}" "${BASH_REMATCH[2]}"
}

check_pins() {
  local key value status=0
  [[ -f "$VERSIONS_FILE" ]] || {
    printf 'versions.env is missing\n'
    return 1
  }
  for key in "${FOUNDATION_KEYS[@]}"; do
    if [[ -z "${V[$key]:-}" ]]; then
      printf 'versions.env: missing %s\n' "$key"
      status=1
    fi
  done
  for key in "${BARE_VERSION_KEYS[@]}"; do
    value="${V[$key]:-}"
    if [[ -n "$value" && ! "$value" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
      printf 'versions.env: %s=%s must be a bare version N.N.N, without a leading v\n' "$key" "$value"
      status=1
    fi
  done
  for key in "${IMAGE_KEYS[@]}"; do
    value="${V[$key]:-}"
    if [[ -n "$value" && ! "$value" =~ ^[^@[:space:]]+:[^@:/[:space:]]+@sha256:[0-9a-f]{64}$ ]]; then
      printf 'versions.env: %s=%s must be <repository>:<tag>@sha256:<64 hex digits>\n' "$key" "$value"
      status=1
    fi
  done
  for key in "${K3D_HELPER_IMAGE_KEYS[@]}"; do
    value="${V[$key]:-}"
    if [[ -n "$value" && -n "${V[K3D_VERSION]:-}" && "$(image_tag "$value")" != "${V[K3D_VERSION]}" ]]; then
      printf 'versions.env: the tag of %s (%s) is not K3D_VERSION (%s); bump them together\n' "$key" "$(image_tag "$value")" "${V[K3D_VERSION]}"
      status=1
    fi
  done
  for key in "${!V[@]}"; do
    if [[ "$key" == *_SHA256_* && ! "${V[$key]}" =~ ^[0-9a-f]{64}$ ]]; then
      printf 'versions.env: %s must be 64 lower-case hex digits (got %s characters)\n' "$key" "${#V[$key]}"
      status=1
    fi
    if [[ "$key" == *_LINUX_X86_64 ]]; then
      printf 'versions.env: %s uses the suffix _LINUX_X86_64; the installer looks up _LINUX_AMD64\n' "$key"
      status=1
    fi
  done
  return "$status"
}

check_installer_keys() {
  local out tool vkey pin_key key status=0
  declare -A seen=()
  if ! out="$(OSS_PLATFORM_VERSIONS_FILE="$VERSIONS_FILE" "$ROOT/scripts/install-tools.sh" --print-keys server 2>&1)"; then
    printf 'install-tools.sh --print-keys server failed: %s\n' "$out"
    return 1
  fi
  while read -r tool vkey pin_key; do
    seen[$tool]=1
    if [[ -z "${V[$vkey]:-}" ]]; then
      printf '%s: the installer reads %s, which versions.env does not set\n' "$tool" "$vkey"
      status=1
    fi
    if [[ -z "${V[$pin_key]:-}" ]]; then
      printf '%s: the installer reads %s, which versions.env does not set\n' "$tool" "$pin_key"
      status=1
    fi
    if [[ -n "${SHARED_VERSION[$tool]:-}" && "$vkey" != "${SHARED_VERSION[$tool]}" ]]; then
      printf '%s: reads %s; it must share %s through %s_VERSION_KEY\n' \
        "$tool" "$vkey" "${SHARED_VERSION[$tool]}" "$(upper "$tool")"
      status=1
    fi
  done <<<"$out"
  for tool in "${!SHARED_VERSION[@]}"; do
    if [[ -z "${seen[$tool]:-}" ]]; then
      printf 'TOOLS_SERVER lacks %s\n' "$tool"
      status=1
    fi
    key="$(upper "$tool")_VERSION"
    if [[ -n "${V[$key]+set}" ]]; then
      printf 'versions.env sets %s; %s shares %s through %s_VERSION_KEY instead\n' \
        "$key" "$tool" "${SHARED_VERSION[$tool]}" "$(upper "$tool")"
      status=1
    fi
  done
  return "$status"
}

upper() {
  local key=${1^^}
  printf '%s' "${key//-/_}"
}

check_kubectl_skew() {
  local kubectl="${V[KUBECTL_VERSION]:-}" image="${V[K3S_IMAGE]:-}" tag want got
  [[ -n "$kubectl" && -n "$image" ]] || {
    printf 'versions.env needs KUBECTL_VERSION and K3S_IMAGE\n'
    return 1
  }
  tag="$(image_tag "$image")"
  want="$(minor_of "$tag")" || {
    printf 'cannot read a Kubernetes version from the K3S_IMAGE tag %s\n' "$tag"
    return 1
  }
  got="$(minor_of "$kubectl")" || {
    printf 'cannot read a version from KUBECTL_VERSION=%s\n' "$kubectl"
    return 1
  }
  if [[ "$got" != "$want" ]]; then
    printf 'KUBECTL_VERSION %s (minor %s) differs from the K3S_IMAGE tag %s (minor %s)\n' "$kubectl" "$got" "$tag" "$want"
    return 1
  fi
}

# load_registry: ports_load, with its problems on stdout for the report
load_registry() {
  ports_load 2>&1
}

check_registry() {
  local name server node kind ws default status=0 port reserved=()
  declare -A names=() servers=() workstations=()
  load_registry || return 1
  mapfile -t reserved < <(ports_reserved)
  while IFS=$'\t' read -r name server node kind ws default _; do
    if [[ -n "${names[$name]:-}" ]]; then
      printf 'two rows share the name %s\n' "$name"
      status=1
    fi
    names[$name]=$name
    for port in "$server" "$node"; do
      if [[ ! "$port" =~ ^[0-9]+$ ]]; then
        printf 'row %s: port %s is not a number\n' "$name" "$port"
        status=1
      fi
    done
    if [[ "$ws" != - && ! "$ws" =~ ^[0-9]+$ ]]; then
      printf 'row %s: workstation port %s is neither a number nor -\n' "$name" "$ws"
      status=1
    fi
    if [[ ! "$kind" =~ ^(kube-api|loadbalancer|nodeport)$ ]]; then
      printf 'row %s: kind %s is not kube-api, loadbalancer or nodeport\n' "$name" "$kind"
      status=1
    fi
    if [[ ! "$default" =~ ^(yes|no)$ ]]; then
      printf 'row %s: default %s is not yes or no\n' "$name" "$default"
      status=1
    elif [[ "$default" == yes && "$ws" == - ]]; then
      printf 'row %s: a default tunnel needs a workstation port\n' "$name"
      status=1
    fi
    if [[ -n "${servers[$server]:-}" ]]; then
      printf 'rows %s and %s share the server port %s\n' "${servers[$server]}" "$name" "$server"
      status=1
    fi
    servers[$server]=$name
    if [[ "$ws" != - ]]; then
      if [[ -n "${workstations[$ws]:-}" ]]; then
        printf 'rows %s and %s share the workstation port %s\n' "${workstations[$ws]}" "$name" "$ws"
        status=1
      fi
      workstations[$ws]=$name
      if [[ " ${reserved[*]} " == *" $ws "* ]]; then
        printf 'row %s: workstation port %s is reserved on the workstation (OSS_WORKSTATION_RESERVED_PORTS)\n' "$name" "$ws"
        status=1
      fi
    fi
    if [[ "$kind" == nodeport && "$node" =~ ^[0-9]+$ ]] && ((node < NODEPORT_MIN || node > NODEPORT_MAX)); then
      printf 'row %s: NodePort %s is outside the static band %s-%s\n' "$name" "$node" "$NODEPORT_MIN" "$NODEPORT_MAX"
      status=1
    fi
    if [[ "$server" == 8080 || "$node" == 8080 || "$ws" == 8080 ]]; then
      printf 'row %s uses port 8080, which is reserved on the workstation; OpenChoreo uses 8180\n' "$name"
      status=1
    fi
  done < <(ports_rows)
  return "$status"
}

check_gateway_rows() {
  local name server node ws status=0
  load_registry || return 1
  for name in "${GATEWAY_ROWS[@]}"; do
    if ! server="$(ports_field "$name" server 2>/dev/null)"; then
      printf 'the registry has no %s row\n' "$name"
      status=1
      continue
    fi
    node="$(ports_field "$name" node)"
    ws="$(ports_field "$name" workstation)"
    if ! [[ "$server" == "$node" && "$server" == "$ws" ]]; then
      printf 'row %s: server %s, node %s and workstation %s must be one number\n' "$name" "$server" "$node" "$ws"
      status=1
    fi
  done
  server="$(ports_field openchoreo server 2>/dev/null || true)"
  if [[ -n "$server" && "$server" != 8180 ]]; then
    printf 'row openchoreo: the control-plane gateway uses 8180, not %s\n' "$server"
    status=1
  fi
  return "$status"
}

# in_hairpin_domain <host>: the host is one of HAIRPIN_DOMAINS or a name below one
in_hairpin_domain() {
  local domain
  for domain in "${HAIRPIN_DOMAINS[@]}"; do
    [[ "$1" == "$domain" || "$1" == *".$domain" ]] && return 0
  done
  return 1
}

check_hairpin_rows() {
  local name server node ws url status=0
  load_registry || return 1
  while IFS=$'\t' read -r name server node _ ws _ _ url _; do
    in_hairpin_domain "$(ports_url_host "$url")" || continue
    if [[ "$server" != "$node" ]] || [[ "$ws" != - && "$ws" != "$server" ]]; then
      printf 'row %s (%s) is a hairpin row and must be symmetric: server %s, node %s, workstation %s\n' \
        "$name" "$url" "$server" "$node" "$ws"
      status=1
    fi
  done < <(ports_rows)
  return "$status"
}

check_owners() {
  local name owner status=0 found folder
  load_registry || return 1
  while IFS=$'\t' read -r name _ _ _ _ _ owner _; do
    found=0
    if [[ "$owner" == add-platform-foundation || -d "$root/openspec/changes/$owner" ]]; then
      found=1
    fi
    for folder in "$root"/openspec/changes/archive/*-"$owner"; do
      if [[ -d "$folder" ]]; then found=1; fi
    done
    if ((found == 0)); then
      printf 'row %s: owner %s is not a change under openspec/changes/ or its archive\n' "$name" "$owner"
      status=1
    fi
  done < <(ports_rows)
  return "$status"
}

check_access_docs() {
  local doc="$root/docs/access.md" want got
  if [[ ! -f "$doc" ]]; then
    printf 'docs/access.md is missing\n'
    return 1
  fi
  if ! grep -qxF '<!-- ports:start -->' "$doc" || ! grep -qxF '<!-- ports:end -->' "$doc"; then
    printf 'docs/access.md needs the lines <!-- ports:start --> and <!-- ports:end --> around the ports table\n'
    return 1
  fi
  want="$("$ROOT/scripts/foundation/show-ports.sh" --markdown 2>&1)" || {
    printf '%s\n' "$want"
    return 1
  }
  got="$(sed -n '/^<!-- ports:start -->$/,/^<!-- ports:end -->$/p' "$doc" | sed '1d;$d')"
  if [[ "$got" != "$want" ]]; then
    printf 'docs/access.md: the ports table differs from platform/foundation/ports.tsv; run just show-ports --update-docs\n'
    diff <(printf '%s\n' "$want") <(printf '%s\n' "$got") | sed -n 's/^[<>]/&/p' || true
    return 1
  fi
}

# repo_files: the tree's files, relative to its root: tracked plus untracked-but-not-ignored
# when it is a git work tree, else every file (symbolic links are not followed)
repo_files() {
  local f
  if git -C "$root" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
    git -C "$root" ls-files --cached --others --exclude-standard | while IFS= read -r f; do
      if [[ -f "$root/$f" && ! -L "$root/$f" ]]; then printf '%s\n' "$f"; fi
    done
  else
    (cd "$root" && find . -type f -not -path '*/.git/*' | sed 's|^\./||')
  fi | LC_ALL=C sort -u
}

check_no_8080_urls() {
  # The needle is assembled at run time so that this file does not contain it.
  local needle="localhost:$((8000 + 80))" file status=0
  while IFS= read -r file; do
    case "$file" in openspec/* | docs/adr/*) continue ;; esac
    while IFS=: read -r line _; do
      printf '%s:%s: a URL on %s; OpenChoreo uses port 8180 (docs/access.md)\n' "$file" "$line" "$needle"
      status=1
    done < <(grep -nIF -- "$needle" "$root/$file" || true)
  done < <(repo_files)
  return "$status"
}

# tunnels_only_hits <file>: the "<line>:<text>" lines of the file that look like an ssh forward,
# wherever ssh's arguments are built (one line, an array, a continued line):
#   - ssh and a -L flag on the same line;
#   - a -L flag (alone, in a flag cluster such as -NL, or with its value attached) whose value
#     is a forward spec: a ":" followed by something other than "/", so curl -L <url> and
#     [[ -L <path> ]] do not count;
#   - ssh's forward options by name (LocalForward, RemoteForward, DynamicForward, any case).
tunnels_only_hits() {
  local same_line='(^|[^[:alnum:]_./-])ssh([[:space:]]+[^#]*)?[[:space:]]-[[:alnum:]]*L'
  local forward_spec="(^|[[:space:]\"'(=])-[[:alnum:]]*L[[:space:]]*[\"']?[^[:space:]\"'/]*:[^/[:space:]\"']"
  {
    grep -nIE -- "$same_line|$forward_spec" "$1" || true
    grep -nIiE -- '(local|remote|dynamic)forward' "$1" || true
  } | sort -t: -k1,1n -u
}

check_tunnels_only() {
  local file line text status=0
  while IFS= read -r file; do
    [[ "$file" == justfile || "$file" == just/* || "$file" == scripts/* ]] || continue
    [[ "$file" != scripts/foundation/open-tunnels.sh ]] || continue
    while IFS=: read -r line text; do
      [[ "$text" =~ ^[[:space:]]*# ]] && continue
      printf '%s:%s: opens an ssh forward; only scripts/foundation/open-tunnels.sh may (just open-tunnels)\n' "$file" "$line"
      status=1
    done < <(tunnels_only_hits "$root/$file")
  done < <(repo_files)
  return "$status"
}

check_node_ports() {
  local file line text port status=0 allowed=()
  load_registry || return 1
  mapfile -t allowed < <(ports_rows nodeport | cut -f3)
  while IFS= read -r file; do
    [[ "$file" == platform/* && ("$file" == *.yaml || "$file" == *.yml) ]] || continue
    while IFS=: read -r line text; do
      [[ "$text" =~ nodePort:[[:space:]]*[\"\']?([0-9]+) ]] || continue
      port="${BASH_REMATCH[1]}"
      if [[ " ${allowed[*]} " != *" $port "* ]]; then
        printf '%s:%s: nodePort %s is not the node port of a nodeport row in platform/foundation/ports.tsv\n' "$file" "$line" "$port"
        status=1
      fi
    done < <(grep -nE -- 'nodePort:' "$root/$file" || true)
  done < <(repo_files)
  return "$status"
}

check_k3d_config() {
  local config="$root/platform/foundation/k3d-config.yaml" status=0 spec want=() got=() dollars value
  [[ -f "$config" ]] || {
    printf 'platform/foundation/k3d-config.yaml is missing\n'
    return 1
  }
  command -v yq >/dev/null 2>&1 || {
    printf 'yq not found on PATH; run just install-tools\n'
    return 1
  }
  load_registry || return 1
  mapfile -t want < <(ports_rows loadbalancer nodeport | awk -F'\t' '{ print "127.0.0.1:" $2 ":" $3 }' | LC_ALL=C sort)
  mapfile -t got < <(yq -r '.ports[].port' "$config" | LC_ALL=C sort)
  for spec in "${got[@]}"; do
    if [[ "$spec" != 127.0.0.1:* ]]; then
      printf 'k3d-config.yaml: port %s does not bind 127.0.0.1\n' "$spec"
      status=1
    elif [[ " ${want[*]} " != *" $spec "* ]]; then
      printf 'k3d-config.yaml: port %s is not in platform/foundation/ports.tsv\n' "$spec"
      status=1
    fi
  done
  for spec in "${want[@]}"; do
    if [[ " ${got[*]} " != *" $spec "* ]]; then
      printf 'k3d-config.yaml: the registry row for %s is not published\n' "$spec"
      status=1
    fi
  done
  value="$(yq -r '[.kubeAPI.host, .kubeAPI.hostIP, .kubeAPI.hostPort] | join(" ")' "$config")"
  if [[ "$value" != "127.0.0.1 127.0.0.1 $(ports_field kube-api server)" ]]; then
    printf 'k3d-config.yaml: kubeAPI is "%s"; expected host and hostIP 127.0.0.1 and hostPort %s (the kube-api row)\n' \
      "$value" "$(ports_field kube-api server)"
    status=1
  fi
  if ! yq -r '.options.k3s.extraArgs[].arg' "$config" | grep -qxF -- '--disable=traefik'; then
    printf 'k3d-config.yaml: --disable=traefik is missing from options.k3s.extraArgs\n'
    status=1
  fi
  if [[ "$(yq -r 'has("registries")' "$config")" != false ]]; then
    printf 'k3d-config.yaml: has a registries key; the foundation uses no registry (ADR 005)\n'
    status=1
  fi
  value="$(yq -r '.image' "$config")"
  dollars="$(tr -cd '$' <"$config" | wc -c)"
  if [[ "$value" != "\${K3S_IMAGE}" || "$dollars" -ne 1 ]]; then
    # shellcheck disable=SC2016 # the literal ${K3S_IMAGE} is the expected text
    printf 'k3d-config.yaml: the image must be ${K3S_IMAGE} and no other $ may appear (image %s, %s $ found)\n' "$value" "$dollars"
    status=1
  fi
  value="$(yq -r '[.options.kubeconfig.updateDefaultKubeconfig, .options.kubeconfig.switchCurrentContext] | join(" ")' "$config")"
  if [[ "$value" != "false false" ]]; then
    printf 'k3d-config.yaml: options.kubeconfig.updateDefaultKubeconfig and switchCurrentContext must both be false (found %s)\n' "$value"
    status=1
  fi
  value="$(yq -r '[.metadata.name, .servers, .agents] | join(" ")' "$config")"
  if [[ "$value" != "oss-platform 1 0" ]]; then
    printf 'k3d-config.yaml: expected the cluster oss-platform with 1 server and 0 agents (found %s)\n' "$value"
    status=1
  fi
  return "$status"
}

check_coredns() {
  local file="$root/platform/foundation/coredns-custom.yaml" body line domain target status=0
  [[ -f "$file" ]] || {
    printf 'platform/foundation/coredns-custom.yaml is missing\n'
    return 1
  }
  command -v yq >/dev/null 2>&1 || {
    printf 'yq not found on PATH; run just install-tools\n'
    return 1
  }
  body="$(yq -r '.data["oss-platform.override"] // ""' "$file")"
  if [[ -z "$body" ]]; then
    printf 'coredns-custom.yaml: data has no oss-platform.override key\n'
    return 1
  fi
  while IFS= read -r line; do
    [[ "$line" =~ name[[:space:]]+regex[[:space:]]+[^[:space:]]+[[:space:]]+([^[:space:]]+) ]] || continue
    target="${BASH_REMATCH[1]}"
    if [[ "$target" != k3d-oss-platform-server-0 ]]; then
      printf 'coredns-custom.yaml: a rewrite targets %s; the hairpin target is k3d-oss-platform-server-0\n' "$target"
      status=1
    fi
  done <<<"$body"
  for domain in "${HAIRPIN_DOMAINS[@]}"; do
    if ! grep -qF -- "name regex (.+\\.)?${domain//./\\.} k3d-oss-platform-server-0" <<<"$body"; then
      printf 'coredns-custom.yaml: no rewrite of %s to k3d-oss-platform-server-0\n' "$domain"
      status=1
    fi
  done
  return "$status"
}

check_probe() {
  local file="$root/platform/foundation/probe.yaml" literals node want status=0
  [[ -f "$file" ]] || {
    printf 'platform/foundation/probe.yaml is missing\n'
    return 1
  }
  command -v yq >/dev/null 2>&1 || {
    printf 'yq not found on PATH; run just install-tools\n'
    return 1
  }
  load_registry || return 1
  if ! grep -qE '^[[:space:]]*image:[[:space:]]*"?@@PROBE_IMAGE@@"?[[:space:]]*$' "$file"; then
    printf 'probe.yaml: the image line must hold the token @@PROBE_IMAGE@@, which deploy-probe replaces\n'
    status=1
  fi
  literals="$(grep -nE '^[[:space:]]*-?[[:space:]]*image:' "$file" | grep -v '@@PROBE_IMAGE@@' || true)"
  if [[ -n "$literals" ]]; then
    printf 'probe.yaml:%s: an image literal; images come from versions.env\n' "${literals%%$'\n'*}"
    status=1
  fi
  want="$(ports_field probe node)"
  node="$(yq -r 'select(.kind == "Service" and .metadata.name == "probe") | .spec.ports[].nodePort' "$file" | paste -sd' ' -)"
  if [[ "$node" != "$want" ]]; then
    printf 'probe.yaml: the Service probe has nodePort %s; the probe row says %s\n' "${node:-none}" "$want"
    status=1
  fi
  return "$status"
}

for c in "${selected[@]}"; do
  check "$c" "check_${c//-/_}"
done
report_exit
