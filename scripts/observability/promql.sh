#!/usr/bin/env bash
# The PromQL runner (design D10 of add-observability): one-off instant queries and named check
# sets from platform/observability/promql-checks.yaml. It starts no port-forward and leaves no
# process behind, and no credential ever appears in a command's arguments.
#
# Usage:
#   promql.sh query [--via grafana|apiserver] EXPR
#   promql.sh check [--via grafana|apiserver] SET [name=value …]
#   promql.sh list
# Transports:
#   grafana    Grafana's data source proxy on the server's loopback port
#              (/api/datasources/proxy/uid/prometheus/api/v1/query), with the generated admin
#              credentials from monitoring/grafana-admin passed to curl on stdin (the default)
#   apiserver  the Kubernetes API server's service proxy straight to Prometheus; the kubeconfig
#              is the only credential
# Environment:
#   PROMQL_VIA        the transport when --via is not given (default grafana)
#   PROMQL_FILE       another checks file (tests)
#   OBS_WINDOW        seconds; replaces every check's window (tests and quick runs)
#   OBS_INTERVAL      seconds; replaces the polling interval (tests)
#   OBS_PARAM_<NAME>  a parameter's value; a name=value argument wins over it
# Output:
#   query  one line per series: "<labels as JSON><TAB><value>"
#   check  one line per check, in file order, once the set has finished:
#            PASS  <name>  <value>
#            FAIL  <name>  <value|no data|ambiguous result|NaN|error: …>  (expected <expect>)
#          followed, for a FAIL with a hint, by "      hint: <hint>"
#   list   each set, then its check names indented
# Exit codes: 0 success (every check passed); 1 Prometheus reported an error, or a check failed;
#   2 bad usage, an unknown set (the sets are listed), or a missing or unsafe parameter (named),
#   all before any query.
set -euo pipefail
# shellcheck source=scripts/lib/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/../lib/common.sh"
# shellcheck source=scripts/lib/kube.sh
source "$ROOT/scripts/lib/kube.sh"
# shellcheck source=scripts/observability/lib.sh
source "$ROOT/scripts/observability/lib.sh"

FILE="${PROMQL_FILE:-$OBS_DIR/promql-checks.yaml}"
SAFE_VALUE='^[A-Za-z0-9_.:-]+$'
USAGE="usage: promql.sh query [--via grafana|apiserver] EXPR | check [--via grafana|apiserver] SET [name=value …] | list"

usage() {
  printf '%s\n' "$USAGE" >&2
  exit 2
}

# seconds <duration>: 90, 90s or 2m as seconds
seconds() {
  case "$1" in
    *m) printf '%d' "$((${1%m} * 60))" ;;
    *s) printf '%d' "${1%s}" ;;
    *) printf '%d' "$1" ;;
  esac
}

# prom_get <expr>: set BODY to Prometheus's JSON answer; on a transport failure or an answer that
# is not Prometheus JSON, set ERR and return 1. An answer with status "error" returns 0.
prom_get() {
  local enc out status verbose
  BODY="" ERR=""
  enc="$(Q="$1" yq -n -r 'strenv(Q) | @uri')"
  case "$VIA" in
    grafana)
      if ! out="$(obs_grafana_curl "/api/datasources/proxy/uid/prometheus/api/v1/query?query=$enc" 2>&1)"; then
        ERR="Grafana did not answer: ${out%%$'\n'*}"
        return 1
      fi
      status="${out##*$'\n'}"
      BODY="${out%$'\n'*}"
      if ! jq -e 'has("status")' >/dev/null 2>&1 <<<"$BODY"; then
        ERR="Grafana answered HTTP $status: $(jq -r '.message // empty' <<<"$BODY" 2>/dev/null || true)"
        ERR="${ERR%: }"
        return 1
      fi
      ;;
    apiserver)
      if ! out="$(kubectl get --raw "$OBS_PROMETHEUS_PROXY/api/v1/query?query=$enc" 2>&1)"; then
        # kubectl hides the body of a non-2xx answer; read it once more from the verbose log
        verbose="$(kubectl get --raw "$OBS_PROMETHEUS_PROXY/api/v1/query?query=$enc" -v=8 2>&1 >/dev/null || true)"
        BODY="$(sed -n 's/.*"Response Body" body=//p' <<<"$verbose" | head -n 1 | jq -r . 2>/dev/null || true)"
        if ! jq -e 'has("status")' >/dev/null 2>&1 <<<"$BODY"; then
          ERR="the API server proxy failed: ${out%%$'\n'*}"
          return 1
        fi
      else
        BODY=$out
      fi
      ;;
  esac
}

# evaluate <expr>: set VALUE to the single value, or to "no data", "ambiguous result", "NaN" or
# "error: …"; return 0 only for a single numeric value
evaluate() {
  local type count
  if ! prom_get "$1"; then
    VALUE="error: $ERR"
    return 1
  fi
  if [[ "$(jq -r '.status' <<<"$BODY")" != success ]]; then
    VALUE="error: $(jq -r '.error // "unknown error"' <<<"$BODY")"
    return 1
  fi
  type="$(jq -r '.data.resultType' <<<"$BODY")"
  case "$type" in
    scalar) VALUE="$(jq -r '.data.result[1]' <<<"$BODY")" ;;
    vector)
      count="$(jq '.data.result | length' <<<"$BODY")"
      if ((count == 0)); then
        VALUE="no data"
        return 1
      elif ((count > 1)); then
        VALUE="ambiguous result"
        return 1
      fi
      VALUE="$(jq -r '.data.result[0].value[1]' <<<"$BODY")"
      ;;
    *)
      VALUE="error: unexpected result type $type"
      return 1
      ;;
  esac
  [[ "$VALUE" != NaN ]] || return 1
}

# meets <value> <op> <number>: numeric comparison; anything that is not a finite number fails
meets() {
  awk -v v="$1" -v op="$2" -v n="$3" 'BEGIN {
    num = "^[-+]?([0-9]+[.]?[0-9]*|[.][0-9]+)([eE][-+]?[0-9]+)?$"
    if (v !~ num || n !~ num) exit 1
    v += 0; n += 0
    if (op == "==") r = (v == n); else if (op == "!=") r = (v != n)
    else if (op == ">") r = (v > n); else if (op == ">=") r = (v >= n)
    else if (op == "<") r = (v < n); else if (op == "<=") r = (v <= n); else r = 0
    exit !r
  }'
}

parse_via() {
  VIA="${PROMQL_VIA:-grafana}"
  if [[ "${1:-}" == --via ]]; then
    [[ $# -ge 2 ]] || usage
    VIA=$2
    SHIFT=2
  else
    SHIFT=0
  fi
  [[ "$VIA" == grafana || "$VIA" == apiserver ]] || {
    printf 'unknown transport %s (grafana or apiserver)\n' "$VIA" >&2
    exit 2
  }
}

prepare_transport() {
  if [[ "$VIA" == grafana ]]; then
    obs_grafana_credentials || die "cannot read the Grafana credentials from $OBS_GRAFANA_NS/$OBS_GRAFANA_SECRET"
  fi
}

cmd_query() {
  parse_via "$@"
  shift "$SHIFT"
  (($# == 1)) && [[ -n "$1" ]] || usage
  prepare_transport
  if ! prom_get "$1"; then
    die "$ERR"
  fi
  if [[ "$(jq -r '.status' <<<"$BODY")" != success ]]; then
    die "$(jq -r '.error // "unknown error"' <<<"$BODY")"
  fi
  jq -r '.data as $d | if $d.resultType == "vector" then $d.result[] | "\(.metric | tojson)\t\(.value[1])"
    elif ($d.resultType == "scalar" or $d.resultType == "string") then "{}\t\($d.result[1])"
    else $d.result[] | "\(.metric | tojson)\t\(.values[-1][1])" end' <<<"$BODY"
}

cmd_list() {
  (($# == 0)) || usage
  [[ -f "$FILE" ]] || die "checks file not found: $FILE"
  yq -o=json '.sets' "$FILE" | jq -r 'to_entries[] | .key, (.value[] | "  " + .name)'
}

cmd_check() {
  local set names=() queries=() expects=() windows=() hints=() arg key value refs=() ref default
  local i n start interval elapsed pending=() next op number result=() values=() status=0
  declare -A given=()
  parse_via "$@"
  shift "$SHIFT"
  (($# >= 1)) || usage
  set=$1
  shift
  [[ -f "$FILE" ]] || die "checks file not found: $FILE"
  if [[ "$(SET="$set" yq '.sets | has(strenv(SET))' "$FILE")" != true ]]; then
    printf 'unknown set %s; the sets are: %s\n' "$set" "$(yq -r '.sets | keys | join(" ")' "$FILE")" >&2
    exit 2
  fi
  for arg in "$@"; do
    [[ "$arg" =~ ^([a-z_][a-z0-9_]*)=(.*)$ ]] || {
      printf 'expected name=value, got %s\n' "$arg" >&2
      exit 2
    }
    key="${BASH_REMATCH[1]}"
    if [[ "$(KEY="$key" yq '.params | has(strenv(KEY))' "$FILE")" != true ]]; then
      printf 'unknown parameter %s; the parameters are: %s\n' "$key" "$(yq -r '.params | keys | join(" ")' "$FILE")" >&2
      exit 2
    fi
    given[$key]="${BASH_REMATCH[2]}"
  done

  while IFS= read -r -d '' value; do names+=("$value"); done < <(SET="$set" yq -o=json '.sets[strenv(SET)]' "$FILE" | jq -j '.[] | .name, "\u0000"')
  while IFS= read -r -d '' value; do queries+=("$value"); done < <(SET="$set" yq -o=json '.sets[strenv(SET)]' "$FILE" | jq -j '.[] | .query, "\u0000"')
  while IFS= read -r -d '' value; do expects+=("$value"); done < <(SET="$set" yq -o=json '.sets[strenv(SET)]' "$FILE" | jq -j '.[] | .expect, "\u0000"')
  while IFS= read -r -d '' value; do hints+=("$value"); done < <(SET="$set" yq -o=json '.sets[strenv(SET)]' "$FILE" | jq -j '.[] | (.hint // ""), "\u0000"')
  default="$(yq -r '.defaults.window // "120s"' "$FILE")"
  while IFS= read -r -d '' value; do windows+=("$(seconds "$value")"); done < <(SET="$set" DEF="$default" yq -o=json '.sets[strenv(SET)]' "$FILE" | jq -j --arg d "$default" '.[] | (.window // $d), "\u0000"')
  interval="$(seconds "${OBS_INTERVAL:-$(yq -r '.defaults.interval // "10s"' "$FILE")}")"
  if [[ -n "${OBS_WINDOW:-}" ]]; then
    for i in "${!windows[@]}"; do windows[i]=$OBS_WINDOW; done
  fi

  # Parameters: argument, then OBS_PARAM_<NAME>, then the file; checked before any query
  mapfile -t refs < <(printf '%s\n' "${queries[@]}" "${expects[@]}" | grep -o '{{[a-z_][a-z0-9_]*}}' | sort -u || true)
  for ref in "${refs[@]}"; do
    key="${ref#\{\{}"
    key="${key%\}\}}"
    if [[ -n "${given[$key]+set}" ]]; then
      value=${given[$key]}
    else
      local env_name="OBS_PARAM_${key^^}"
      if [[ -n "${!env_name+set}" ]]; then
        value=${!env_name}
      else
        value="$(KEY="$key" yq -r '.params[strenv(KEY)] // ""' "$FILE")"
        if [[ -z "$value" ]]; then
          printf 'set %s needs the parameter %s: pass %s=<value>\n' "$set" "$key" "$key" >&2
          exit 2
        fi
      fi
    fi
    [[ "$value" =~ $SAFE_VALUE ]] || {
      printf 'parameter %s has an unsafe value (allowed: %s)\n' "$key" "$SAFE_VALUE" >&2
      exit 2
    }
    for i in "${!queries[@]}"; do
      queries[i]="${queries[i]//"$ref"/$value}"
      expects[i]="${expects[i]//"$ref"/$value}"
    done
  done
  for i in "${!expects[@]}"; do
    [[ "${expects[i]}" =~ ^(==|!=|>=|<=|>|<)\ +[-+]?[0-9.]+([eE][-+]?[0-9]+)?$ ]] || {
      printf 'check %s: expect must be "<op> <number>", got "%s"\n' "${names[i]}" "${expects[i]}" >&2
      exit 2
    }
  done

  prepare_transport
  n=${#names[@]}
  for ((i = 0; i < n; i++)); do pending+=("$i"); done
  start=$SECONDS
  while ((${#pending[@]} > 0)); do
    next=()
    # One elapsed time per round, so every check of a round is judged against the same clock
    elapsed=$((SECONDS - start))
    for i in "${pending[@]}"; do
      read -r op number <<<"${expects[i]}"
      if evaluate "${queries[i]}" && meets "$VALUE" "$op" "$number"; then
        result[i]=PASS
        values[i]=$VALUE
        continue
      fi
      values[i]=$VALUE
      if ((elapsed >= windows[i])); then
        result[i]=FAIL
      else
        next+=("$i")
      fi
    done
    pending=("${next[@]}")
    if ((${#pending[@]} > 0)); then sleep "$interval"; fi
  done

  for ((i = 0; i < n; i++)); do
    if [[ "${result[i]}" == PASS ]]; then
      printf 'PASS  %s  %s\n' "${names[i]}" "${values[i]}"
    else
      status=1
      printf 'FAIL  %s  %s  (expected %s)\n' "${names[i]}" "${values[i]}" "${expects[i]}"
      if [[ -n "${hints[i]}" ]]; then printf '      hint: %s\n' "${hints[i]}"; fi
    fi
  done
  return "$status"
}

(($# >= 1)) || usage
command=$1
shift
case "$command" in
  query) cmd_query "$@" ;;
  check) cmd_check "$@" ;;
  list) cmd_list "$@" ;;
  *) usage ;;
esac
