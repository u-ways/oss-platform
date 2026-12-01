#!/usr/bin/env bats
# Tests for scripts/policies/check-layout.sh. Each test copies the repository's policies/ tree
# (which `just check-policies` keeps valid), breaks exactly one rule or sub-rule, and expects
# the check to fail naming the file. The broken trees live only in the test's temporary folder.

load ../helpers

setup() {
  common_setup
  TREE="$BATS_TEST_TMPDIR/policies"
  cp -R "$REPO_ROOT/policies" "$TREE"
}

layout() {
  run "$REPO_ROOT/scripts/policies/check-layout.sh" "$TREE"
}

# fails_with <text>: the check failed and printed the text
fails_with() {
  [ "$status" -eq 1 ]
  [[ "$output" == *"$1"* ]] || {
    printf 'expected "%s" in:\n%s\n' "$1" "$output" >&2
    return 1
  }
}

@test "the repository's tree passes" {
  layout
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "rule 1: a missing suite is reported with its folder" {
  rm "$TREE/code-coverage/suite.yaml"
  layout
  fails_with "policies/code-coverage: missing suite.yaml"
}

@test "rule 1: a folder without a denied example is reported" {
  rm "$TREE"/required-labels/examples/denied-*.yaml
  layout
  fails_with "policies/required-labels: missing an examples/denied-*.yaml example"
}

@test "rule 1: an unexpected folder is reported" {
  mkdir -p "$TREE/code-coverage/examples/extra" "$TREE/_shared"
  layout
  fails_with "policies/code-coverage/examples/extra: unexpected folder"
  fails_with "policies/_shared: unexpected folder"
}

@test "rule 1: an unexpected file in a policy folder is reported" {
  touch "$TREE/code-coverage/notes.txt" "$TREE/code-coverage/examples/sample.yaml"
  layout
  fails_with "policies/code-coverage/notes.txt: unexpected file"
  fails_with "policies/code-coverage/examples/sample.yaml: unexpected file"
}

@test "rule 2: the legacy rego field is rejected" {
  yq -i '.spec.targets[0].rego = "package codecoveragesimple"' "$TREE/code-coverage/template.yaml"
  layout
  fails_with "policies/code-coverage/template.yaml: uses the legacy spec.targets[].rego field"
}

@test "rule 2: a Rego v0 code entry is rejected" {
  yq -i '.spec.targets[0].code[0].source.version = "v0"' "$TREE/code-coverage/template.yaml"
  layout
  fails_with 'policies/code-coverage/template.yaml: needs exactly one target with exactly one code[] entry'
}

@test "rule 2: the v1beta1 template API is rejected" {
  yq -i '.apiVersion = "templates.gatekeeper.sh/v1beta1"' "$TREE/code-coverage/template.yaml"
  layout
  fails_with "policies/code-coverage/template.yaml: apiVersion must be templates.gatekeeper.sh/v1"
}

@test "rule 2: a template name other than the lower-cased kind is rejected" {
  yq -i '.metadata.name = "code-coverage"' "$TREE/code-coverage/template.yaml"
  layout
  fails_with "policies/code-coverage/template.yaml: metadata.name 'code-coverage' must be the lower-cased kind 'codecoveragesimple'"
}

@test "rule 3: a constraint kind that differs from the template is rejected" {
  yq -i '.kind = "CodeCoverage"' "$TREE/code-coverage/constraint.yaml"
  layout
  fails_with "policies/code-coverage/constraint.yaml: constraint enforce-code-coverage-simple has kind 'CodeCoverage', but the template defines 'CodeCoverageSimple'"
}

@test "rule 3: a duplicate constraint name is rejected" {
  yq -i '.metadata.name = "enforce-code-coverage-simple"' "$TREE/vulnerability-scan/constraint.yaml"
  layout
  fails_with "policies/vulnerability-scan/constraint.yaml: constraint name enforce-code-coverage-simple is already used by policies/code-coverage/constraint.yaml"
}

@test "rule 3: an enforcement action other than deny is rejected" {
  yq -i '.spec.enforcementAction = "warn"' "$TREE/root-prevention/constraint.yaml"
  layout
  fails_with "policies/root-prevention/constraint.yaml: constraint enforce-falco-root-prevention must set enforcementAction: deny (found 'warn')"
}

@test "rule 4: a workload constraint without argoproj.io/Rollout is rejected" {
  yq -i 'del(.spec.match.kinds[1])' "$TREE/code-coverage/constraint.yaml"
  layout
  fails_with "policies/code-coverage/constraint.yaml: constraint enforce-code-coverage-simple must list argoproj.io/Rollout in match.kinds"
}

@test "rule 4: the root constraint must also match Pods and the Rollout constraint Scale" {
  yq -i 'del(.spec.match.kinds[0])' "$TREE/root-prevention/constraint.yaml"
  yq -i 'del(.spec.match.kinds[2])' "$TREE/require-rollout/constraint.yaml"
  layout
  fails_with 'policies/root-prevention/constraint.yaml: constraint enforce-falco-root-prevention must list ""/Pod in match.kinds'
  fails_with "policies/require-rollout/constraint.yaml: constraint production-requires-argo-rollouts must list autoscaling/Scale in match.kinds"
}

@test "rule 5: a selector that differs from the others is rejected" {
  yq -i '.spec.match.namespaceSelector.matchExpressions[0].values = ["production"]' "$TREE/vulnerability-scan/constraint.yaml"
  layout
  fails_with "policies/vulnerability-scan/constraint.yaml: constraint enforce-vulnerability-scanning must select namespaces only by openchoreo.dev/environment In [staging, production]"
}

@test "rule 5: a Rollout constraint that selects staging is rejected" {
  yq -i '.spec.match.namespaceSelector.matchExpressions[0].values += ["staging"]' "$TREE/require-rollout/constraint.yaml"
  layout
  fails_with "policies/require-rollout/constraint.yaml: constraint production-requires-argo-rollouts must select namespaces only by openchoreo.dev/environment In [production]"
}

@test "rule 5: the cell-label constraint must not select namespaces and matches only bindings" {
  yq -i '.spec.match.namespaces = ["default"] | .spec.match.kinds += [{"apiGroups": [""], "kinds": ["Namespace"]}]' "$TREE/cell-labels/constraint.yaml"
  layout
  fails_with "policies/cell-labels/constraint.yaml: constraint protect-cell-environment-labels must not select namespaces"
  fails_with "policies/cell-labels/constraint.yaml: constraint protect-cell-environment-labels must match only openchoreo.dev/ProjectReleaseBinding"
}

@test "rule 6: an unreferenced example is reported" {
  cp "$TREE/code-coverage/examples/denied-deployment-missing-sha.yaml" "$TREE/code-coverage/examples/denied-copy.yaml"
  layout
  fails_with "policies/code-coverage/examples/denied-copy.yaml: not referenced by any case of policies/code-coverage/suite.yaml"
}

@test "rule 6: an example referenced twice is reported" {
  yq -i '.tests[0].cases += [.tests[0].cases[0]]' "$TREE/code-coverage/suite.yaml"
  layout
  fails_with "policies/code-coverage/examples/allowed-deployment.yaml: referenced by 2 cases"
}

@test "rule 6: a case name that differs from the file name is rejected" {
  yq -i '.tests[0].cases[0].name = "allowed-default"' "$TREE/code-coverage/suite.yaml"
  layout
  fails_with "policies/code-coverage/suite.yaml: case allowed-default: the name must equal the file name allowed-deployment"
}

@test "rule 6: an allowed case with an extra assertion is rejected" {
  yq -i '.tests[0].cases[0].assertions += [{"message": "x", "violations": "no"}]' "$TREE/code-coverage/suite.yaml"
  layout
  fails_with "policies/code-coverage/suite.yaml: case allowed-deployment: an allowed case asserts only violations: no"
}

@test "rule 6: a denied case without a message is rejected" {
  yq -i '(.tests[0].cases[] | select(.name == "denied-deployment-missing-sha") | .assertions) = [{"violations": 1}]' "$TREE/code-coverage/suite.yaml"
  layout
  fails_with "policies/code-coverage/suite.yaml: case denied-deployment-missing-sha: a denied case must assert at least one message"
}

@test "rule 6: a namespaced case without the fixture inventory is rejected" {
  yq -i 'del(.tests[0].cases[0].inventory)' "$TREE/code-coverage/suite.yaml"
  layout
  fails_with "policies/code-coverage/suite.yaml: case allowed-deployment: a namespaced case must list ../_fixtures/namespaces.yaml as inventory"
}

@test "rule 6: a review case without the fixture inventory is rejected" {
  yq -i '(.tests[0].cases[] | select(.name == "denied-scale-deployment")) |= del(.inventory)' "$TREE/require-rollout/suite.yaml"
  layout
  fails_with "policies/require-rollout/suite.yaml: case denied-scale-deployment: a namespaced case must list"
}

@test "rule 6: a test not named after its constraint is rejected" {
  yq -i '.tests[0].name = "coverage"' "$TREE/code-coverage/suite.yaml"
  layout
  fails_with "policies/code-coverage/suite.yaml: the test must be named after the constraint, enforce-code-coverage-simple"
}

@test "rule 7: an example outside the fixture namespaces is rejected" {
  yq -i '.metadata.namespace = "team-a"' "$TREE/root-prevention/examples/allowed-pod.yaml"
  layout
  fails_with "policies/root-prevention/examples/allowed-pod.yaml: metadata.namespace 'team-a' is not a fixture namespace"
}

@test "rule 7: an AdmissionReview with mismatched namespaces is rejected" {
  yq -i '.request.namespace = "dp-default-demo-staging-5e6f7a8b"' "$TREE/require-rollout/examples/reviews/denied-scale-deployment.yaml"
  layout
  fails_with "policies/require-rollout/examples/reviews/denied-scale-deployment.yaml: request.namespace 'dp-default-demo-staging-5e6f7a8b' and request.object.metadata.namespace 'dp-default-demo-production-1a2b3c4d' must be the same fixture namespace"
}

@test "rule 7: a Namespace review whose request namespace is not the Namespace itself is rejected" {
  yq -i '.request.namespace = "default"' "$TREE/required-labels/examples/reviews/allowed-update-while-deleting.yaml"
  layout
  fails_with "policies/required-labels/examples/reviews/allowed-update-while-deleting.yaml: a Namespace review has no request.object.metadata.namespace, and request.namespace, if set, is the Namespace's name 'gk-demo-unlabelled' (found 'default' and '-')"
  # its own name is accepted, and like a Namespace example it needs no inventory
  yq -i '.request.namespace = "gk-demo-unlabelled"' "$TREE/required-labels/examples/reviews/allowed-update-while-deleting.yaml"
  layout
  [ "$status" -eq 0 ]
}

@test "rule 7: an AdmissionReview outside examples/reviews/ is rejected" {
  mv "$TREE/require-rollout/examples/reviews/denied-scale-deployment.yaml" "$TREE/require-rollout/examples/"
  yq -i '(.tests[0].cases[] | select(.name == "denied-scale-deployment") | .object) = "examples/denied-scale-deployment.yaml"' "$TREE/require-rollout/suite.yaml"
  layout
  fails_with "policies/require-rollout/examples/denied-scale-deployment.yaml: an AdmissionReview belongs under examples/reviews/"
}

@test "rule 7: an example with two documents is rejected" {
  printf -- '---\napiVersion: v1\nkind: Namespace\nmetadata:\n  name: extra\n' >>"$TREE/required-labels/examples/allowed-labelled.yaml"
  layout
  fails_with "policies/required-labels/examples/allowed-labelled.yaml: an example holds exactly one YAML document (found 2)"
}

@test "rule 8: a constraint missing from the README is rejected" {
  sed -i '/ns-must-have-gk/d' "$TREE/README.md"
  layout
  fails_with "policies/README.md: does not mention constraint ns-must-have-gk"
}

@test "rule 9: a digest in a vulnerabilityData key is rejected" {
  yq -i '.spec.parameters.vulnerabilityData["ghcr.io/u-ways/api@sha256:0000"] = {"critical": 0, "high": 0}' "$TREE/vulnerability-scan/constraint.yaml"
  layout
  fails_with "policies/vulnerability-scan/constraint.yaml: vulnerabilityData key 'ghcr.io/u-ways/api@sha256:0000' holds a digest"
}

@test "rule 9: a malformed coverageData key is rejected" {
  yq -i '.spec.parameters.coverageData["v1.2.3"] = 90' "$TREE/code-coverage/constraint.yaml"
  layout
  fails_with "policies/code-coverage/constraint.yaml: coverageData key 'v1.2.3' must be the commit-sha value"
}

@test "rule 9: an unquoted coverageData key is rejected" {
  printf '      abcdef1: 90\n' >>"$TREE/code-coverage/constraint.yaml"
  layout
  fails_with "policies/code-coverage/constraint.yaml: coverageData key abcdef1 must be quoted"
}
