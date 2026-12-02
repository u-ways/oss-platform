#!/usr/bin/env bats
# The runtime-security namespaces and the guardrails (tasks 2.4, 3.4 and 3.5): falco-system and
# the test namespace never carry the environment label the guardrails select on; falco-system
# stays in the Gatekeeper Config exclusions and falco-test never enters them; the Falco
# system-namespace list covers every namespace the Config excludes and every system namespace of
# OpenChoreo's namespace contract; the docs name both rules and their course counterparts; the
# runc exec-helper exemption stays pinned to the node's runc binary.

load ../helpers

RULES="$REPO_ROOT/platform/runtime-security/falco/rules/oss-platform-rules.yaml"
CONFIG="$REPO_ROOT/platform/gatekeeper/config.yaml"
CONTRACT="$REPO_ROOT/platform/openchoreo/namespaces.yaml"
K3S_NAMESPACES=(kube-system kube-public kube-node-lease default)

setup() {
  common_setup
}

# falco_list <rules-file>: the system-namespace list, read with yq -o=json
falco_list() {
  yq -o=json -I=0 '[.[] | select(.list == "oss_platform_system_namespaces") | .items[]]' "$1" | jq -r '.[]'
}

# exclusions: the namespaces (and prefix patterns) the Gatekeeper Config excludes from every process
exclusions() {
  yq -r '.spec.match[] | select(.processes[] == "*") | .excludedNamespaces[]' "$CONFIG"
}

# uncovered <rules-file>: every excluded or contract namespace missing from the Falco list, with
# a wildcard exclusion expanded against k3s's namespaces and the namespaces of the contract
uncovered() {
  local list candidates=() pattern name
  list=" $(falco_list "$1" | tr '\n' ' ') "
  mapfile -t candidates < <(printf '%s\n' "${K3S_NAMESPACES[@]}"; yq -r '.systemNamespaces[]' "$CONTRACT")
  while IFS= read -r pattern; do
    if [[ "$pattern" == *'*'* ]]; then
      for name in "${candidates[@]}"; do
        # shellcheck disable=SC2053 # the pattern is a glob on purpose
        if [[ "$name" == $pattern && "$name" != default && "$list" != *" $name "* ]]; then
          printf '%s (Gatekeeper Config %s)\n' "$name" "$pattern"
        fi
      done
    elif [[ "$list" != *" $pattern "* ]]; then
      printf '%s (Gatekeeper Config)\n' "$pattern"
    fi
  done < <(exclusions)
  while IFS= read -r name; do
    [[ "$list" == *" $name "* ]] || printf '%s (systemNamespaces of namespaces.yaml)\n' "$name"
  done < <(yq -r '.systemNamespaces[]' "$CONTRACT")
}

# test_namespace_objects: the namespace and probe pod the live test creates, as JSON
test_namespace_objects() {
  python3 -c 'import json, sys
sys.path.insert(0, sys.argv[1])
import runtime_check as rc
print(json.dumps([rc.namespace_manifest(), rc.pod_manifest("p", "i"), rc.TEST_LABELS]))' "$REPO_ROOT/scripts/runtime-security"
}

@test "falco-system carries no environment label, and is privileged for Pod Security" {
  run yq -r '.metadata.labels | has("openchoreo.dev/environment")' "$REPO_ROOT/platform/runtime-security/namespace.yaml"
  [ "$output" = false ]
  run yq -r '.metadata.labels["pod-security.kubernetes.io/enforce"]' "$REPO_ROOT/platform/runtime-security/namespace.yaml"
  [ "$output" = privileged ]
  run bash -c 'grep -v "^[[:space:]]*#" "$1" | grep -c openchoreo.dev/environment' _ "$REPO_ROOT/platform/runtime-security/namespace.yaml"
  [ "$output" = 0 ]
}

@test "the test namespace and probe pod carry no environment label" {
  run test_namespace_objects
  [ "$status" -eq 0 ]
  [[ "$output" == *'"name": "falco-test"'* ]]
  [[ "$output" != *openchoreo.dev/environment* ]]
}

@test "a label added to the namespace manifest is caught" {
  copy="$BATS_TEST_TMPDIR/namespace.yaml"
  yq '.metadata.labels["openchoreo.dev/environment"] = "development"' "$REPO_ROOT/platform/runtime-security/namespace.yaml" >"$copy"
  run yq -r '.metadata.labels | has("openchoreo.dev/environment")' "$copy"
  [ "$output" = true ]
}

@test "falco-system stays in the Gatekeeper Config exclusions and no exclusion matches falco-test" {
  run exclusions
  [ "$status" -eq 0 ]
  [[ $'\n'"$output"$'\n' == *$'\nfalco-system\n'* ]]
  while IFS= read -r pattern; do
    # shellcheck disable=SC2053 # the pattern is a glob on purpose
    [[ falco-test != $pattern ]] || { echo "the Config exclusion $pattern matches falco-test"; false; }
  done <<<"$output"
}

@test "the Falco list holds exact names only, each once" {
  run falco_list "$RULES"
  [ "$status" -eq 0 ]
  [ "$(wc -l <<<"$output")" -ge 15 ]
  [[ "$output" != *'*'* ]]
  [ -z "$(sort <<<"$output" | uniq -d)" ]
}

@test "the Falco list covers the Gatekeeper Config exclusions and OpenChoreo's system namespaces" {
  run uncovered "$RULES"
  [ "$status" -eq 0 ]
  [ -z "$output" ] || { echo "not in oss_platform_system_namespaces: $output"; false; }
}

@test "a namespace missing from the Falco list is named" {
  copy="$BATS_TEST_TMPDIR/rules.yaml"
  yq '(.[] | select(.list == "oss_platform_system_namespaces") | .items) |= map(select(. != "monitoring" and . != "openbao"))' \
    "$RULES" >"$copy"
  run uncovered "$copy"
  [[ "$output" == *"monitoring (Gatekeeper Config)"* ]]
  [[ "$output" == *"openbao (Gatekeeper Config)"* ]]
  [[ "$output" == *"openbao (systemNamespaces of namespaces.yaml)"* ]]
}

@test "a wildcard exclusion is expanded against the contract's namespaces" {
  copy="$BATS_TEST_TMPDIR/rules.yaml"
  yq '(.[] | select(.list == "oss_platform_system_namespaces") | .items) |= map(select(. != "openchoreo-data-plane"))' \
    "$RULES" >"$copy"
  run uncovered "$copy"
  [[ "$output" == *"openchoreo-data-plane (Gatekeeper Config openchoreo-*)"* ]]
}

@test "the docs name both platform rules and the course rules they replace" {
  doc="$REPO_ROOT/docs/runtime-security.md"
  for name in "Interactive shell in workload container" "Root process in workload container" \
    "Platform self-test marker" "Terminal shell in container" "Container Running as Root"; do
    grep -qF "$name" "$doc" || { echo "docs/runtime-security.md does not name '$name'"; false; }
  done
  for name in $(yq -r '.[] | (.list // .macro // "") | select(test("^oss_platform_"))' "$RULES"); do
    grep -qF "$name" "$doc" || { echo "docs/runtime-security.md does not name $name"; false; }
  done
}

@test "the runc exec-helper exemption needs the node's runc binary as the parent, not only its name" {
  condition="$(yq -r '.[] | select(.macro == "oss_platform_runc_exec_init") | .condition' "$RULES")"
  [[ "$condition" == *"proc.pname = runc"* ]]
  [[ "$condition" == *"proc.args = init"* ]]
  # a workload can rename a forked child to runc without an exec; it cannot fake the executable path
  [[ "$condition" == *"proc.pexepath = /bin/runc"* ]] || { echo "the macro lost its proc.pexepath term: $condition"; false; }
  [[ "$condition" != *" or "* ]]
}
