#!/usr/bin/env bash
# The offline checks of the OpenChoreo core (design "Verification" of add-openchoreo-core), part
# of `just check`. Every check runs, even after another fails.
#
# Usage: scripts/openchoreo/check-openchoreo.sh [--root <dir>] [check…]
#   --root   check another tree laid out like this repository (tests); render needs the real one
# Checks (default: all, in this order):
#   pins          every pin of the layer is in versions.env, versions bare, checksums 64 hex,
#                 and there is exactly one HELM_VERSION
#   vendored      the vendored upstream defaults are byte-identical to SHA256SUMS, none unlisted
#   notice        NOTICE names every vendored or derived upstream file (a header that says it is
#                 modified, taken or copied unchanged from upstream, or holds upstream's content);
#                 the licence text exists
#   no-remote     no raw file URL, no download piped into a shell, no values file from a URL
#   no-defaults   no published default outside its list; no metrics module reference here
#   urls          the same-URL rule (design D3) on the layer's own values files and manifests,
#                 which also covers what the install applies without rendering it
#   thunder       every ThunderID placeholder resolves, and every Secret key it reads exists
#   defaults      the workflow patch fits every vendored ComponentType; every Project is bound
#   contract      namespaces.yaml has its shape, and scripts/lib/kube.sh agrees with it
#   ports         the gateway rows of the port registry and their check URLs
#   docs          docs/platform-core.md has every required section
#   render        render.sh then check-render.sh (network only on a cold chart cache)
# Exit codes: 0 every check passed; 1 a check failed or a usage error.
set -euo pipefail
# shellcheck source=scripts/lib/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/../lib/common.sh"
# shellcheck source=scripts/lib/report.sh
source "$ROOT/scripts/lib/report.sh"

CHECKS=(pins vendored notice no-remote no-defaults urls thunder defaults contract ports docs render)
root=$ROOT
if [[ "${1:-}" == --root ]]; then
  (($# >= 2)) || die "usage: check-openchoreo.sh [--root <dir>] [check…]"
  root="$(cd "$2" && pwd -P)"
  shift 2
fi
export OSS_OPENCHOREO_DIR="$root/platform/openchoreo"
# shellcheck source=scripts/openchoreo/lib.sh
source "$ROOT/scripts/openchoreo/lib.sh"
UPSTREAM="$OC_DIR/defaults/upstream"
PUBLISHED="$OC_DIR/published-defaults.txt"
# Built in two parts so that this file does not mention the module it forbids.
METRICS_CHART="observability-metrics-""prometheus"

fail_with() {
  [[ -z "${1//[[:space:]]/}" ]] && return 0
  printf '%s\n' "$1" | sed '/^[[:space:]]*$/d' | paste -sd ';' -
  return 1
}

# layer_files: the layer's own files, as paths relative to the root
layer_files() {
  (cd "$root" && find platform/openchoreo scripts/openchoreo -type f 2>/dev/null
    if [[ -f just/openchoreo.just ]]; then printf '%s\n' just/openchoreo.just; fi) | LC_ALL=C sort
}

pins() {
  local file="$root/versions.env" problems="" vkey skey key value count
  [[ -f "$file" ]] || {
    echo "versions.env is missing"
    return 1
  }
  local keys=(HELM_VERSION GATEWAY_CRDS_VERSION GATEWAY_CRDS_SHA256)
  while read -r _ _ _ _ vkey _ skey _; do
    keys+=("$vkey" "$skey")
  done < <(oc_releases)
  for key in "${keys[@]}"; do
    count="$(grep -c "^$key=" "$file" || true)"
    value="$(sed -n "s/^$key=\"\\{0,1\\}\\([^\"]*\\)\"\\{0,1\\}$/\\1/p" "$file" | head -n1)"
    if ((count == 0)); then
      problems+="$key is missing from versions.env"$'\n'
    elif ((count > 1)); then
      problems+="$key appears $count times in versions.env"$'\n'
    elif [[ "$key" == *_SHA256 ]]; then
      [[ "$value" =~ ^[0-9a-f]{64}$ ]] || problems+="$key is not 64 lower-case hexadecimal characters"$'\n'
    else
      [[ "$value" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || problems+="$key is '$value', not a bare N.N.N version"$'\n'
    fi
  done
  fail_with "$(printf '%s' "$problems" | sort -u)"
}

vendored() {
  local problems="" sum path actual listed=()
  [[ -f "$UPSTREAM/SHA256SUMS" ]] || {
    echo "platform/openchoreo/defaults/upstream/SHA256SUMS is missing"
    return 1
  }
  while read -r sum path; do
    listed+=("$path")
    if [[ ! -f "$UPSTREAM/$path" ]]; then
      problems+="$path is listed but missing"$'\n'
      continue
    fi
    actual="$(sha256sum "$UPSTREAM/$path" | cut -d' ' -f1)"
    [[ "$actual" == "$sum" ]] || problems+="$path was edited: sha256 $actual, recorded $sum"$'\n'
  done < <(grep -E '^[0-9a-f]{64}  ' "$UPSTREAM/SHA256SUMS")
  while IFS= read -r path; do
    [[ " ${listed[*]} " == *" $path "* ]] || problems+="$path is not listed in SHA256SUMS"$'\n'
  done < <(cd "$UPSTREAM" && find . -type f ! -name SHA256SUMS | sed 's|^\./||' | LC_ALL=C sort)
  fail_with "$problems"
}

notice() {
  local problems="" path
  [[ -f "$root/NOTICE" ]] || problems+="NOTICE is missing"$'\n'
  [[ -f "$root/LICENSES/Apache-2.0.txt" ]] || problems+="LICENSES/Apache-2.0.txt is missing"$'\n'
  if [[ -f "$root/NOTICE" ]]; then
    while read -r _ path; do
      grep -qF "platform/openchoreo/defaults/upstream/$path" "$root/NOTICE" ||
        problems+="NOTICE does not name platform/openchoreo/defaults/upstream/$path"$'\n'
    done < <(grep -E '^[0-9a-f]{64}  ' "$UPSTREAM/SHA256SUMS" 2>/dev/null || true)
    while IFS= read -r path; do
      head -n 12 "$root/$path" | grep -qiE "(modified|taken unchanged|copied unchanged) from( |\$)|upstream'?s content from" || continue
      grep -qF "$path" "$root/NOTICE" || problems+="NOTICE does not name $path, which is derived from upstream"$'\n'
    done < <(cd "$root" && find platform/openchoreo -type f -name '*.yaml' ! -path '*/defaults/upstream/*' | LC_ALL=C sort)
  fi
  fail_with "$problems"
}

no_remote() {
  local problems="" path
  while IFS= read -r path; do
    problems+="$(grep -nE 'raw\.githubusercontent\.com' "$root/$path" | sed "s|^|$path:|;s|$| (a raw file URL)|")"$'\n'
    problems+="$(grep -nE '(curl|wget)[^|#]*\|[[:space:]]*(sudo[[:space:]]+)?(ba|z|da)?sh([[:space:]]|$)' "$root/$path" |
      sed "s|^|$path:|;s|$| (a download piped into a shell)|")"$'\n'
    problems+="$(grep -nE '(--values|[[:space:]]-f)[=[:space:]]+["'\'']?https?://' "$root/$path" |
      sed "s|^|$path:|;s|$| (a values file or manifest from a URL)|")"$'\n'
  done < <(layer_files)
  fail_with "$(sed '/^$/d' <<<"$problems" | cut -c1-200)"
}

no_defaults() {
  local problems="" files=() path
  mapfile -t files < <(
    layer_files | grep -vx 'platform/openchoreo/published-defaults.txt'
    cd "$root" && find docs -type f -name '*.md' 2>/dev/null | LC_ALL=C sort
  )
  [[ -f "$PUBLISHED" ]] || {
    echo "platform/openchoreo/published-defaults.txt is missing"
    return 1
  }
  problems="$(cd "$root" && oc_published_problems "$PUBLISHED" "${files[@]}")"$'\n'
  while IFS= read -r path; do
    problems+="$(grep -nF "$METRICS_CHART" "$root/$path" | sed "s|^|$path:|;s|:\\([0-9]*\\):.*|:\\1: references the metrics module, which add-observability owns|")"$'\n'
  done < <(layer_files)
  fail_with "$(sed '/^$/d' <<<"$problems")"
}

urls() {
  local files=()
  mapfile -t files < <(cd "$root" && find platform/openchoreo -type f -name '*.yaml' ! -path '*/defaults/upstream/*' | LC_ALL=C sort)
  fail_with "$(cd "$root" && oc_url_problems "${files[@]}")"
}

thunder() {
  local values="$OC_DIR/identity/values-thunder.yaml" problems="" name allowed keys secret key
  [[ -f "$values" ]] || {
    echo "platform/openchoreo/identity/values-thunder.yaml is missing"
    return 1
  }
  allowed=" PUBLIC_URL ADMIN_USERNAME ADMIN_PASSWORD $(yq -r '.setup.secretEnv[].name' "$values" | tr '\n' ' ') "
  while IFS= read -r name; do
    [[ "$allowed" == *" $name "* ]] || problems+="placeholder {{ .$name }} is neither in setup.secretEnv nor provided by the chart"$'\n'
  done < <(yq -r '.bootstrap.scripts[]' "$values" | grep -oE '\{\{ *\.[A-Za-z0-9_]+ *\}\}' | sed -E 's/\{\{ *\.([A-Za-z0-9_]+) *\}\}/\1/' | sort -u)
  keys=" $(jq -r '.derived[] | select(.namespace == "thunder" and .name == "thunder-bootstrap-secrets") | .data | keys[]' \
    "$OC_DIR/credentials/credentials.json" | tr '\n' ' ') "
  while read -r secret key; do
    [[ "$secret" == thunder-bootstrap-secrets && "$keys" == *" $key "* ]] ||
      problems+="setup reads $secret/$key, which the credentials tool does not produce"$'\n'
  done < <(yq -r '.setup.secretEnv[] | .secretName + " " + .secretKey' "$values"
    yq -r '.setup.admin.passwordRef.name + " " + .setup.admin.passwordRef.key' "$values")
  fail_with "$problems"
}

defaults() {
  local dir="$OC_DIR/defaults" problems="" file project env bindings
  [[ -f "$dir/kustomization.yaml" ]] || {
    echo "platform/openchoreo/defaults/kustomization.yaml is missing"
    return 1
  }
  while read -r _ file; do
    yq -e ".resources[] | select(. == \"upstream/$file\")" "$dir/kustomization.yaml" >/dev/null 2>&1 ||
      problems+="kustomization.yaml does not list upstream/$file"$'\n'
    if [[ "$(yq -r '.kind' "$dir/upstream/$file")" == ClusterComponentType ]] &&
      ! yq -e '.spec.allowedWorkflows' "$dir/upstream/$file" >/dev/null 2>&1; then
      problems+="upstream/$file has no spec.allowedWorkflows for the patch to remove"$'\n'
    fi
  done < <(grep -E '^[0-9a-f]{64}  ' "$dir/upstream/SHA256SUMS")
  [[ "$(yq -r '.patches[] | select(.path == "patches/remove-allowed-workflows.yaml") | .target.kind' "$dir/kustomization.yaml")" == ClusterComponentType ]] ||
    problems+="the allowedWorkflows patch does not target every ClusterComponentType"$'\n'
  [[ "$(yq -r '.[] | select(.op == "remove") | .path' "$dir/patches/remove-allowed-workflows.yaml")" == /spec/allowedWorkflows ]] ||
    problems+="the patch does not remove /spec/allowedWorkflows"$'\n'
  local environments
  environments=" $(yq -N -r 'select(.kind == "Environment") | .metadata.name' "$dir/environments.yaml" | tr '\n' ' ') "
  while IFS= read -r project; do
    bindings="$(yq -N -r "select(.kind == \"ProjectReleaseBinding\" and .spec.owner.projectName == \"$project\") | .spec.environment" "$dir/projects.yaml")"
    [[ -n "$bindings" ]] || problems+="Project $project has no ProjectReleaseBinding"$'\n'
    for env in $bindings; do
      [[ "$environments" == *" $env "* ]] || problems+="Project $project is bound to unknown environment $env"$'\n'
    done
    if [[ "$project" == default ]]; then
      for env in $environments; do
        grep -qx "$env" <<<"$bindings" || problems+="Project default has no ProjectReleaseBinding for $env"$'\n'
      done
    fi
  done < <(yq -N -r 'select(.kind == "Project") | .metadata.name' "$dir/projects.yaml")
  while IFS= read -r project; do
    yq -N -e "select(.kind == \"Project\" and .metadata.name == \"$project\")" "$dir/projects.yaml" >/dev/null 2>&1 ||
      problems+="a ProjectReleaseBinding names unknown Project $project"$'\n'
  done < <(yq -N -r 'select(.kind == "ProjectReleaseBinding") | .spec.owner.projectName' "$dir/projects.yaml" | sort -u)
  fail_with "$problems"
}

contract() {
  local file="$OC_DIR/namespaces.yaml" problems="" key value
  [[ -f "$file" ]] || {
    echo "platform/openchoreo/namespaces.yaml is missing"
    return 1
  }
  for key in .systemNamespaces .excludedPods.namespace .excludedPods.nameRegex .controlPlaneNamespaces.label \
    .controlPlaneNamespaces.installed .environmentNamespaces.namePattern .environmentNamespaces.labels.environment \
    .environmentNamespaces.labels.project .environmentNamespaces.labels.controlPlaneNamespace \
    .environmentNamespaces.productionSelector .verificationNamespaces.label .workloadLabels; do
    [[ "$(yq -r "$key // \"\"" "$file")" != "" ]] || problems+="namespaces.yaml has no $key"$'\n'
  done
  value="$(yq -r '.excludedPods.namespace' "$file")"
  yq -e ".systemNamespaces[] | select(. == \"$value\")" "$file" >/dev/null 2>&1 ||
    problems+="excludedPods.namespace $value is not a system namespace"$'\n'
  value="$(yq -r '.environmentNamespaces.namePattern' "$file")"
  [[ dp-default-smoke-development-79260d10 =~ $value ]] || problems+="namePattern does not match dp-default-smoke-development-79260d10"$'\n'
  [[ ! stray-test =~ $value ]] || problems+="namePattern matches stray-test"$'\n'
  if [[ -f "$root/scripts/lib/kube.sh" ]]; then
    for key in "ENV_NAMESPACE_LABEL .environmentNamespaces.labels.environment" \
      "ENV_NAMESPACE_PATTERN .environmentNamespaces.namePattern" "VERIFY_NAMESPACE_LABEL .verificationNamespaces.label"; do
      value="$(sed -n "s/^ *${key%% *}=['\"]\\{0,1\\}\\([^'\"]*\\)['\"]\\{0,1\\}\$/\\1/p" "$root/scripts/lib/kube.sh")"
      [[ "$value" == "$(yq -r "${key#* }" "$file")" ]] ||
        problems+="${key%% *} in scripts/lib/kube.sh is '$value', not ${key#* } of namespaces.yaml"$'\n'
    done
  fi
  fail_with "$problems"
}

ports() {
  local file="$root/platform/foundation/ports.tsv" problems="" row want name port check
  [[ -f "$file" ]] || {
    echo "platform/foundation/ports.tsv is missing"
    return 1
  }
  for want in "openchoreo 8180 http://openchoreo.localhost:8180/" "observer 11080 http://observer.openchoreo.localhost:11080/health" "apps 19080 -"; do
    read -r name port check <<<"$want"
    row="$(awk -F'\t' -v n="$name" '$1 == n {print $2, $3, $5, $9}' "$file")"
    [[ "$row" == "$port $port $port $check" ]] ||
      problems+="row $name is '$row', want server, node and workstation port $port and check $check"$'\n'
  done
  fail_with "$problems"
}

docs() {
  local file="$root/docs/platform-core.md" problems="" section
  [[ -f "$file" ]] || {
    echo "docs/platform-core.md is missing"
    return 1
  }
  for section in Access Logins occ MCP "Namespace and label contract" Runbooks; do
    grep -qiE "^## .*${section}" "$file" || problems+="docs/platform-core.md has no '## … $section' section"$'\n'
  done
  fail_with "$problems"
}

render() {
  local out
  [[ "$root" == "$ROOT" ]] || {
    echo "render checks only the repository itself"
    return 1
  }
  out="$(VERIFY_ROWS='' "$ROOT/scripts/openchoreo/render.sh" "$ROOT/.render/openchoreo" 2>&1)" || {
    grep -m1 '^error:' <<<"$out" || tail -n1 <<<"$out"
    return 1
  }
  out="$(VERIFY_ROWS='' "$ROOT/scripts/openchoreo/check-render.sh" "$ROOT/.render/openchoreo" 2>&1)" || {
    grep '^FAIL ' <<<"$out" | paste -sd ';' -
    return 1
  }
}

requested=("$@")
for name in "${requested[@]}"; do
  [[ " ${CHECKS[*]} " == *" $name "* ]] || die "unknown check '$name' (checks: ${CHECKS[*]})"
done
((${#requested[@]} > 0)) || requested=("${CHECKS[@]}")
load_versions
require_cmd yq jq sha256sum
for name in "${CHECKS[@]}"; do
  [[ " ${requested[*]} " == *" $name "* ]] || continue
  check "$name" "${name//-/_}"
done
report_exit
