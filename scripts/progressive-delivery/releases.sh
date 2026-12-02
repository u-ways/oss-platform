# shellcheck shell=bash
# Release records (design D8 of add-progressive-delivery). Source it after common.sh and
# progressive-delivery/lib.sh; the cluster helpers also need scripts/lib/kube.sh.
#
#   RELEASES_DIR                     $PD_ROOT/releases
#   record_dir <component> <ns>      print releases/<ns>/<component>
#   clean_release                    filter: a ComponentRelease (YAML or JSON on stdin) as a
#                                    cleaned snapshot on stdout: no uid, resourceVersion,
#                                    generation, creationTimestamp, managedFields,
#                                    ownerReferences, status or last-applied annotation
#   missing_owner <component> <ns> <project>
#                                    print the first missing owner of a production release (the
#                                    Component, the Project, its production ProjectReleaseBinding,
#                                    its production cell namespace) and return 1; return 0 when
#                                    all exist
#   validate_snapshot <file> <component> <ns>
#                                    check one snapshot file without a cluster: exactly one YAML
#                                    document, a ComponentRelease of openchoreo.dev/v1alpha1 named
#                                    after the file, in <ns>, owned by <component>; print the
#                                    problem and return 1
#   validate_record <component> <ns> check a record without a cluster, before anything reads or
#                                    applies it: production.yaml is exactly one document, the
#                                    ReleaseBinding <component>-production in <ns> for environment
#                                    production owned by <component>, its spec.releaseName is a DNS
#                                    label, and the snapshot it names passes validate_snapshot;
#                                    print the first problem and return 1
#   apply_record <component> <ns>    validate_record, then apply the snapshot that production.yaml
#                                    names, then production.yaml, server-side with FIELD_MANAGER;
#                                    return 1 naming the failure

RELEASES_DIR="$PD_ROOT/releases"
DNS_LABEL='^[a-z0-9]([-a-z0-9]*[a-z0-9])?$'

record_dir() {
  printf '%s/%s/%s\n' "$RELEASES_DIR" "$2" "$1"
}

clean_release() {
  yq -P -o=yaml 'del(.metadata.uid, .metadata.resourceVersion, .metadata.generation, .metadata.creationTimestamp,
      .metadata.managedFields, .metadata.ownerReferences, .metadata.selfLink, .status,
      .metadata.annotations."kubectl.kubernetes.io/last-applied-configuration")
    | del(.metadata.annotations | select(length == 0))'
}

# _exists <kind> <ns> <name>
_exists() {
  kubectl -n "$2" get "$1" "$3" -o name >/dev/null 2>&1
}

missing_owner() {
  local component=$1 ns=$2 project=$3 prbs cells
  if ! _exists components.openchoreo.dev "$ns" "$component"; then
    printf 'Component %s/%s does not exist\n' "$ns" "$component"
    return 1
  fi
  if ! _exists projects.openchoreo.dev "$ns" "$project"; then
    printf 'Project %s/%s does not exist\n' "$ns" "$project"
    return 1
  fi
  prbs="$(kubectl -n "$ns" get projectreleasebindings.openchoreo.dev -o json 2>/dev/null |
    jq -r --arg p "$project" '[.items[] | select(.spec.owner.projectName == $p and .spec.environment == "production")] | length')" || prbs=0
  if [[ "${prbs:-0}" == 0 ]]; then
    printf 'Project %s/%s has no production ProjectReleaseBinding\n' "$ns" "$project"
    return 1
  fi
  cells="$(kubectl get namespaces -o name \
    -l "openchoreo.dev/namespace=$ns,openchoreo.dev/project=$project,openchoreo.dev/environment=production" 2>/dev/null)" || cells=""
  if [[ -z "$cells" ]]; then
    printf 'Project %s/%s has no production cell namespace yet\n' "$ns" "$project"
    return 1
  fi
}

# _one_document <file>: true when the file holds exactly one YAML document
_one_document() {
  [[ "$(yq ea '[.] | length' "$1" 2>/dev/null)" == 1 ]]
}

validate_snapshot() {
  local file=$1 component=$2 ns=$3 release got want
  release="$(basename "$file" .yaml)"
  _one_document "$file" || { printf '%s must hold exactly one YAML document\n' "${file#"$PD_ROOT"/}"; return 1; }
  got="$(yq -r '[.apiVersion, .kind, .metadata.name, .metadata.namespace, .spec.owner.componentName] | join(" ")' "$file")"
  want="openchoreo.dev/v1alpha1 ComponentRelease $release $ns $component"
  [[ "$got" == "$want" ]] || {
    printf '%s must be ComponentRelease %s in namespace %s owned by component %s (apiVersion, kind, name, namespace, owner: %s)\n' \
      "${file#"$PD_ROOT"/}" "$release" "$ns" "$component" "$got"
    return 1
  }
}

validate_record() {
  local component=$1 ns=$2 dir binding rel release got want
  dir="$(record_dir "$component" "$ns")"
  binding="$dir/production.yaml"
  rel="${dir#"$PD_ROOT"/}"
  [[ -f "$binding" ]] || { printf 'no release record at %s/production.yaml\n' "$rel"; return 1; }
  _one_document "$binding" || { printf '%s/production.yaml must hold exactly one YAML document\n' "$rel"; return 1; }
  got="$(yq -r '[.apiVersion, .kind, .metadata.name, .metadata.namespace, .spec.environment, .spec.owner.componentName] | join(" ")' "$binding")"
  want="openchoreo.dev/v1alpha1 ReleaseBinding $component-production $ns production $component"
  [[ "$got" == "$want" ]] || {
    printf '%s/production.yaml must be ReleaseBinding %s-production in namespace %s for environment production owned by component %s (apiVersion, kind, name, namespace, environment, owner: %s)\n' \
      "$rel" "$component" "$ns" "$component" "$got"
    return 1
  }
  release="$(yq -r '.spec.releaseName // ""' "$binding")"
  [[ -n "$release" ]] || { printf '%s/production.yaml has no spec.releaseName\n' "$rel"; return 1; }
  [[ "$release" =~ $DNS_LABEL ]] || { printf "%s/production.yaml: spec.releaseName '%s' is not a DNS label\n" "$rel" "$release"; return 1; }
  [[ -f "$dir/$release.yaml" ]] || { printf 'no snapshot %s/%s.yaml for the recorded release\n' "$rel" "$release"; return 1; }
  validate_snapshot "$dir/$release.yaml" "$component" "$ns"
}

apply_record() {
  local component=$1 ns=$2 dir release out
  out="$(validate_record "$component" "$ns")" || { printf '%s\n' "$out"; return 1; }
  dir="$(record_dir "$component" "$ns")"
  release="$(yq -r '.spec.releaseName' "$dir/production.yaml")"
  out="$(kubectl apply --server-side --field-manager="$FIELD_MANAGER" -f "$dir/$release.yaml" 2>&1)" ||
    { printf 'cannot apply ComponentRelease %s/%s: %s\n' "$ns" "$release" "$out"; return 1; }
  out="$(kubectl apply --server-side --field-manager="$FIELD_MANAGER" -f "$dir/production.yaml" 2>&1)" ||
    { printf 'cannot apply the production ReleaseBinding of %s/%s: %s\n' "$ns" "$component" "$out"; return 1; }
  printf 'applied %s/%s: release %s\n' "$ns" "$component" "$release"
}
