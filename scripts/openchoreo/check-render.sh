#!/usr/bin/env bash
# Check the rendered releases of the OpenChoreo core (design "Render checks" of
# add-openchoreo-core). The OpenChoreo plane charts reject unknown values themselves; the other
# charts have no schema, so the outcome of every security-relevant key we set is asserted here.
#
# Usage: scripts/openchoreo/check-render.sh [render directory]   (default .render/openchoreo)
#   The directory holds <release>.yaml files from render.sh; a file that is absent skips the
#   assertions about that release.
# Output: one PASS or FAIL line per check (scripts/lib/report.sh).
# Exit codes: 0 every check passed; 1 a check failed or the directory is missing.
set -euo pipefail
# shellcheck source=scripts/lib/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/../lib/common.sh"
# shellcheck source=scripts/lib/report.sh
source "$ROOT/scripts/lib/report.sh"
# shellcheck source=scripts/openchoreo/lib.sh
source "$ROOT/scripts/openchoreo/lib.sh"

dir="${1:-$ROOT/.render/openchoreo}"
[[ -d "$dir" ]] || die "no rendered releases in $dir; run scripts/openchoreo/render.sh first"
require_cmd yq jq
THUNDER=http://thunder.openchoreo.localhost:8180

# docs <release>: every document of a rendered release as one JSON array (empty when absent)
docs() {
  local file="$dir/$1.yaml"
  if [[ -f "$file" ]]; then yq ea -o=json -I=0 '[.] | map(select(. != null))' "$file"; else printf '[]'; fi
}

rendered() {
  find "$dir" -maxdepth 1 -name '*.yaml' | LC_ALL=C sort
}

# fail_with <lines>: print the problems on one line and fail when there are any
fail_with() {
  [[ -z "${1//[[:space:]]/}" ]] && return 0
  printf '%s\n' "$1" | sed '/^[[:space:]]*$/d' | paste -sd ';' -
  return 1
}

images() {
  local file problems=""
  while IFS= read -r file; do
    problems+="$(yq ea -o=json -I=0 '[.] | map(select(. != null))' "$file" | jq -r --arg f "${file##*/}" '
      .[] | select(.kind != "CustomResourceDefinition")
      | [.. | objects | select(has("image")) | .image | strings] | .[]
      | . as $i
      | ($i | split("@")) as $parts
      | ($parts[0] | split("/") | last) as $last
      | if ($parts | length) > 1 then empty
        elif ($last | contains(":") | not) then "\($f): \($i) has no tag or digest"
        elif ($last | split(":") | last | test("^(latest|latest-dev)$")) then "\($f): \($i) floats"
        else empty end')"$'\n'
  done < <(rendered)
  fail_with "$(sed '/^$/d' <<<"$problems" | sort -u)"
}

urls() {
  local files=()
  mapfile -t files < <(rendered)
  fail_with "$(oc_url_problems "${files[@]}" | sed "s|$dir/||")"
}

published() {
  local files=()
  mapfile -t files < <(rendered)
  fail_with "$(oc_published_problems "$OC_DIR/published-defaults.txt" "${files[@]}" | sed "s|$dir/||")"
}

invalid_hosts() {
  local file problems=""
  while IFS= read -r file; do
    problems+="$(yq ea -o=json -I=0 '[.] | map(select(. != null))' "$file" | jq -r --arg f "${file##*/}" '
      .[] | select(.kind == "HTTPRoute" or .kind == "ConfigMap" or .kind == "Deployment" or .kind == "StatefulSet"
        or .kind == "DaemonSet" or .kind == "Job")
      | (if .kind == "HTTPRoute" then (.spec.hostnames // [])[]
         elif .kind == "ConfigMap" then (.data // {} | to_entries[] | .value)
         else (.spec.template.spec | [(.containers // [])[], (.initContainers // [])[]] | .[] | (.env // [])[] | .value // empty) end)
      | strings | select(test("\\.invalid([:/\"\\s]|$)")) | "\($f): \(.[0:80])"')"$'\n'
  done < <(rendered)
  fail_with "$(sed '/^$/d' <<<"$problems")"
}

gateway_ports() {
  local release port problems=""
  for release in openchoreo-control-plane:8180 openchoreo-data-plane:19080 openchoreo-observability-plane:11080; do
    port="${release#*:}"
    release="${release%%:*}"
    [[ -f "$dir/$release.yaml" ]] || continue
    docs "$release" | jq -e --argjson p "$port" '[.[] | select(.kind == "Gateway") | .spec.listeners[] | select(.port == $p)] | length > 0' >/dev/null ||
      problems+="$release: no Gateway listener on port $port"$'\n'
  done
  fail_with "$(sed '/^$/d' <<<"$problems")"
}

control_plane() {
  local cp config problems=""
  [[ -f "$dir/openchoreo-control-plane.yaml" ]] || return 0
  cp="$(docs openchoreo-control-plane)"
  config="$(jq -r '.[] | select(.kind == "ConfigMap") | .data["config.yaml"] // empty' <<<"$cp")"
  [[ "$(yq -r '.identity.oidc.jwks_url' <<<"$config")" == "$THUNDER/oauth2/jwks" ]] ||
    problems+="the API's JWKS URL is not $THUNDER/oauth2/jwks"$'\n'
  [[ "$(yq -r '.audit.enabled' <<<"$config")" == true ]] || problems+="the API's audit logging is off"$'\n'
  [[ "$(yq -r '.server.public_url' <<<"$config")" == http://api.openchoreo.localhost:8180 ]] ||
    problems+="the API's public URL is not http://api.openchoreo.localhost:8180"$'\n'
  jq -e '[.[] | select(.kind == "Deployment") | .spec.template.spec.containers[] | (.env // [])[]
    | select(.name == "OPENCHOREO_FEATURES_WORKFLOWS_ENABLED") | .value] == ["false"]' <<<"$cp" >/dev/null ||
    problems+="the portal's workflow features are not disabled"$'\n'
  jq -e '[.[] | select(.kind == "Deployment") | .spec.template.spec.containers[] | (.env // [])[]
    | select(.name == "BACKSTAGE_BASE_URL") | .value] == ["http://openchoreo.localhost:8180"]' <<<"$cp" >/dev/null ||
    problems+="the portal's base URL is not http://openchoreo.localhost:8180"$'\n'
  oc_teams_link "$dir/openchoreo-control-plane.yaml" ||
    problems+="the portal's Support menu needs the Teams link $OC_TEAMS_LINK"$'\n'
  jq -e '.[] | select(.kind == "Deployment" and .metadata.name == "backstage") | .spec.template.spec
    | select(any(.volumes[]; .name == "extra-app-config" and .configMap.name == "backstage-extra-config"))
    | .containers[] | select(.name == "backstage")
    | (.args | index(["--config", "app-config.extra.yaml"]) != null) and
      any(.volumeMounts[]; .name == "extra-app-config" and .mountPath == "/app/app-config.extra.yaml"
        and .subPath == "app-config.extra.yaml" and .readOnly == true)' <<<"$cp" >/dev/null ||
    problems+="the portal does not load the Teams link configuration"$'\n'
  jq -e '.[] | select(.kind == "Deployment" and .metadata.name == "backstage") | .spec.template.spec
    | select(any(.volumes[]; .name == "portal-team-groups" and .configMap.name == "portal-team-groups"
        and .configMap.items == [{"key": "org.yaml", "path": "org.yaml"}]))
    | .containers[] | select(.name == "backstage")
    | any(.volumeMounts[]; .name == "portal-team-groups" and .mountPath == "/app/catalog-entities"
        and .readOnly == true and .subPath == null and .subPathExpr == null)' <<<"$cp" >/dev/null ||
    problems+="the portal needs the read-only portal-team-groups directory mount"$'\n'
  yq -e 'select(.kind == "ConfigMap" and .metadata.name == "backstage-extra-config")
    | .data."app-config.extra.yaml" | from_yaml | .catalog.locations == null' "$dir/openchoreo-control-plane.yaml" >/dev/null ||
    problems+="the portal must preserve its stock catalogue locations"$'\n'
  fail_with "$(sed '/^$/d' <<<"$problems")"
}

observer_audit() {
  local config
  [[ -f "$dir/openchoreo-observability-plane.yaml" ]] || return 0
  config="$(docs openchoreo-observability-plane | jq -r '.[] | select(.kind == "ConfigMap") | .data["auth-config.yaml"] // empty')"
  [[ "$(yq -r '.audit.enabled' <<<"$config")" == true ]] || {
    echo "the observer's audit logging is off"
    return 1
  }
}

thunder() {
  local rendered problems="" name
  [[ -f "$dir/thunder.yaml" ]] || return 0
  rendered="$(docs thunder)"
  while IFS= read -r name; do
    jq -e --arg n "$name" '.[] | select(.kind == "Job") | .spec.template.spec.containers[].env[]
      | select(.name == $n and .valueFrom.secretKeyRef.name == "thunder-bootstrap-secrets" and .valueFrom.secretKeyRef.key == $n)' \
      <<<"$rendered" >/dev/null || problems+="the setup Job does not read $name from thunder-bootstrap-secrets"$'\n'
  done < <(yq -r '.setup.secretEnv[].name' "$OC_DIR/identity/values-thunder.yaml")
  jq -e '.[] | select(.kind == "Job") | .spec.template.spec.containers[].env[]
    | select(.name == "ADMIN_PASSWORD" and .valueFrom.secretKeyRef.name == "thunder-bootstrap-secrets"
      and .valueFrom.secretKeyRef.key == "THUNDER_ADMIN_PASSWORD")' <<<"$rendered" >/dev/null ||
    problems+="the setup Job does not read ADMIN_PASSWORD from thunder-bootstrap-secrets/THUNDER_ADMIN_PASSWORD"$'\n'
  jq -e '.[] | select(.kind == "Secret" and (.metadata.name | endswith("-admin-credentials")))' <<<"$rendered" >/dev/null &&
    problems+="the chart renders its own admin-credentials Secret"$'\n'
  jq -e '.[] | select(.kind == "ConfigMap") | .data["deployment.yaml"] // empty | select(contains("public_url: \"'"$THUNDER"'\"") or contains("public_url: '"$THUNDER"'"))' \
    <<<"$rendered" >/dev/null || problems+="ThunderID's public URL is not $THUNDER"$'\n'
  fail_with "$(sed '/^$/d' <<<"$problems")"
}

opensearch() {
  local rendered problems=""
  [[ -f "$dir/observability-logs-opensearch.yaml" ]] || return 0
  rendered="$(docs observability-logs-opensearch)"
  jq -e '.[] | select(.kind == "StatefulSet" and .metadata.name == "opensearch-master") | .spec.template.spec.containers[]
    | select(.name == "opensearch") | .env[] | select(.name == "OPENSEARCH_INITIAL_ADMIN_PASSWORD")
    | select(.valueFrom.secretKeyRef.name == "opensearch-admin-credentials" and .valueFrom.secretKeyRef.key == "password")' \
    <<<"$rendered" >/dev/null || problems+="OpenSearch's initial admin password is not read from opensearch-admin-credentials"$'\n'
  jq -e '.[] | select(.kind == "StatefulSet") | (.spec.template.spec.initContainers // [])[] | select(.name == "fsgroup-volume")' \
    <<<"$rendered" >/dev/null && problems+="OpenSearch has the fsgroup-volume init container (busybox:latest as root)"$'\n'
  jq -e '.[] | select(.kind == "StatefulSet" and .metadata.name == "opensearch-master") | .spec.template.spec.volumes[]
    | select(.secret.secretName == "opensearch-internal-users")' <<<"$rendered" >/dev/null ||
    problems+="OpenSearch does not mount its internal users from opensearch-internal-users"$'\n'
  jq -e '.[] | select(.kind == "Deployment" and (.metadata.name | test("adapter"))) | .spec.template.spec.containers[]
    | (.env // [])[] | select(.valueFrom.secretKeyRef.name == "opensearch-admin-credentials")' <<<"$rendered" >/dev/null ||
    problems+="the logs adapter does not read opensearch-admin-credentials"$'\n'
  jq -e '.[] | select(.kind == "Job") | .spec.template.spec.containers[] | (.env // [])[]
    | select(.valueFrom.secretKeyRef.name == "opensearch-admin-credentials")' <<<"$rendered" >/dev/null ||
    problems+="the logs setup Job does not read opensearch-admin-credentials"$'\n'
  if [[ -f "$dir/observability-traces-opensearch.yaml" ]]; then
    docs observability-traces-opensearch | jq -e '.[] | select(.kind == "Job") | .spec.template.spec.containers[] | (.env // [])[]
      | select(.valueFrom.secretKeyRef.name == "opensearch-admin-credentials")' >/dev/null ||
      problems+="the tracing setup Job does not read opensearch-admin-credentials"$'\n'
  fi
  if [[ -f "$dir/observability-events-otel-collector.yaml" ]]; then
    docs observability-events-otel-collector | jq -e '.[] | select(.kind == "Deployment") | .spec.template.spec.containers[]
      | (.env // [])[] | select(.valueFrom.secretKeyRef.name == "opensearch-admin-credentials")' >/dev/null ||
      problems+="the events collector does not read opensearch-admin-credentials"$'\n'
  fi
  fail_with "$(sed '/^$/d' <<<"$problems")"
}

openbao() {
  local rendered start token problems=""
  [[ -f "$dir/openbao.yaml" ]] || return 0
  rendered="$(docs openbao)"
  start="$(jq -r '.[] | select(.kind == "StatefulSet") | .spec.template.spec.containers[] | .lifecycle.postStart.exec.command // [] | join(" ")' <<<"$rendered")"
  [[ "$start" == *"bao token revoke -self"* ]] || problems+="OpenBao's postStart does not revoke its own token"$'\n'
  [[ "$start" != *"kv put"* && "$start" != *"secret/data/"*"value="* ]] || problems+="OpenBao's postStart seeds secrets"$'\n'
  token="$(jq -r '.[] | select(.kind == "StatefulSet") | .spec.template.spec.containers[] | (.env // [])[]
    | select(.name == "VAULT_DEV_ROOT_TOKEN_ID") | .value // empty' <<<"$rendered")"
  [[ -n "$token" && "$token" != root ]] || problems+="OpenBao's dev root token is '${token:-unset}'"$'\n'
  # The dev server prints its root token on every start; the logs module must not ship it.
  jq -e '.[] | select(.kind == "StatefulSet") | .spec.template.metadata.annotations["fluentbit.io/exclude"] == "true"' \
    <<<"$rendered" >/dev/null || problems+="OpenBao's pod is not excluded from log collection (fluentbit.io/exclude)"$'\n'
  fail_with "$(sed '/^$/d' <<<"$problems")"
}

check images images
check urls urls
check published-defaults published
check invalid-hosts invalid_hosts
check gateway-ports gateway_ports
check control-plane control_plane
check observer-audit observer_audit
check thunder thunder
check opensearch opensearch
check openbao openbao
report_exit
