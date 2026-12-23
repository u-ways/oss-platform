#!/usr/bin/env bash
# Render the published fallback and a local-only image override. Never contact a cluster.
set -euo pipefail
# shellcheck source=scripts/lib/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/../lib/common.sh"
# shellcheck source=scripts/openchoreo/lib.sh
source "$ROOT/scripts/openchoreo/lib.sh"

load_versions OPENCHOREO_VERSION PORTAL_SOURCE_COMMIT PORTAL_STOCK_IMAGE_DIGEST K3S_IMAGE
require_cmd helm jq yq sha256sum
[[ $PORTAL_STOCK_IMAGE_DIGEST =~ ^sha256:[0-9a-f]{64}$ ]] || die 'invalid stock portal digest'
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
export KUBECONFIG=/dev/null HELM_REGISTRY_CONFIG="$work/registry.json"
release=openchoreo-control-plane
archive="$(fetch_chart "$release")"
oc_release "$release"
kube_version="${K3S_IMAGE#*:v}"
args=(template "$release" "$archive" --namespace "$REL_NAMESPACE" --kube-version "${kube_version%%-*}" --values "$OC_DIR/$REL_VALUES")
# A rendering fixture only. No image tag is published or applied by this check.
repository=localhost/oss-platform/portal
for variant in stock enhanced; do
  expected="ghcr.io/openchoreo/openchoreo-ui:v$OPENCHOREO_VERSION"
  override=()
  if [[ $variant == enhanced ]]; then
    expected="$repository:$PORTAL_SOURCE_COMMIT"
    override=(--set-string "backstage.image.repository=$repository" --set-string "backstage.image.tag=$PORTAL_SOURCE_COMMIT")
  fi
  dir="$work/$variant"
  mkdir "$dir"
  helm "${args[@]}" "${override[@]}" >"$dir/$release.yaml" || die "cannot render the $variant portal"
  # Reuse the checks for the organisation mount, catalogue locations, Support and tunnels.
  "$ROOT/scripts/openchoreo/check-render.sh" "$dir" >"$dir/check.log" || die "control plane checks failed for the $variant portal"
  # Configuration loaded after app-config.yaml can supersede the chart flags
  # even when both variants render identical environment variables.
  yq ea -o=json -I=0 'select(.kind == "ConfigMap" and (.metadata.name | test("^backstage-(ci|csp|extra)-config$")))
      | .data[] | from_yaml' "$dir/$release.yaml" |
    jq -es 'length == 3 and any(.[]; keys == ["jenkins"]) and
      any(.[]; keys == ["backend"] and (.backend | keys) == ["csp"]) and
      any(.[]; keys == ["app"] and (.app | keys) == ["support"])' >/dev/null ||
    die "unexpected runtime override in the $variant portal"
  yq ea -o=json -I=0 'select(. != null)' "$dir/$release.yaml" |
    jq -eSs --arg image "$expected" '
      def portal: .kind == "Deployment" and .metadata.name == "backstage";
      # Restoring the stock importer and policy must start with a fresh catalogue.
      [.[] | select(portal) | .spec.template.spec.volumes[] | select(.name == "backstage-db")] as $db |
      [.[] | select(portal) | .spec.template.spec.containers[] | select(.name == "backstage")] as $containers |
      $containers[0] as $app |
      ($app.env | map({key:.name,value:.value}) | from_entries) as $env |
      select(($containers | length) == 1 and $app.image == $image and
        $env.DATABASE_CLIENT == "better-sqlite3" and $env.SQLITE_STORAGE_DIR and
        $db == [{name:"backstage-db", emptyDir:{}}] and
        any($app.volumeMounts[]; .name == "backstage-db" and .mountPath == $env.SQLITE_STORAGE_DIR) and
        ($app.args == ["node", "packages/backend", "--config", "app-config.yaml", "--config", "app-config.ci.yaml",
                       "--config", "app-config.csp.yaml", "--config", "app-config.extra.yaml"]) and
        $env.OPENCHOREO_FEATURES_AUTH_ENABLED == "true" and
        $env.OPENCHOREO_FEATURES_AUTHZ_ENABLED == "true" and
        $env.OPENCHOREO_FEATURES_AUTH_REDIRECT_FLOW_ENABLED == "true" and
        ($env | has("BACKSTAGE_DANGEROUSLY_DISABLE_DEFAULT_AUTH_POLICY") | not) and
        ($env | has("BACKSTAGE_GUEST_DANGEROUSLY_ALLOW_OUTSIDE_DEVELOPMENT") | not) and
        $env.OPENCHOREO_FEATURES_WORKFLOWS_ENABLED == "false") |
      del(.[] | select(portal) | .spec.template.spec.containers[] | select(.name == "backstage") | .image)
    ' >"$dir/normalised.json" || die "unexpected $variant portal image, config or feature flags"
done
cmp -s "$work/stock/normalised.json" "$work/enhanced/normalised.json" ||
  die 'the enhanced rendering changed more than the portal image'
log 'PASS portal renderings differ only in the image'
