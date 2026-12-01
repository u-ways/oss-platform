# shellcheck shell=bash
# Helpers for the policy guardrails (design D9 of add-policy-guardrails). Source it after
# common.sh. It sets no shell options and talks to no cluster unless a function says so (those
# need scripts/lib/kube.sh too).
#
#   POLICIES_DIR                 policies/ (OSS_POLICIES_DIR overrides it in tests)
#   GK_DIR                       platform/gatekeeper (OSS_GATEKEEPER_DIR overrides it in tests)
#   GK_CHART_CACHE               verified chart archives (default ~/.cache/oss-platform/charts)
#   GK_NS, GK_RELEASE            gatekeeper-system, gatekeeper
#   GK_FIELD_MANAGER             policy-guardrails: the field manager of every apply
#   GK_LABELS                    the labels every template and constraint carries (key=value)
#   GK_WEBHOOK_SELECTOR          the label of the controller-manager (webhook) pods
#   GK_AUDIT_SELECTOR            the label of the audit pod
#   VERIFY_LABEL                 oss-platform.dev/verify=policy-guardrails (throwaway namespaces)
#
#   policy_dirs                  the policy folders under POLICIES_DIR, sorted, one per line
#                                (every folder but _fixtures)
#   policy_examples <dir>        the top-level examples of a policy folder (allowed-*.yaml and
#                                denied-*.yaml, not examples/reviews/), sorted
#   fixture_namespaces           the names of the fixture namespaces
#   fixture_environment <ns>     the openchoreo.dev/environment label of a fixture namespace
#                                (empty when it has none); fails for an unknown namespace
#   fixture_is_control_plane <ns>
#                                true when the fixture carries openchoreo.dev/control-plane=true
#   gk_chart_archive             print the path of the verified Gatekeeper chart archive: pulled
#                                into GK_CHART_CACHE when missing, then checked against
#                                GATEKEEPER_CHART_SHA256; a mismatch deletes it and dies before
#                                anything else happens (call load_versions first)
#   gk_image_args                print the helm --set-string arguments that pin every image by
#                                tag@digest from versions.env, one per line (design D1)
#   gk_expected_values           the user-supplied values Helm should report for the release:
#                                the values file plus gk_image_args, as sorted JSON
#   test_namespace_for <ns>      the live namespace an example of fixture namespace <ns> is
#                                replayed in: guardrails-test-<environment>, default for the
#                                control-plane fixture, guardrails-test-unpoliced otherwise
#   denial_tags                  read kubectl's output on stdin and print every [constraint] tag
#                                of a Gatekeeper denial, sorted and unique, without brackets
#   denial_lines                 read kubectl's output on stdin and print every denial as
#                                "[<constraint>] <message>", one per line, in order
#   named_check_for <policy>/<file>
#                                the stable check id (design D8) that replays that example,
#                                or nothing
#   gk_pods <selector>           the names of the Running Gatekeeper pods with that label
#                                (needs kube.sh)
#   template_state <name>        "ready" once the ConstraintTemplate is created and every running
#                                webhook pod reports it at its current generation without
#                                errors; "errors: <pod>: <message>…" when any pod reports
#                                errors at the current generation (an error of an older
#                                generation only means "not loaded yet"); otherwise
#                                "waiting: <reason>" (needs kube.sh)
#   constraint_state <kind> <name>
#                                "ready" once every running Gatekeeper pod (webhook and audit)
#                                reports the constraint enforced at its current generation;
#                                otherwise "waiting: <reason>" (needs kube.sh)

# shellcheck disable=SC2034 # used by the scripts that source this file
{
  POLICIES_DIR="${OSS_POLICIES_DIR:-$ROOT/policies}"
  GK_DIR="${OSS_GATEKEEPER_DIR:-$ROOT/platform/gatekeeper}"
  GK_CHART_CACHE="${OSS_CHART_CACHE:-$HOME/.cache/oss-platform/charts}"
  GK_NS=gatekeeper-system
  GK_RELEASE=gatekeeper
  GK_FIELD_MANAGER=policy-guardrails
  GK_LABELS=(app.kubernetes.io/part-of=oss-platform app.kubernetes.io/component=policy-guardrails)
  GK_WEBHOOK_SELECTOR=gatekeeper.sh/operation=webhook
  GK_AUDIT_SELECTOR=gatekeeper.sh/operation=audit
  VERIFY_LABEL=oss-platform.dev/verify=policy-guardrails
}

policy_dirs() {
  local dir
  for dir in "$POLICIES_DIR"/*/; do
    [[ -d "$dir" ]] || continue
    dir="${dir%/}"
    [[ "${dir##*/}" != _fixtures ]] || continue
    printf '%s\n' "$dir"
  done | LC_ALL=C sort
}

policy_examples() {
  local file
  for file in "$1"/examples/allowed-*.yaml "$1"/examples/denied-*.yaml; do
    if [[ -f "$file" ]]; then printf '%s\n' "$file"; fi
  done | LC_ALL=C sort
}

# _fixtures_file: the namespace fixtures
_fixtures_file() {
  printf '%s\n' "$POLICIES_DIR/_fixtures/namespaces.yaml"
}

fixture_namespaces() {
  yq -N 'select(.kind == "Namespace") | .metadata.name' "$(_fixtures_file)"
}

fixture_environment() {
  local out
  out="$(NS="$1" yq -N 'select(.kind == "Namespace" and .metadata.name == strenv(NS)) |
    (.metadata.labels["openchoreo.dev/environment"] // "-")' "$(_fixtures_file)")" || return 1
  [[ -n "$out" ]] || return 1
  [[ "$out" != - ]] || out=""
  printf '%s\n' "$out"
}

fixture_is_control_plane() {
  local out
  out="$(NS="$1" yq -N 'select(.kind == "Namespace" and .metadata.name == strenv(NS)) |
    (.metadata.labels["openchoreo.dev/control-plane"] // "")' "$(_fixtures_file)")" || return 1
  [[ "$out" == true ]]
}

gk_chart_archive() {
  local version="${GATEKEEPER_VERSION#v}" archive tmp out actual
  archive="$GK_CHART_CACHE/gatekeeper-$version.tgz"
  if [[ ! -f "$archive" ]]; then
    mkdir -p "$GK_CHART_CACHE"
    tmp="$(mktemp -d "$GK_CHART_CACHE/.pull.XXXXXX")"
    if ! out="$(helm pull gatekeeper --repo "$GATEKEEPER_CHART_REPO" --version "$version" --destination "$tmp" 2>&1)"; then
      rm -rf "$tmp"
      die "cannot pull chart gatekeeper $version from $GATEKEEPER_CHART_REPO: ${out%%$'\n'*}"
    fi
    if [[ ! -f "$tmp/gatekeeper-$version.tgz" ]]; then
      rm -rf "$tmp"
      die "helm pull of gatekeeper $version did not write gatekeeper-$version.tgz"
    fi
    mv "$tmp/gatekeeper-$version.tgz" "$archive"
    rm -rf "$tmp"
  fi
  if ! printf '%s  %s\n' "$GATEKEEPER_CHART_SHA256" "$archive" | sha256sum -c --status 2>/dev/null; then
    actual="$(sha256sum "$archive" | cut -d' ' -f1)"
    rm -f "$archive"
    die "checksum mismatch for chart gatekeeper $version: expected $GATEKEEPER_CHART_SHA256, got $actual (the archive was deleted; nothing was applied)"
  fi
  printf '%s\n' "$archive"
}

gk_image_args() {
  local tag="v${GATEKEEPER_VERSION#v}"
  printf '%s\n' \
    "image.release=$tag@$GATEKEEPER_IMAGE_DIGEST" \
    "preInstall.crdRepository.image.repository=openpolicyagent/gatekeeper-crds" \
    "preInstall.crdRepository.image.tag=$tag@$GATEKEEPER_CRDS_IMAGE_DIGEST" \
    "postInstall.labelNamespace.image.tag=$tag@$GATEKEEPER_CRDS_IMAGE_DIGEST" \
    "postInstall.probeWebhook.image.tag=$GATEKEEPER_PROBE_IMAGE_VERSION@$GATEKEEPER_PROBE_IMAGE_DIGEST"
}

gk_expected_values() {
  local expr=". " pair
  while IFS= read -r pair; do
    expr+=" | .${pair%%=*} = \"${pair#*=}\""
  done < <(gk_image_args)
  yq -o=json -I=0 "$expr" "$GK_DIR/values.yaml" | jq -cS .
}

test_namespace_for() {
  local env
  env="$(fixture_environment "$1")" || return 1
  if [[ -n "$env" ]]; then
    printf 'guardrails-test-%s\n' "$env"
  elif fixture_is_control_plane "$1"; then
    printf 'default\n'
  else
    printf 'guardrails-test-unpoliced\n'
  fi
}

denial_tags() {
  grep -oE '\[[a-z0-9]([-a-z0-9]*[a-z0-9])?\]' | tr -d '[]' | LC_ALL=C sort -u || true
}

denial_lines() {
  grep -oE '\[[a-z0-9]([-a-z0-9]*[a-z0-9])?\] .*' || true
}

named_check_for() {
  case "$1" in
    vulnerability-scan/denied-deployment-vulnerable) echo deny-vulnerable-image-deployment ;;
    vulnerability-scan/denied-rollout-vulnerable) echo deny-vulnerable-image-rollout ;;
    code-coverage/denied-deployment-missing-sha) echo deny-missing-commit-sha-deployment ;;
    code-coverage/denied-rollout-missing-sha) echo deny-missing-commit-sha-rollout ;;
    code-coverage/denied-deployment-unknown-sha) echo deny-unknown-commit-sha ;;
    root-prevention/denied-deployment-unset-uid) echo deny-root-container-deployment ;;
    root-prevention/denied-rollout-root) echo deny-root-container-rollout ;;
    root-prevention/denied-pod-root) echo deny-root-pod ;;
    require-rollout/denied-deployment-in-production) echo deny-plain-deployment-in-production ;;
    require-rollout/denied-rollout-no-strategy) echo deny-rollout-without-strategy ;;
    require-rollout/denied-replicaset-in-production) echo deny-replicaset-in-production ;;
    require-rollout/denied-bare-pod-in-production) echo deny-bare-pod-in-production ;;
    cell-labels/denied-environment-label-override) echo deny-cell-label-override ;;
    require-rollout/allowed-deployment-replicas-zero) echo allow-replicas-zero-in-production ;;
    require-rollout/allowed-deployment-staging) echo allow-deployment-outside-production ;;
    *) ;;
  esac
}

gk_pods() {
  kubectl -n "$GK_NS" get pods -l "$1" --field-selector=status.phase=Running \
    -o 'jsonpath={range .items[*]}{.metadata.name}{"\n"}{end}'
}

# _pods_json <selector>…: the Running Gatekeeper pods with any of the labels, as a JSON array
_pods_json() {
  local selector
  for selector in "$@"; do
    gk_pods "$selector"
  done | sed '/^$/d' | jq -R . | jq -cs .
}

template_state() {
  local name=$1 json pods
  pods="$(_pods_json "$GK_WEBHOOK_SELECTOR")" || pods='[]'
  if ! json="$(kubectl get constrainttemplate "$name" -o json 2>/dev/null)"; then
    printf 'waiting: ConstraintTemplate %s not found\n' "$name"
    return 0
  fi
  # Only errors reported at the current generation count: after a fixed template is applied, the
  # pods' entries of the previous generation still hold the old error until they reconcile.
  jq -r --argjson pods "$pods" '
    .metadata.generation as $g | (.status.byPod // []) as $by
    | [$by[] | select(.observedGeneration == $g and ((.errors // []) | length > 0))
        | "\(.id): \([.errors[] | .message // tostring] | join("; "))"] as $errs
    | if ($errs | length) > 0 then "errors: " + ($errs | join(" | "))
      elif .status.created != true then "waiting: status.created is not true"
      elif ($pods | length) == 0 then "waiting: no running webhook pod"
      else [$pods[] | . as $p | select([$by[] | select(.id == $p and .observedGeneration == $g)] | length == 0)] as $missing
        | if ($missing | length) > 0 then "waiting: not loaded at generation \($g) by " + ($missing | join(", "))
          else "ready" end
      end' <<<"$json"
}

constraint_state() {
  local kind=$1 name=$2 json pods
  pods="$(_pods_json "$GK_WEBHOOK_SELECTOR" "$GK_AUDIT_SELECTOR")" || pods='[]'
  if ! json="$(kubectl get "${kind,,}.constraints.gatekeeper.sh" "$name" -o json 2>/dev/null)"; then
    printf 'waiting: %s %s not found\n' "$kind" "$name"
    return 0
  fi
  jq -r --argjson pods "$pods" '
    .metadata.generation as $g | (.status.byPod // []) as $by
    | if ($pods | length) == 0 then "waiting: no running Gatekeeper pod"
      else [$pods[] | . as $p | select([$by[] | select(.id == $p and .enforced == true and .observedGeneration == $g)] | length == 0)] as $missing
        | if ($missing | length) > 0 then "waiting: not enforced at generation \($g) by " + ($missing | join(", "))
          else "ready" end
      end' <<<"$json"
}
