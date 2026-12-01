# shellcheck shell=bash
# A fake Prometheus query API for tests/observability (not a test: no .bats ending). Run as
#   bash prom-answer.bash <url-encoded query>
# It decodes the query, appends it to $QUERY_LOG and prints the HTTP status on the first line and
# Prometheus's JSON answer after it. The answer comes from the first line of $ANSWERS whose
# pattern (a fixed substring of the decoded query) matches: "<pattern><TAB><answer>", where the
# answer is a number, none (no data), many (two series), NaN, error:<message> (HTTP 400), or a
# comma-separated list taken one per call (the last one repeats). Default: 1.
q="${1//+/ }"
q="$(printf '%b' "${q//%/\\x}")"
printf '%s\n' "$q" >>"${QUERY_LOG:-/dev/null}"
value=1
n=0
while IFS=$'\t' read -r pattern answer; do
  n=$((n + 1))
  [[ -n "$pattern" && "$q" == *"$pattern"* ]] || continue
  value=$answer
  if [[ "$value" == *,* ]]; then
    counter="${ANSWERS}.count.$n"
    i="$(cat "$counter" 2>/dev/null || echo 0)"
    printf '%s\n' "$((i + 1))" >"$counter"
    IFS=, read -ra list <<<"$value"
    ((i < ${#list[@]})) || i=$((${#list[@]} - 1))
    value=${list[$i]}
  fi
  break
done <"${ANSWERS:-/dev/null}"
case "$value" in
  none) printf '200\n{"status":"success","data":{"resultType":"vector","result":[]}}\n' ;;
  many) printf '200\n{"status":"success","data":{"resultType":"vector","result":[{"metric":{"namespace":"a"},"value":[1,"1"]},{"metric":{"namespace":"b"},"value":[1,"2"]}]}}\n' ;;
  error:*) printf '400\n{"status":"error","errorType":"bad_data","error":"%s"}\n' "${value#error:}" ;;
  *) printf '200\n{"status":"success","data":{"resultType":"vector","result":[{"metric":{},"value":[1,"%s"]}]}}\n' "$value" ;;
esac
