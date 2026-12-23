#!/usr/bin/env bash
# Install pinned tools from versions.env into the shared tool store, verified against their
# SHA-256 (or git commit), and link them into this checkout's .tools/bin. No sudo.
#
# Usage: scripts/install-tools.sh [--quiet] [--link-user-bin] [--list] [--print-keys] <group|tool>…
#   <group>          a tool group from versions.env: "check" is TOOLS_CHECK, "server" is
#                    TOOLS_SERVER (any TOOLS_<NAME> works); anything else is a tool name
#   --quiet          print nothing on success
#   --link-user-bin  also link each command into ~/.local/bin, unless an entry this script
#                    did not create is already there (reported as kept)
#   --list           print the tools in the installer table, one per line, and exit
#   --print-keys     print "<tool> <version key> <checksum or commit key>" for each tool, as
#                    looked up on this platform, and exit without downloading anything
# Environment:
#   OSS_PLATFORM_HOME           tool store (default ${XDG_DATA_HOME:-~/.local/share}/oss-platform)
#   GITHUB_PATH                 when set (CI), .tools/bin is appended to it
#   OSS_PLATFORM_VERSIONS_FILE  another versions file (tests only)
# Output: one line per tool on stdout, "<tool> <version> installed|up to date", plus
#   "kept ~/.local/bin/<cmd>" when a foreign entry was left alone. Every installed command
#   has mode 0755, whatever mode its archive recorded.
# Exit codes: 0 success; 1 usage error, unknown tool, missing pin, unsupported platform,
#   download, checksum, commit or unpack failure, or a broken store directory.
set -euo pipefail
# shellcheck source=scripts/lib/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib/common.sh"

# The installer table: one entry per tool in tool_spec below.
TOOLS=(just shellcheck actionlint yq openspec uv bats k3d kubectl helm kubectl-argo-rollouts gator occ promtool kustomize node chromium-headless-shell nats-server)

# pick <amd64 name> <arm64 name>: the upstream name of this machine's architecture
pick() {
  if [[ "$ARCH" == AMD64 ]]; then printf '%s' "$1"; else printf '%s' "$2"; fi
}

# tool_spec <tool> <version without "v">: set KIND (tar.gz|tar.xz|zip|binary|git), URL, REF (git
# only) and MEMBERS, a list of "<path in the unpacked tree>=<command>".
tool_spec() {
  local v=$2 a
  REF=""
  case "$1" in
    just)
      a=$(pick x86_64 aarch64)
      KIND=tar.gz
      URL="https://github.com/casey/just/releases/download/${v}/just-${v}-${a}-unknown-linux-musl.tar.gz"
      MEMBERS=("just=just")
      ;;
    shellcheck)
      a=$(pick x86_64 aarch64)
      KIND=tar.xz
      URL="https://github.com/koalaman/shellcheck/releases/download/v${v}/shellcheck-v${v}.linux.${a}.tar.xz"
      MEMBERS=("shellcheck-v${v}/shellcheck=shellcheck")
      ;;
    actionlint)
      a=$(pick amd64 arm64)
      KIND=tar.gz
      URL="https://github.com/rhysd/actionlint/releases/download/v${v}/actionlint_${v}_linux_${a}.tar.gz"
      MEMBERS=("actionlint=actionlint")
      ;;
    yq)
      a=$(pick amd64 arm64)
      KIND=binary
      URL="https://github.com/mikefarah/yq/releases/download/v${v}/yq_linux_${a}"
      MEMBERS=("yq=yq")
      ;;
    nats-server)
      a=$(pick amd64 arm64)
      KIND=tar.gz
      URL="https://github.com/nats-io/nats-server/releases/download/v${v}/nats-server-v${v}-linux-${a}.tar.gz"
      MEMBERS=("nats-server-v${v}-linux-${a}/nats-server=nats-server")
      ;;
    chromium-headless-shell)
      a=$(pick "" -arm64)
      KIND=zip
      URL="https://cdn.playwright.dev/dbazure/download/playwright/builds/chromium/${v}/chromium-headless-shell-linux${a}.zip"
      MEMBERS=("chrome-linux/headless_shell=chromium-headless-shell")
      ;;
    node)
      a=$(pick x64 arm64)
      KIND=tar.xz
      URL="https://nodejs.org/dist/v${v}/node-v${v}-linux-${a}.tar.xz"
      MEMBERS=("node-v${v}-linux-${a}/bin/node=node" "node-v${v}-linux-${a}/lib/node_modules/npm/bin/npm-cli.js=npm")
      ;;
    openspec)
      a=$(pick x64 arm64)
      KIND=tar.gz
      URL="https://github.com/Fission-AI/OpenSpec/releases/download/v${v}/openspec-linux-${a}.tar.gz"
      MEMBERS=("openspec=openspec")
      ;;
    uv)
      a=$(pick x86_64 aarch64)
      KIND=tar.gz
      URL="https://github.com/astral-sh/uv/releases/download/${v}/uv-${a}-unknown-linux-gnu.tar.gz"
      MEMBERS=("uv-${a}-unknown-linux-gnu/uv=uv" "uv-${a}-unknown-linux-gnu/uvx=uvx")
      ;;
    bats)
      KIND=git
      URL="https://github.com/bats-core/bats-core.git"
      REF="v${v}"
      MEMBERS=("bin/bats=bats")
      ;;
    k3d)
      a=$(pick amd64 arm64)
      KIND=binary
      URL="https://github.com/k3d-io/k3d/releases/download/v${v}/k3d-linux-${a}"
      MEMBERS=("k3d=k3d")
      ;;
    kubectl)
      a=$(pick amd64 arm64)
      KIND=binary
      URL="https://dl.k8s.io/release/v${v}/bin/linux/${a}/kubectl"
      MEMBERS=("kubectl=kubectl")
      ;;
    helm)
      a=$(pick amd64 arm64)
      KIND=tar.gz
      URL="https://get.helm.sh/helm-v${v}-linux-${a}.tar.gz"
      MEMBERS=("linux-${a}/helm=helm")
      ;;
    kubectl-argo-rollouts)
      a=$(pick amd64 arm64)
      KIND=binary
      URL="https://github.com/argoproj/argo-rollouts/releases/download/v${v}/kubectl-argo-rollouts-linux-${a}"
      MEMBERS=("kubectl-argo-rollouts=kubectl-argo-rollouts")
      ;;
    gator)
      a=$(pick amd64 arm64)
      KIND=tar.gz
      URL="https://github.com/open-policy-agent/gatekeeper/releases/download/v${v}/gator-v${v}-linux-${a}.tar.gz"
      MEMBERS=("gator=gator")
      ;;
    occ)
      a=$(pick amd64 arm64)
      KIND=tar.gz
      URL="https://github.com/openchoreo/openchoreo/releases/download/v${v}/occ_v${v}_linux_${a}.tar.gz"
      MEMBERS=("occ=occ")
      ;;
    promtool)
      a=$(pick amd64 arm64)
      KIND=tar.gz
      URL="https://github.com/prometheus/prometheus/releases/download/v${v}/prometheus-${v}.linux-${a}.tar.gz"
      MEMBERS=("prometheus-${v}.linux-${a}/promtool=promtool")
      ;;
    kustomize)
      a=$(pick amd64 arm64)
      KIND=tar.gz
      URL="https://github.com/kubernetes-sigs/kustomize/releases/download/kustomize%2Fv${v}/kustomize_v${v}_linux_${a}.tar.gz"
      MEMBERS=("kustomize=kustomize")
      ;;
    *)
      return 1
      ;;
  esac
}

is_tool() {
  local t
  for t in "${TOOLS[@]}"; do [[ "$t" == "$1" ]] && return 0; done
  return 1
}

upper_key() {
  local key=${1^^}
  printf '%s' "${key//-/_}"
}

# tool_keys <tool>: set KEY (the tool's key prefix), VKEY (the version key: <KEY>_VERSION, or
# the key that <KEY>_VERSION_KEY names), PIN_KEY (<KEY>_COMMIT for a git tool, else
# <KEY>_SHA256_LINUX_<ARCH>, or <KEY>_SHA256_ANY when only that is set) and, through tool_spec,
# KIND, URL, REF and MEMBERS. The version may still be unset.
tool_keys() {
  local tool=$1 vkey_name any
  KEY="$(upper_key "$tool")"
  vkey_name="${KEY}_VERSION_KEY"
  VKEY="${!vkey_name:-${KEY}_VERSION}"
  tool_spec "$tool" "$(version_of "$VKEY")"
  if [[ "$KIND" == git ]]; then
    PIN_KEY="${KEY}_COMMIT"
  else
    PIN_KEY="${KEY}_SHA256_LINUX_${ARCH}"
    any="${KEY}_SHA256_ANY"
    if [[ -z "${!PIN_KEY:-}" && -n "${!any:-}" ]]; then
      PIN_KEY=$any
    fi
  fi
}

# version_of <key>: the value of a version key without a leading "v" (empty when unset)
version_of() {
  local value="${!1:-}"
  printf '%s' "${value#v}"
}

CURRENT_TMP=""
cleanup() {
  if [[ -n "$CURRENT_TMP" ]]; then rm -rf "$CURRENT_TMP"; fi
}
trap cleanup EXIT

# fetch <tool> <version> <pin> <store>: download or clone, verify, unpack, stamp and move into
# the store. Nothing reaches the store unless every step succeeded.
fetch() {
  local tool=$1 v=$2 pin=$3 store=$4 got out member path
  mkdir -p "$OSS_PLATFORM_HOME/tmp" "$(dirname "$store")"
  CURRENT_TMP="$(mktemp -d "$OSS_PLATFORM_HOME/tmp/$tool.XXXX")"
  if [[ "$KIND" == git ]]; then
    if ! out="$(git -c advice.detachedHead=false clone --quiet --depth 1 --branch "$REF" "$URL" "$CURRENT_TMP/tree" 2>&1)"; then
      printf '%s\n' "$out" >&2
      die "clone failed for $tool $v ($URL, tag $REF)"
    fi
    got="$(git -C "$CURRENT_TMP/tree" rev-parse HEAD)"
    [[ "$got" == "$pin" ]] || die "commit mismatch for $tool $v: expected $pin, got $got"
    rm -rf "$CURRENT_TMP/tree/.git"
  else
    curl -fsSL --retry 3 -o "$CURRENT_TMP/download" "$URL" || die "download failed for $tool $v: $URL"
    got="$(sha256sum "$CURRENT_TMP/download")"
    got="${got%% *}"
    [[ "$got" == "$pin" ]] || die "checksum mismatch for $tool $v: expected $pin, got $got"
    mkdir "$CURRENT_TMP/tree"
    case "$KIND" in
      tar.gz) tar -xzf "$CURRENT_TMP/download" -C "$CURRENT_TMP/tree" || die "cannot unpack $tool $v" ;;
      tar.xz) tar -xJf "$CURRENT_TMP/download" -C "$CURRENT_TMP/tree" || die "cannot unpack $tool $v" ;;
      zip) python3 -m zipfile -e "$CURRENT_TMP/download" "$CURRENT_TMP/tree" || die "cannot unpack $tool $v" ;;
      binary) install -m 0755 "$CURRENT_TMP/download" "$CURRENT_TMP/tree/${MEMBERS[0]%%=*}" ;;
      *) die "unknown kind $KIND for $tool" ;;
    esac
  fi
  for member in "${MEMBERS[@]}"; do
    path="${member%%=*}"
    [[ -f "$CURRENT_TMP/tree/$path" ]] || die "unexpected layout for $tool $v: $path is missing"
    chmod 0755 "$CURRENT_TMP/tree/$path"
  done
  printf '%s\n' "$pin" >"$CURRENT_TMP/tree/.pin"
  mv -T "$CURRENT_TMP/tree" "$store" 2>/dev/null ||
    die "cannot install $tool $v: $store already exists without a matching .pin stamp (a broken earlier install?); remove it and re-run"
  rm -rf "$CURRENT_TMP"
  CURRENT_TMP=""
}

# link_user_bin <target> <command>: link into ~/.local/bin unless a foreign entry is there
link_user_bin() {
  local target=$1 dst="$HOME/.local/bin/$2"
  mkdir -p "$HOME/.local/bin"
  if [[ ! -e "$dst" && ! -L "$dst" ]] || [[ -L "$dst" && "$(readlink "$dst")" == "$OSS_PLATFORM_HOME"/* ]]; then
    ln -sfn "$target" "$dst"
    return 0
  fi
  return 1
}

install_tool() {
  local tool=$1 v pin store status member kept=()
  tool_keys "$tool"
  [[ -n "${!VKEY:-}" ]] || die "missing $VKEY in versions.env (needed by $tool)"
  v="$(version_of "$VKEY")"
  pin="${!PIN_KEY:-}"
  if [[ -z "$pin" && "$KIND" == git ]]; then
    die "missing $PIN_KEY in versions.env"
  elif [[ -z "$pin" ]]; then
    die "missing ${KEY}_SHA256_LINUX_${ARCH} (or ${KEY}_SHA256_ANY) in versions.env"
  fi

  store="$OSS_PLATFORM_HOME/tools/$tool/$v"
  if [[ -f "$store/.pin" && "$(<"$store/.pin")" == "$pin" ]]; then
    status="up to date"
  elif [[ -e "$store" ]]; then
    die "cannot install $tool $v: $store already exists without a matching .pin stamp (a broken earlier install?); remove it and re-run"
  else
    fetch "$tool" "$v" "$pin" "$store"
    status="installed"
  fi

  mkdir -p "$ROOT/.tools/bin"
  for member in "${MEMBERS[@]}"; do
    ln -sfn "$store/${member%%=*}" "$ROOT/.tools/bin/${member#*=}"
    if ((LINK_USER_BIN)) && ! link_user_bin "$store/${member%%=*}" "${member#*=}"; then
      # shellcheck disable=SC2088 # a label for the report, not a path to expand
      kept+=("~/.local/bin/${member#*=}")
    fi
  done
  if ((${#kept[@]} > 0)); then
    status+="; kept ${kept[*]}"
  fi
  ((QUIET)) || printf '%s %s %s\n' "$tool" "$v" "$status"
}

QUIET=0
LINK_USER_BIN=0
PRINT_KEYS=0
targets=()
while (($#)); do
  case "$1" in
    --quiet) QUIET=1 ;;
    --link-user-bin) LINK_USER_BIN=1 ;;
    --list)
      printf '%s\n' "${TOOLS[@]}"
      exit 0
      ;;
    --print-keys) PRINT_KEYS=1 ;;
    -*) die "unknown option $1" ;;
    *) targets+=("$1") ;;
  esac
  shift
done
((${#targets[@]} > 0)) || die "usage: install-tools.sh [--quiet] [--link-user-bin] [--list] [--print-keys] <group|tool>…"

os="$(uname -s)"
[[ "$os" == Linux ]] || die "unsupported operating system $os: only Linux is supported"
machine="$(uname -m)"
case "$machine" in
  x86_64 | amd64) ARCH=AMD64 ;;
  aarch64 | arm64) ARCH=ARM64 ;;
  *) die "unsupported machine type $machine: no LINUX_<ARCH> checksum key exists for it" ;;
esac

load_versions

tools=()
for target in "${targets[@]}"; do
  group="TOOLS_$(upper_key "$target")"
  if [[ -n "${!group:-}" ]]; then
    read -ra members <<<"${!group}"
    tools+=("${members[@]}")
  elif is_tool "$target"; then
    tools+=("$target")
  else
    die "unknown tool or group '$target' (tools: ${TOOLS[*]})"
  fi
done

if ((PRINT_KEYS)); then
  declare -A printed=()
  for tool in "${tools[@]}"; do
    [[ -z "${printed[$tool]:-}" ]] || continue
    printed[$tool]=1
    is_tool "$tool" || die "unknown tool '$tool' in a tool group (tools: ${TOOLS[*]})"
    tool_keys "$tool"
    printf '%s %s %s\n' "$tool" "$VKEY" "$PIN_KEY"
  done
  exit 0
fi

mkdir -p "$OSS_PLATFORM_HOME"
if command -v flock >/dev/null 2>&1; then
  exec 8>"$OSS_PLATFORM_HOME/.install.lock"
  flock -w 600 8 || die "another install held $OSS_PLATFORM_HOME/.install.lock for 600 s"
else
  warn "flock not found; installing without the install lock"
fi

declare -A seen=()
for tool in "${tools[@]}"; do
  [[ -z "${seen[$tool]:-}" ]] || continue
  seen[$tool]=1
  is_tool "$tool" || die "unknown tool '$tool' in a tool group (tools: ${TOOLS[*]})"
  install_tool "$tool"
done

if [[ -n "${GITHUB_PATH:-}" ]] && ! grep -qxF "$ROOT/.tools/bin" "$GITHUB_PATH" 2>/dev/null; then
  printf '%s\n' "$ROOT/.tools/bin" >>"$GITHUB_PATH"
fi
