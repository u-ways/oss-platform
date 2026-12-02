#!/usr/bin/env bats
# Every Falco pin lives only in versions.env (task 2.1): the chart version and sha256, the image
# digests, the ruleset and container plugin references and the stable rules file's URL and sha256
# appear in no other file of code or configuration (openspec/ and docs/ are prose and excluded).
# Every other file reads them from versions.env through scripts/runtime-security/lib.sh.

load ../helpers

setup() {
  common_setup
}

# pin_values: each pinned value, one per line: whole values, the digests inside references, and
# the image or chart references a copied pin would take (repository:version, falco-<version>.tgz)
pin_values() {
  bash -c 'source "$1/scripts/lib/common.sh"; load_versions
    for key in FALCO_CHART_SHA256 FALCO_IMAGE_DIGEST FALCOCTL_IMAGE_DIGEST FALCOSIDEKICK_IMAGE_DIGEST \
      FALCO_RULES_REF FALCO_RULES_FILE_URL FALCO_RULES_FILE_SHA256 FALCO_CONTAINER_PLUGIN_REF FALCO_TEST_IMAGE; do
      printf "%s\n" "${!key}"
      if [[ "${!key}" == *@sha256:* ]]; then printf "%s\n" "sha256:${!key##*@sha256:}" "${!key%@*}"; fi
      if [[ "${!key}" == sha256:* ]]; then printf "%s\n" "${!key#sha256:}"; fi
    done
    printf "%s\n" "falco-$FALCO_CHART_VERSION.tgz" "--version $FALCO_CHART_VERSION" \
      "falco:$FALCO_VERSION" "falcoctl:$FALCOCTL_VERSION" "falcosidekick:$FALCOSIDEKICK_VERSION" \
      "tag: \"$FALCO_VERSION\"" "tag: $FALCOCTL_VERSION" "tag: \"$FALCOSIDEKICK_VERSION\""' _ "$REPO_ROOT" | LC_ALL=C sort -u
}

# scanned_files: code and configuration: every tracked or new file but versions.env, openspec/,
# docs/ and binary files
scanned_files() {
  git -C "$REPO_ROOT" ls-files --cached --others --exclude-standard -- . ':!versions.env' ':!openspec/' ':!docs/' |
    while IFS= read -r f; do
      if [[ -f "$REPO_ROOT/$f" ]] && grep -Iq . "$REPO_ROOT/$f" 2>/dev/null; then printf '%s\n' "$f"; fi
    done
}

# pin_hits <root> <file>…: "<file>: <value>" for every pinned value found in a file
pin_hits() {
  local root=$1 file value
  shift
  while IFS= read -r value; do
    for file in "$@"; do
      if grep -qF -- "$value" "$root/$file"; then printf '%s: %s\n' "$file" "$value"; fi
    done
  done < <(pin_values)
}

@test "every Falco pin is defined only in versions.env" {
  mapfile -t files < <(scanned_files)
  [ "${#files[@]}" -gt 100 ]
  run pin_hits "$REPO_ROOT" "${files[@]}"
  [ "$status" -eq 0 ]
  [ -z "$output" ] || { echo "$output"; false; }
  grep -qF "FALCO_IMAGE_DIGEST=sha256:" "$REPO_ROOT/versions.env"
}

@test "a digest copied into values.yaml is found and named" {
  tree="$BATS_TEST_TMPDIR/tree"
  mkdir -p "$tree/platform/runtime-security/falco"
  digest="$(grep '^FALCO_IMAGE_DIGEST=' "$REPO_ROOT/versions.env" | cut -d= -f2)"
  printf 'driver:\n  kind: modern_ebpf\nimage:\n  tag: "x@%s"\n' "$digest" >"$tree/platform/runtime-security/falco/values.yaml"
  run pin_hits "$tree" platform/runtime-security/falco/values.yaml
  [[ "$output" == *"platform/runtime-security/falco/values.yaml: $digest"* ]]
}

@test "the layer's values and manifests carry no version or digest at all" {
  run grep -rnE 'sha256:|@sha256|[0-9]+\.[0-9]+\.[0-9]+' "$REPO_ROOT/platform/runtime-security" \
    --include='*.yaml' --exclude='oss-platform-rules.yaml'
  [ "$status" -eq 1 ]
}
