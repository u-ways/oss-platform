# shellcheck shell=bash
# Checks that a pinned tool is the one a recipe runs (design D14). Source it after common.sh,
# and call load_versions first. It sets no shell options.
#
#   pinned_tool_check <tool>   return 0 when <tool> resolves on PATH, through its links, into
#                              $OSS_PLATFORM_HOME/tools/<tool>/<pinned version>/ and its version
#                              command reports that version; otherwise print why (naming the
#                              tool and both versions) with "run `just setup-server`" and
#                              return 1
#   tool_version <tool>        print the first version number the tool's version command
#                              reports, without a leading v

# The version command of each tool, as one string split on spaces
declare -A TOOL_VERSION_COMMAND=(
  [k3d]="k3d version"
  [kubectl]="kubectl version --client"
  [helm]="helm version --short"
  [kubectl-argo-rollouts]="kubectl-argo-rollouts version --short"
  [gator]="gator --version"
  [occ]="occ version"
  [just]="just --version"
)

# _tool_pin <tool>: the pinned version, through <TOOL>_VERSION_KEY when set
_tool_pin() {
  local key=${1^^} vkey_name vkey value
  key=${key//-/_}
  vkey_name="${key}_VERSION_KEY"
  vkey="${!vkey_name:-${key}_VERSION}"
  value="${!vkey:-}"
  printf '%s' "${value#v}"
}

tool_version() {
  local cmd out
  cmd="${TOOL_VERSION_COMMAND[$1]:-$1 --version}"
  # shellcheck disable=SC2086 # the command string is split on purpose
  out="$($cmd 2>&1)" || return 1
  [[ "$out" =~ v?([0-9]+\.[0-9]+\.[0-9]+) ]] || return 1
  printf '%s\n' "${BASH_REMATCH[1]}"
}

pinned_tool_check() {
  local tool=$1 pin path real got hint="run \`just setup-server\`"
  pin="$(_tool_pin "$tool")"
  if [[ -z "$pin" ]]; then
    printf '%s: no pinned version in versions.env\n' "$tool"
    return 1
  fi
  if ! path="$(command -v "$tool")"; then
    printf '%s: not installed (pinned %s); %s\n' "$tool" "$pin" "$hint"
    return 1
  fi
  real="$(readlink -f "$path")"
  if [[ "$real" != "$OSS_PLATFORM_HOME/tools/$tool/$pin/"* ]]; then
    got="$(tool_version "$tool" || echo unknown)"
    printf '%s: %s resolves to %s (version %s), not the pinned %s in the tool store; %s\n' \
      "$tool" "$path" "$real" "$got" "$pin" "$hint"
    return 1
  fi
  got="$(tool_version "$tool")" || got=unknown
  if [[ "$got" != "$pin" ]]; then
    printf '%s reports version %s, but %s is pinned; %s\n' "$tool" "$got" "$pin" "$hint"
    return 1
  fi
}
