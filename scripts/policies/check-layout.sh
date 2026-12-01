#!/usr/bin/env bash
# Check the structure of a policies tree (design D9 of add-policy-guardrails, rules 1 to 9):
#   1. folders: README.md, _fixtures/ and one folder per policy with template.yaml,
#      constraint.yaml, suite.yaml and examples/ (allowed-*.yaml, denied-*.yaml and an optional
#      reviews/ folder of AdmissionReviews); nothing else
#   2. templates: templates.gatekeeper.sh/v1, a structural schema, one target with one code[]
#      entry (engine Rego, source.version "v1"), no legacy rego field, name = lower-cased kind
#   3. constraints: kind = the template's kind, a name unique across folders, enforcement deny
#   4. kinds: the workload constraints match apps/Deployment and argoproj.io/Rollout; the root
#      constraint also ""/Pod; the Rollout constraint also autoscaling/Scale, apps/ReplicaSet
#      and ""/Pod
#   5. selectors: CVE, coverage and root select openchoreo.dev/environment in [staging,
#      production], the Rollout constraint [production]; the cell-label constraint selects no
#      namespace and matches only openchoreo.dev/ProjectReleaseBinding
#   6. suites: one test named after the constraint; every example referenced by exactly one
#      case named after its file; allowed cases assert only `violations: no`; denied cases
#      assert a message; namespaced cases list ../_fixtures/namespaces.yaml as inventory
#   7. examples: one document; a namespaced object sits in a fixture namespace; an
#      AdmissionReview (only under examples/reviews/) has request.namespace equal to
#      request.object.metadata.namespace, and that is a fixture namespace (a review of a
#      cluster-scoped Namespace has no object namespace, and a request namespace, if any, equal
#      to the Namespace's name; like a Namespace example, it needs no inventory)
#   8. policies/README.md mentions every constraint name
#   9. data keys: no vulnerabilityData key holds a digest (@); every coverageData key is 7 to 40
#      lower-case hex characters and quoted in the file
#
# Usage: scripts/policies/check-layout.sh [policies-dir]   (default: policies/)
# Output: one "<file>: <problem>" line per problem on stdout.
# Exit codes: 0 no problem; 1 problems found.
set -euo pipefail
# shellcheck source=scripts/lib/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/../lib/common.sh"

require_cmd yq jq
dir="${1:-$ROOT/policies}"
[[ -d "$dir" ]] || die "no policies folder at $dir"
dir="$(cd "$dir" && pwd -P)"
base="$(dirname "$dir")"
problems=0
FIXTURE_FILE=../_fixtures/namespaces.yaml
ENV_LABEL=openchoreo.dev/environment
TAB=$'\t'

# The kinds each workload constraint must match, by constraint kind (rule 4)
declare -A REQUIRED_KINDS=(
  [VulnerabilityScan]="apps/Deployment argoproj.io/Rollout"
  [CodeCoverageSimple]="apps/Deployment argoproj.io/Rollout"
  [FalcoRootPrevention]="apps/Deployment argoproj.io/Rollout /Pod"
  [K8sRequireArgoRollout]="apps/Deployment argoproj.io/Rollout autoscaling/Scale apps/ReplicaSet /Pod"
)
# The environments each workload constraint selects, by constraint kind (rule 5)
declare -A SELECTED_ENVIRONMENTS=(
  [VulnerabilityScan]="staging production"
  [CodeCoverageSimple]="staging production"
  [FalcoRootPrevention]="staging production"
  [K8sRequireArgoRollout]="production"
)

rel() {
  printf '%s' "${1#"$base"/}"
}

problem() {
  printf '%s: %s\n' "$(rel "$1")" "$2"
  problems=$((problems + 1))
}

# --- loading ---------------------------------------------------------------------------------
# Every YAML file is read once: JSON[file] is its first document as compact JSON, DOCS[file]
# its number of documents. A file that does not parse is reported and left out.

declare -A JSON=() DOCS=() FIXTURE_NS=() CONSTRAINT_OF=()
constraint_names=()

# _load <file>…: fill JSON and DOCS from one yq run
_load() {
  local path index json
  while IFS="$TAB" read -r path index json; do
    DOCS[$path]=$((${DOCS[$path]:-0} + 1))
    if [[ "$index" == 0 ]]; then JSON[$path]=$json; fi
  done < <(yq e -o=json -I=0 '[filename, di, .]' "$@" | jq -r '"\(.[0])\t\(.[1])\t\(.[2] | tojson)"')
}

load_all() {
  local files=() file
  mapfile -t files < <(find "$dir" -type f -name '*.yaml' | LC_ALL=C sort)
  ((${#files[@]} > 0)) || return 0
  if ! _load "${files[@]}" 2>/dev/null; then
    for file in "${files[@]}"; do
      if ! _load "$file" 2>/dev/null; then problem "$file" "is not valid YAML"; fi
    done
  fi
}

# json_of <file>: the loaded JSON of the file, or "null"
json_of() {
  printf '%s\n' "${JSON[$1]:-null}"
}

load_all

# --- rule 1: folders ---------------------------------------------------------------------------

policies=()
shopt -s nullglob dotglob
for entry in "$dir"/*; do
  name="${entry##*/}"
  if [[ -d "$entry" ]]; then
    if [[ "$name" == _fixtures ]]; then continue; fi
    if [[ "$name" == [._]* ]]; then
      problem "$entry" "unexpected folder: policies/ holds README.md, _fixtures/ and one folder per policy"
      continue
    fi
    policies+=("$entry")
  elif [[ "$name" != README.md ]]; then
    problem "$entry" "unexpected file: policies/ holds README.md, _fixtures/ and one folder per policy"
  fi
done

if [[ -f "$dir/_fixtures/namespaces.yaml" ]]; then
  while IFS= read -r ns; do
    if [[ -n "$ns" ]]; then FIXTURE_NS[$ns]=1; fi
  done < <(yq -N 'select(.kind == "Namespace") | .metadata.name' "$dir/_fixtures/namespaces.yaml" 2>/dev/null || true)
else
  problem "$dir" "missing _fixtures/namespaces.yaml (the namespaces every namespaced case lists as inventory)"
fi

check_folder() {
  local p=$1 f name kind
  for f in template.yaml constraint.yaml suite.yaml; do
    [[ -f "$p/$f" ]] || problem "$p" "missing $f"
  done
  if [[ ! -d "$p/examples" ]]; then
    problem "$p" "missing examples/"
    return 0
  fi
  for kind in allowed denied; do
    f=("$p"/examples/"$kind"-*.yaml)
    ((${#f[@]} > 0)) || problem "$p" "missing an examples/$kind-*.yaml example"
  done
  for f in "$p"/*; do
    case "${f##*/}" in
      template.yaml | constraint.yaml | suite.yaml) ;;
      examples) [[ -d "$f" ]] || problem "$f" "unexpected file: examples must be a folder" ;;
      *) problem "$f" "unexpected $([[ -d "$f" ]] && echo folder || echo file): a policy folder holds template.yaml, constraint.yaml, suite.yaml and examples/" ;;
    esac
  done
  for f in "$p"/examples/* "$p"/examples/reviews/*; do
    name="${f##*/}"
    if [[ -d "$f" ]]; then
      [[ "$f" == "$p/examples/reviews" ]] ||
        problem "$f" "unexpected folder: examples/reviews/ is the only folder allowed inside examples/"
    elif [[ "$name" != allowed-*.yaml && "$name" != denied-*.yaml ]]; then
      problem "$f" "unexpected file: examples are named allowed-*.yaml or denied-*.yaml"
    fi
  done
}

# --- rules 2 and 3: template and constraint ------------------------------------------------------

check_template() {
  local file="$1/template.yaml" api structural legacy code kind name
  TEMPLATE_KIND=""
  [[ -f "$file" && -n "${JSON[$file]:-}" ]] || return 0
  IFS="$TAB" read -r api structural legacy code kind name < <(json_of "$file" | jq -r '[
    (.apiVersion // ""),
    (.spec.crd.spec.validation.openAPIV3Schema.type == "object"),
    ([.spec.targets[]? | has("rego")] | any),
    ((.spec.targets | length) == 1 and (.spec.targets[0].code | length) == 1
      and .spec.targets[0].code[0].engine == "Rego" and .spec.targets[0].code[0].source.version == "v1"
      and ((.spec.targets[0].code[0].source.rego // "") | length) > 0),
    (.spec.crd.spec.names.kind // "-"),
    (.metadata.name // "-")
  ] | map(tostring | if . == "" then "-" else . end) | @tsv' 2>/dev/null || echo "-")
  [[ "$api" == templates.gatekeeper.sh/v1 ]] ||
    problem "$file" "apiVersion must be templates.gatekeeper.sh/v1 (found $api)"
  [[ "$structural" == true ]] ||
    problem "$file" "needs a structural parameter schema: spec.crd.spec.validation.openAPIV3Schema with type: object"
  if [[ "$legacy" == true ]]; then
    problem "$file" "uses the legacy spec.targets[].rego field (Rego v0); declare the policy under code[] with engine: Rego and source.version: \"v1\""
  fi
  [[ "$code" == true ]] ||
    problem "$file" "needs exactly one target with exactly one code[] entry: engine: Rego, source.version: \"v1\" and source.rego"
  [[ "$kind" != - && "$name" == "${kind,,}" ]] ||
    problem "$file" "metadata.name '$name' must be the lower-cased kind '${kind,,}'"
  TEMPLATE_KIND=$kind
}

# selector_for <environment…>: the canonical namespaceSelector, normalised
selector_for() {
  jq -cnS --arg key "$ENV_LABEL" '{matchExpressions: [{key: $key, operator: "In", values: ($ARGS.positional | sort)}]}' \
    --args "$@"
}

check_constraint() {
  local file="$1/constraint.yaml" api kind name action pairs selector selects vuln_keys has_coverage want pair key
  CONSTRAINT_NAME=""
  [[ -f "$file" && -n "${JSON[$file]:-}" ]] || return 0
  IFS="$TAB" read -r api kind name action pairs selector selects vuln_keys has_coverage < <(json_of "$file" | jq -r '[
    (.apiVersion // ""), (.kind // "-"), (.metadata.name // "-"), (.spec.enforcementAction // "-"),
    ([.spec.match.kinds[]? | .apiGroups[] as $g | .kinds[] | "\($g)/\(.)"] | join(" ")),
    (.spec.match.namespaceSelector // {} | (.matchExpressions[]?.values |= sort) | (.matchExpressions //= []) | tojson),
    ((.spec.match | has("namespaceSelector") or has("namespaces"))),
    ((.spec.parameters.vulnerabilityData // {}) | keys | tojson),
    ((.spec.parameters | type == "object") and (.spec.parameters | has("coverageData")))
  ] | map(tostring | if . == "" then "-" else . end) | @tsv')
  CONSTRAINT_NAME=$name
  [[ "$api" == constraints.gatekeeper.sh/v1beta1 ]] ||
    problem "$file" "apiVersion must be constraints.gatekeeper.sh/v1beta1"
  [[ "$kind" == "${TEMPLATE_KIND:-}" ]] ||
    problem "$file" "constraint $name has kind '$kind', but the template defines '${TEMPLATE_KIND:-}'"
  if [[ -n "${CONSTRAINT_OF[$name]:-}" ]]; then
    problem "$file" "constraint name $name is already used by ${CONSTRAINT_OF[$name]}"
  else
    CONSTRAINT_OF[$name]="$(rel "$file")"
    constraint_names+=("$name")
  fi
  [[ "$action" == deny ]] ||
    problem "$file" "constraint $name must set enforcementAction: deny (found '$action')"

  # rule 4: kinds
  for want in ${REQUIRED_KINDS[$kind]:-}; do
    if [[ " $pairs " != *" $want "* ]]; then
      pair="$want"
      [[ "$pair" != /* ]] || pair="\"\"$pair"
      problem "$file" "constraint $name must list $pair in match.kinds"
    fi
  done

  # rule 5: selectors
  if [[ -n "${SELECTED_ENVIRONMENTS[$kind]:-}" ]]; then
    # shellcheck disable=SC2086 # the environments are split on purpose
    want="$(selector_for ${SELECTED_ENVIRONMENTS[$kind]})"
    [[ "$(jq -cS . <<<"$selector")" == "$want" ]] ||
      problem "$file" "constraint $name must select namespaces only by $ENV_LABEL In [${SELECTED_ENVIRONMENTS[$kind]// /, }] (found $selector)"
  fi
  if [[ "$kind" == ProtectedCellLabels ]]; then
    if [[ "$selects" == true ]]; then
      problem "$file" "constraint $name must not select namespaces: bindings live in every control-plane namespace"
    fi
    [[ "$pairs" == openchoreo.dev/ProjectReleaseBinding ]] ||
      problem "$file" "constraint $name must match only openchoreo.dev/ProjectReleaseBinding (found $pairs)"
  fi

  # rule 9: data keys
  while IFS= read -r key; do
    problem "$file" "vulnerabilityData key '$key' holds a digest; key scan data by the reference without its digest or by the repository"
  done < <(jq -r '.[] | select(contains("@"))' <<<"$vuln_keys")
  if [[ "$has_coverage" == true ]]; then
    check_coverage_keys "$file"
  fi
}

# check_coverage_keys <file>: the quoting needs the YAML node style, so yq reads the file again
check_coverage_keys() {
  local file=$1 key style
  while IFS="$TAB" read -r key style; do
    [[ -n "$key" ]] || continue
    if [[ ! "$key" =~ ^[0-9a-f]{7,40}$ ]]; then
      problem "$file" "coverageData key '$key' must be the commit-sha value: 7 to 40 lower-case hex characters"
    elif [[ "$style" != double && "$style" != single ]]; then
      problem "$file" "coverageData key $key must be quoted, so YAML never reads it as a number"
    fi
  done < <(yq -o=json -I=0 '[.spec.parameters.coverageData // {} | keys | .[] | [., style]]' "$file" | jq -r '.[] | @tsv')
}

# --- rules 6 and 7: suites and examples ----------------------------------------------------------

# scope_of <file>: "cluster", "review" or "namespaced"
scope_of() {
  case "$(json_of "$1" | jq -r 'if .kind == "AdmissionReview" then "review/\(.request.object.kind // "")" else (.kind // "") end' 2>/dev/null)" in
    Namespace | review/Namespace) echo cluster ;;
    review/*) echo review ;;
    *) echo namespaced ;;
  esac
}

check_example() {
  local file=$1 kind ns rns ons okind oname
  if [[ "${DOCS[$file]:-0}" != 1 ]]; then
    problem "$file" "an example holds exactly one YAML document (found ${DOCS[$file]:-0})"
    return 0
  fi
  IFS="$TAB" read -r kind ns rns ons okind oname < <(json_of "$file" | jq -r '[(.kind // "-"), (.metadata.namespace // "-"),
    (.request.namespace // "-"), (.request.object.metadata.namespace // "-"), (.request.object.kind // "-"),
    (.request.object.metadata.name // "-")] | map(tostring | if . == "" then "-" else . end) | @tsv')
  case "$kind" in
    Namespace) ;;
    AdmissionReview)
      [[ "$file" == */examples/reviews/* ]] ||
        problem "$file" "an AdmissionReview belongs under examples/reviews/ (gator verify runs it, the cross-policy check and the live replay cannot)"
      if [[ "$okind" == Namespace ]]; then
        # a Namespace is cluster-scoped: no object namespace, and a request namespace, if any, is its name
        [[ "$ons" == - && ("$rns" == - || "$rns" == "$oname") ]] ||
          problem "$file" "a Namespace review has no request.object.metadata.namespace, and request.namespace, if set, is the Namespace's name '$oname' (found '$rns' and '$ons')"
      else
        [[ "$rns" == "$ons" && -n "${FIXTURE_NS[$rns]:-}" ]] ||
          problem "$file" "request.namespace '$rns' and request.object.metadata.namespace '$ons' must be the same fixture namespace"
      fi
      ;;
    *)
      if [[ "$file" == */examples/reviews/* ]]; then
        problem "$file" "examples/reviews/ holds only AdmissionReview requests"
      fi
      [[ -n "${FIXTURE_NS[$ns]:-}" ]] ||
        problem "$file" "metadata.namespace '$ns' is not a fixture namespace (${!FIXTURE_NS[*]})"
      ;;
  esac
}

check_suite() {
  local p=$1 file="$1/suite.yaml" header name object allowed_ok has_message has_inventory stem f key
  local -A refs=()
  [[ -f "$file" && -n "${JSON[$file]:-}" ]] || return 0
  header="$(json_of "$file" | jq -r '[(.kind == "Suite" and .apiVersion == "test.gatekeeper.sh/v1alpha1" and (.tests | length) == 1),
    (.tests[0].name // "-"), (.tests[0].template == "template.yaml" and .tests[0].constraint == "constraint.yaml")] | map(tostring | if . == "" then "-" else . end) | @tsv')"
  IFS="$TAB" read -r f name key <<<"$header"
  [[ "$f" == true ]] || problem "$file" "must be one test.gatekeeper.sh/v1alpha1 Suite with exactly one test"
  [[ "$name" == "${CONSTRAINT_NAME:-}" ]] ||
    problem "$file" "the test must be named after the constraint, ${CONSTRAINT_NAME:-}"
  [[ "$key" == true ]] || problem "$file" "the test must use template: template.yaml and constraint: constraint.yaml"
  while IFS="$TAB" read -r name object allowed_ok has_message has_inventory; do
    if [[ "$object" == - || ! -f "$p/$object" ]]; then
      problem "$file" "case $name: object '$object' does not exist"
      continue
    fi
    refs[$object]=$((${refs[$object]:-0} + 1))
    stem="${object##*/}"
    stem="${stem%.yaml}"
    [[ "$name" == "$stem" ]] || problem "$file" "case $name: the name must equal the file name $stem"
    case "$stem" in
      allowed-*)
        [[ "$allowed_ok" == true ]] || problem "$file" "case $name: an allowed case asserts only violations: no" ;;
      denied-*)
        [[ "$has_message" == true ]] || problem "$file" "case $name: a denied case must assert at least one message" ;;
    esac
    if [[ "$(scope_of "$p/$object")" != cluster && "$has_inventory" != true ]]; then
      problem "$file" "case $name: a namespaced case must list $FIXTURE_FILE as inventory, or gator reports the selector error as a violation"
    fi
  done < <(json_of "$file" | jq -r --arg fixture "$FIXTURE_FILE" '.tests[0].cases[]? | [
    (.name // "-"), (.object // "-"),
    (([.assertions[]? | to_entries[] | "\(.key)=\(.value)"]) == ["violations=no"]),
    ([.assertions[]? | select((.message // "") != "")] | length > 0),
    ((.inventory // []) | index($fixture) != null)
  ] | map(tostring | if . == "" then "-" else . end) | @tsv')
  for f in "$p"/examples/*.yaml "$p"/examples/reviews/*.yaml; do
    key="${f#"$p"/}"
    case "${refs[$key]:-0}" in
      1) ;;
      0) problem "$f" "not referenced by any case of $(rel "$file")" ;;
      *) problem "$f" "referenced by ${refs[$key]} cases of $(rel "$file"); reference it once" ;;
    esac
    check_example "$f"
  done
}

for p in "${policies[@]}"; do
  check_folder "$p"
  check_template "$p"
  check_constraint "$p"
  check_suite "$p"
done

# --- rule 8: catalogue ---------------------------------------------------------------------------

if [[ ! -f "$dir/README.md" ]]; then
  problem "$dir" "missing README.md (the policy catalogue)"
else
  for name in "${constraint_names[@]}"; do
    grep -qF -- "$name" "$dir/README.md" || problem "$dir/README.md" "does not mention constraint $name"
  done
fi

((problems == 0))
