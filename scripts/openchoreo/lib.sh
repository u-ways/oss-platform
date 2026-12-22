# shellcheck shell=bash
# Helpers for the OpenChoreo core (design D2 of add-openchoreo-core). Source it after
# common.sh; call load_versions first. It sets no shell options and talks to no cluster unless
# a function says so (those need scripts/lib/kube.sh).
#
#   OC_DIR                       platform/openchoreo (OSS_OPENCHOREO_DIR overrides it in tests)
#   OC_CHART_CACHE               verified chart archives (default ~/.cache/oss-platform/charts)
#   OC_GATEWAY_API_CACHE         the Gateway API manifest (default ~/.cache/oss-platform/gateway-api)
#   oc_releases                  print the release table: one line per Helm release with
#                                <release> <namespace> <chart> <oci repository> <version key>
#                                <v prefix or -> <checksum key> <values file under OC_DIR or ->
#   oc_release <release>         set REL_NAMESPACE, REL_CHART, REL_REPO, REL_VERSION (as passed
#                                to --version), REL_SHA256 and REL_VALUES from that table
#   fetch_chart <release>        print the path of the release's chart archive: pulled into
#                                OC_CHART_CACHE when missing, then checked against its pinned
#                                SHA-256. A mismatch deletes the archive and dies naming the
#                                chart and both checksums, so nothing is left to apply.
#   fetch_gateway_api            the same for the Gateway API standard-install.yaml
#   oc_apply [kubectl args…]     kubectl apply --server-side --field-manager=oss-platform
#   oc_seed_portal_groups [reset]
#                                seed the portal's default owner if absent, or reset it after
#                                all managed teams have been removed
#   oc_install_lock              hold the layer's install lock on fd 8, or die (needs kube.sh).
#                                A script that then execs install-openchoreo.sh hands it over.
#   oc_uninstall <release> <timeout>
#                                helm uninstall the release from its namespace (an absent one
#                                is fine) and wait, then delete the PersistentVolumeClaims
#                                labelled app.kubernetes.io/instance=<release> there
#   oc_ca_bundle <ns> <secret>   print ca.crt of a Secret, decoded (needs kube.sh)
#   oc_url_problems <file>…      print "<file>: <url>: <reason>" for every URL that breaks the
#                                same-URL rule (design D3): gateway hosts only on their own
#                                port, loopback only for client callbacks, the portal's Teams
#                                link and OpenBao's in-pod address, Service hosts on any port
#   oc_published_problems <list> <file>…
#                                print "<file>:<line>: <kind> <what>" for every value of the
#                                published-defaults list found in the files: a secret as a
#                                whole word, an opensearch-user as user:password, and the
#                                OpenBao root token set to the listed value

# shellcheck disable=SC2034 # used by the scripts that source this file
OC_DIR="${OSS_OPENCHOREO_DIR:-$ROOT/platform/openchoreo}"
OC_CHART_CACHE="${OSS_CHART_CACHE:-$HOME/.cache/oss-platform/charts}"
OC_GATEWAY_API_CACHE="${OSS_GATEWAY_API_CACHE:-$HOME/.cache/oss-platform/gateway-api}"

oc_releases() {
  cat <<'EOF'
cert-manager cert-manager cert-manager oci://quay.io/jetstack/charts/cert-manager CERT_MANAGER_VERSION v CERT_MANAGER_CHART_SHA256 prerequisites/values-cert-manager.yaml
external-secrets external-secrets external-secrets oci://ghcr.io/external-secrets/charts/external-secrets ESO_CHART_VERSION - ESO_CHART_SHA256 prerequisites/values-external-secrets.yaml
kgateway-crds openchoreo-control-plane kgateway-crds oci://cr.kgateway.dev/kgateway-dev/charts/kgateway-crds KGATEWAY_VERSION v KGATEWAY_CRDS_CHART_SHA256 -
kgateway openchoreo-control-plane kgateway oci://cr.kgateway.dev/kgateway-dev/charts/kgateway KGATEWAY_VERSION v KGATEWAY_CHART_SHA256 -
openbao openbao openbao oci://ghcr.io/openbao/charts/openbao OPENBAO_CHART_VERSION - OPENBAO_CHART_SHA256 prerequisites/values-openbao.yaml
thunder thunder thunderid oci://ghcr.io/thunder-id/helm-charts/thunderid THUNDERID_CHART_VERSION - THUNDERID_CHART_SHA256 identity/values-thunder.yaml
openchoreo-control-plane openchoreo-control-plane openchoreo-control-plane oci://ghcr.io/openchoreo/helm-charts/openchoreo-control-plane OPENCHOREO_VERSION - OPENCHOREO_CP_CHART_SHA256 control-plane/values-control-plane.yaml
openchoreo-data-plane openchoreo-data-plane openchoreo-data-plane oci://ghcr.io/openchoreo/helm-charts/openchoreo-data-plane OPENCHOREO_VERSION - OPENCHOREO_DP_CHART_SHA256 data-plane/values-data-plane.yaml
openchoreo-observability-plane openchoreo-observability-plane openchoreo-observability-plane oci://ghcr.io/openchoreo/helm-charts/openchoreo-observability-plane OPENCHOREO_VERSION - OPENCHOREO_OP_CHART_SHA256 observability-plane/values-observability-plane.yaml
observability-logs-opensearch openchoreo-observability-plane observability-logs-opensearch oci://ghcr.io/openchoreo/helm-charts/observability-logs-opensearch OC_LOGS_OPENSEARCH_VERSION - OC_LOGS_OPENSEARCH_CHART_SHA256 observability-plane/values-logs-opensearch.yaml
observability-traces-opensearch openchoreo-observability-plane observability-tracing-opensearch oci://ghcr.io/openchoreo/helm-charts/observability-tracing-opensearch OC_TRACING_OPENSEARCH_VERSION - OC_TRACING_OPENSEARCH_CHART_SHA256 observability-plane/values-tracing-opensearch.yaml
observability-events-otel-collector openchoreo-observability-plane observability-events-otel-collector oci://ghcr.io/openchoreo/helm-charts/observability-events-otel-collector OC_EVENTS_COLLECTOR_VERSION - OC_EVENTS_COLLECTOR_CHART_SHA256 observability-plane/values-events-otel-collector.yaml
EOF
}

# shellcheck disable=SC2034 # REL_* are read by the caller
oc_release() {
  local want=$1 release ns chart repo vkey prefix skey values
  while read -r release ns chart repo vkey prefix skey values; do
    [[ "$release" == "$want" ]] || continue
    [[ -n "${!vkey:-}" ]] || die "missing $vkey in versions.env (release $release)"
    [[ -n "${!skey:-}" ]] || die "missing $skey in versions.env (release $release)"
    [[ "$prefix" != - ]] || prefix=""
    REL_NAMESPACE=$ns
    REL_CHART=$chart
    REL_REPO=$repo
    REL_VERSION="$prefix${!vkey}"
    REL_SHA256=${!skey}
    REL_VALUES=$values
    return 0
  done < <(oc_releases)
  die "unknown release $want"
}

# _oc_verify <file> <expected> <label>: delete the file and die when its SHA-256 differs
_oc_verify() {
  local file=$1 expected=$2 label=$3 actual
  actual="$(sha256sum "$file" | cut -d' ' -f1)"
  if [[ "$actual" != "$expected" ]]; then
    rm -f "$file"
    die "checksum mismatch for $label: expected $expected, got $actual (the download was deleted; nothing was applied)"
  fi
}

fetch_chart() {
  local release=$1 archive tmp out
  oc_release "$release"
  archive="$OC_CHART_CACHE/$REL_CHART-$REL_VERSION.tgz"
  if [[ ! -f "$archive" ]]; then
    mkdir -p "$OC_CHART_CACHE"
    tmp="$(mktemp -d "$OC_CHART_CACHE/.pull.XXXXXX")"
    if ! out="$(helm pull "$REL_REPO" --version "$REL_VERSION" -d "$tmp" 2>&1)"; then
      rm -rf "$tmp"
      die "cannot pull chart $REL_REPO $REL_VERSION: ${out%%$'\n'*}"
    fi
    if [[ ! -f "$tmp/$REL_CHART-$REL_VERSION.tgz" ]]; then
      rm -rf "$tmp"
      die "helm pull of $REL_REPO $REL_VERSION did not write $REL_CHART-$REL_VERSION.tgz"
    fi
    mv "$tmp/$REL_CHART-$REL_VERSION.tgz" "$archive"
    rm -rf "$tmp"
  fi
  _oc_verify "$archive" "$REL_SHA256" "chart $REL_CHART $REL_VERSION"
  printf '%s\n' "$archive"
}

fetch_gateway_api() {
  local dir="$OC_GATEWAY_API_CACHE/$GATEWAY_CRDS_VERSION" file tmp
  file="$dir/standard-install.yaml"
  if [[ ! -f "$file" ]]; then
    mkdir -p "$dir"
    tmp="$(mktemp "$dir/.download.XXXXXX")"
    if ! curl -fsSL --retry 3 -o "$tmp" \
      "https://github.com/kubernetes-sigs/gateway-api/releases/download/v${GATEWAY_CRDS_VERSION}/standard-install.yaml"; then
      rm -f "$tmp"
      die "cannot download the Gateway API v$GATEWAY_CRDS_VERSION manifest"
    fi
    mv "$tmp" "$file"
  fi
  _oc_verify "$file" "$GATEWAY_CRDS_SHA256" "Gateway API v$GATEWAY_CRDS_VERSION standard-install.yaml"
  printf '%s\n' "$file"
}

oc_apply() {
  kubectl apply --server-side --field-manager=oss-platform "$@"
}

oc_seed_portal_groups() {
  local ns=openchoreo-control-plane current org action=create
  ensure_namespace "$ns"
  if [[ "${1:-}" == reset ]]; then
    action=apply
  else
    current="$(kubectl -n "$ns" get configmap portal-team-groups --ignore-not-found -o name)"
    [[ -z "$current" ]] || return 0
  fi
  org="$(python3 -B "$ROOT/platform/team-tenancy/controller/teams_controller/portal.py")"
  jq -n --arg org "$org" '{apiVersion: "v1", kind: "ConfigMap", metadata: {name: "portal-team-groups"},
    data: {"org.yaml": ($org + "\n")}}' |
    kubectl -n "$ns" "$action" -f - >/dev/null
}

oc_install_lock() {
  mkdir -p "$OSS_STATE_DIR"
  exec 8>"$OSS_STATE_DIR/install-openchoreo.lock"
  flock -n 8 || die "another install-openchoreo or reset is running on this machine"
}

oc_uninstall() {
  local release=$1 timeout=$2
  oc_release "$release"
  log "    helm uninstall $release from $REL_NAMESPACE, then its claims"
  helm uninstall "$release" --namespace "$REL_NAMESPACE" --ignore-not-found --wait --timeout "$timeout" >/dev/null ||
    die "cannot uninstall release $release from $REL_NAMESPACE within $timeout"
  kubectl -n "$REL_NAMESPACE" delete pvc -l "app.kubernetes.io/instance=$release" --ignore-not-found \
    --wait=true --timeout=120s >/dev/null || die "cannot delete the claims of release $release in $REL_NAMESPACE"
}

oc_ca_bundle() {
  local ns=$1 secret=$2 encoded
  encoded="$(kubectl -n "$ns" get secret "$secret" -o 'jsonpath={.data.ca\.crt}')" ||
    die "cannot read Secret $ns/$secret"
  [[ -n "$encoded" ]] || die "Secret $ns/$secret has no ca.crt"
  printf '%s' "$encoded" | base64 -d
}

# The Teams link is permitted only once, as a portal link. Never allow an API path,
# a query string or a reference in a different release.
OC_TEAMS_LINK=http://127.0.0.1:8765/
oc_teams_link() {
  local config
  case "$1" in
    */control-plane/values-control-plane.yaml) config='.backstage.appConfig' ;;
    */openchoreo-control-plane.yaml)
      config='select(.kind == "ConfigMap" and .metadata.name == "backstage-extra-config") |
        .data."app-config.extra.yaml" | from_yaml' ;;
    *) return 1 ;;
  esac
  # Backstage reads both strings before it can render the nested links.
  [[ "$(yq -Nr "$config"' | .app.support | select((.url | tag) == "!!str" and .url != "")
    | .items[] | select((.title | tag) == "!!str" and .title != "")
    | .links[] | select(.title == "Teams") | .url' "$1")" == "$OC_TEAMS_LINK" ]]
}

# The callbacks of occ and interactive MCP clients (they listen on the workstation
# itself), and OpenBao's own API address inside its pod.
OC_LOOPBACK_ALLOWED=(
  http://127.0.0.1:55152/auth-callback
  http://localhost:8075/callback
  http://127.0.0.1:19876/mcp/oauth/callback
  http://127.0.0.1:8200
)

oc_url_problems() {
  local file url hostport host port allowed ok teams_link
  for file in "$@"; do
    teams_link=""
    while IFS= read -r url; do
      hostport="${url#*://}"
      hostport="${hostport%%/*}"
      host="${hostport%%:*}"
      port="${hostport#"$host"}"
      port="${port#:}"
      if [[ -z "$port" ]]; then
        if [[ "$url" == https://* ]]; then port=443; else port=80; fi
      fi
      case "$host" in
        observer.openchoreo.localhost)
          [[ "$port" == 11080 ]] || printf '%s: %s: the observer is on port 11080\n' "$file" "$url" ;;
        openchoreo.localhost | *.openchoreo.localhost)
          [[ "$port" == 8180 ]] || printf '%s: %s: the console, API and ThunderID are on port 8180\n' "$file" "$url" ;;
        openchoreoapis.localhost | *.openchoreoapis.localhost)
          [[ "$port" == 19080 ]] || printf '%s: %s: applications are on port 19080\n' "$file" "$url" ;;
        localhost | 127.0.0.1)
          if [[ "$url" == "$OC_TEAMS_LINK" && -z "$teams_link" ]] && oc_teams_link "$file"; then
            teams_link=1
            continue
          fi
          ok=""
          for allowed in "${OC_LOOPBACK_ALLOWED[@]}"; do
            if [[ "$url" == "$allowed" || "$url" == "$allowed/"* ]]; then ok=1; fi
          done
          [[ -n "$ok" ]] || printf '%s: %s: loopback URLs are allowed only for the client callbacks, OpenBao and the Teams link\n' "$file" "$url" ;;
        *) ;; # in-cluster Services and external hosts: any port
      esac
    done < <(grep -ohE 'https?://[A-Za-z0-9._*@-]+(:[0-9]+)?(/[^][:space:]"'\''`,;)<>{}|\\^]*)?' "$file" 2>/dev/null || true)
  done
}

oc_published_problems() {
  local list=$1 kind value file line name
  shift
  while read -r kind value _; do
    case "$kind" in
      secret)
        for file in "$@"; do
          while IFS=: read -r line _; do
            printf '%s:%s: published %s value of %s\n' "$file" "$line" "$kind" "$(sed -n "/^secret $(printf '%s' "$value" | sed 's/[]\/$*.^[]/\\&/g') /{s/.*# *//;p;q}" "$list")"
          done < <(grep -nwF -- "$value" "$file" 2>/dev/null || true)
        done ;;
      opensearch-user)
        for file in "$@"; do
          while IFS=: read -r line _; do
            printf '%s:%s: published OpenSearch login of user %s\n' "$file" "$line" "${value%%:*}"
          done < <(grep -nF -- "$value" "$file" 2>/dev/null || true)
        done ;;
      setting)
        name="${value%%=*}"
        value="${value#*=}"
        for file in "$@"; do
          while IFS=: read -r line _; do
            printf '%s:%s: OpenBao dev root token set to the published value\n' "$file" "$line"
          done < <(grep -nE -- "(${name}|VAULT_DEV_ROOT_TOKEN_ID)[\"']?[[:space:]]*[:=][[:space:]]*[\"']?${value}[\"']?([[:space:]]|\$)" "$file" 2>/dev/null || true)
          # A rendered env list holds the name and the value on separate lines.
          if grep -q 'VAULT_DEV_ROOT_TOKEN_ID' "$file" 2>/dev/null &&
            grep -A1 -n 'name: *"\?VAULT_DEV_ROOT_TOKEN_ID' "$file" | grep -qE "value: *[\"']?${value}[\"']?$"; then
            printf '%s: OpenBao dev root token set to the published value\n' "$file"
          fi
        done ;;
      *) ;;
    esac
  done < <(sed -e 's/#.*//' -e '/^[[:space:]]*$/d' "$list")
}
