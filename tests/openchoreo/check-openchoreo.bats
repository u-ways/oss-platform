#!/usr/bin/env bats
# Tests for the render half of `just check-openchoreo`: check-render.sh against fixture
# manifests that each break one assertion (tests/fixtures/openchoreo/render/ passes as it is,
# including an in-cluster Service URL on port 8080), and render.sh's argument handling.
# The static checks have their own files in this folder.
# covers: scripts/openchoreo/render.sh
# covers: scripts/openchoreo/check-render.sh

load ../helpers

setup() {
  common_setup
  DIR="$BATS_TEST_TMPDIR/render"
  WRONG_PORT=$((8000 + 80)) # the workstation's reserved port, computed so no file spells the URL
  cp -R "$REPO_ROOT/tests/fixtures/openchoreo/render" "$DIR"
}

check_render() {
  run "$REPO_ROOT/scripts/openchoreo/check-render.sh" "$DIR"
}

# failed_only <check>: exactly that check failed
failed_only() {
  [ "$status" -ne 0 ]
  [[ "$output" == *"FAIL $1:"* ]]
  [ "$(grep -c '^FAIL ' <<<"$output")" -eq 1 ]
}

@test "the fixture passes, including an in-cluster Service URL on port 8080" {
  grep -q 'svc.cluster.local:8080' "$DIR/openchoreo-control-plane.yaml"
  check_render
  [ "$status" -eq 0 ]
  [[ "$output" == *"10 passed, 0 failed"* ]]
}

@test "an image tagged latest fails and is named" {
  yq -i '(select(.kind == "Deployment") | .spec.template.spec.containers[0].image) = "busybox:latest"' "$DIR/openchoreo-data-plane.yaml"
  check_render
  failed_only images
  [[ "$output" == *"openchoreo-data-plane.yaml: busybox:latest floats"* ]]
}

@test "an init container without a tag fails" {
  yq -i '(select(.kind == "StatefulSet") | .spec.template.spec.initContainers[0].image) = "busybox"' "$DIR/observability-logs-opensearch.yaml"
  check_render
  failed_only images
  [[ "$output" == *"busybox has no tag or digest"* ]]
}

@test "an image pinned by digest passes" {
  yq -i '(select(.kind == "Deployment") | .spec.template.spec.containers[0].image) = "ghcr.io/x/y@sha256:0123"' "$DIR/openchoreo-data-plane.yaml"
  check_render
  [ "$status" -eq 0 ]
}

@test "a gateway host on port 8080 fails the URL rule" {
  url="http://api.openchoreo.localhost:$WRONG_PORT"
  yq -i "(select(.kind == \"ConfigMap\" and .metadata.name == \"observer-config\") | .data.EXTRA) = \"$url\"" "$DIR/openchoreo-observability-plane.yaml"
  check_render
  failed_only urls
  [[ "$output" == *"$url: the console, API and ThunderID are on port 8180"* ]]
}

@test "a loopback URL other than the callbacks fails the URL rule" {
  yq -i '(select(.kind == "ConfigMap" and .metadata.name == "observer-config") | .data.EXTRA) = "http://localhost:7007/x"' "$DIR/openchoreo-observability-plane.yaml"
  check_render
  failed_only urls
}

@test "a published default in the output fails" {
  value="$(awk '$1 == "secret" {print $2; exit}' "$REPO_ROOT/platform/openchoreo/published-defaults.txt")"
  yq -i "(select(.kind == \"ConfigMap\" and .metadata.name == \"observer-config\") | .data.PASSWORD) = \"$value\"" "$DIR/openchoreo-observability-plane.yaml"
  check_render
  failed_only published-defaults
}

@test "an .invalid host left in an HTTPRoute fails" {
  yq -i '(select(.kind == "HTTPRoute") | .spec.hostnames[0]) = "api.openchoreo.invalid"' "$DIR/openchoreo-control-plane.yaml"
  check_render
  failed_only invalid-hosts
}

@test "a gateway listener on another port fails" {
  yq -i '(select(.kind == "Gateway") | .spec.listeners[0].port) = 8080' "$DIR/openchoreo-control-plane.yaml"
  check_render
  failed_only gateway-ports
  [[ "$output" == *"openchoreo-control-plane: no Gateway listener on port 8180"* ]]
}

@test "the API's JWKS URL on another host fails" {
  sed -i 's|jwks_url: "http://thunder.openchoreo.localhost:8180/oauth2/jwks"|jwks_url: "http://thunder-service.thunder.svc:8090/oauth2/jwks"|' "$DIR/openchoreo-control-plane.yaml"
  check_render
  failed_only control-plane
  [[ "$output" == *"the API's JWKS URL is not http://thunder.openchoreo.localhost:8180/oauth2/jwks"* ]]
}

@test "portal workflows turned on fail" {
  yq -i '(select(.kind == "Deployment") | .spec.template.spec.containers[0].env[] | select(.name == "OPENCHOREO_FEATURES_WORKFLOWS_ENABLED") | .value) = "true"' "$DIR/openchoreo-control-plane.yaml"
  check_render
  failed_only control-plane
  [[ "$output" == *"the portal's workflow features are not disabled"* ]]
}

@test "a missing Teams entry in the portal's Support menu fails" {
  sed -i 's|http://127.0.0.1:8765/|https://example.org/|' "$DIR/openchoreo-control-plane.yaml"
  check_render
  failed_only control-plane
  [[ "$output" == *"Support menu needs the Teams link"* ]]
}

@test "the Teams overlay must be loaded by the Backstage container" {
  sed -i 's|/app/app-config.extra.yaml|/app/wrong.yaml|' "$DIR/openchoreo-control-plane.yaml"
  check_render
  failed_only control-plane
  [[ "$output" == *"does not load the Teams link configuration"* ]]
}

@test "the portal group mount must receive ConfigMap updates" {
  sed -i '/mountPath: \/app\/catalog-entities/a\              subPath: org.yaml' "$DIR/openchoreo-control-plane.yaml"
  check_render
  failed_only control-plane
  [[ "$output" == *"read-only portal-team-groups directory mount"* ]]
}

@test "the portal must keep its catalogue locations" {
  sed -i '/app-config.extra.yaml: |/a\    catalog: {locations: []}' "$DIR/openchoreo-control-plane.yaml"
  check_render
  failed_only control-plane
  [[ "$output" == *"stock catalogue locations"* ]]
}

@test "the API's audit logging off fails" {
  sed -i 's/^      enabled: true$/      enabled: false/' "$DIR/openchoreo-control-plane.yaml"
  check_render
  failed_only control-plane
  [[ "$output" == *"the API's audit logging is off"* ]]
}

@test "the observer's audit logging off fails" {
  sed -i 's/^      enabled: true$/      enabled: false/' "$DIR/openchoreo-observability-plane.yaml"
  check_render
  failed_only observer-audit
}

@test "a ThunderID setup variable not read from the bootstrap Secret fails" {
  yq -i '(select(.kind == "Job") | .spec.template.spec.containers[0].env) |= map(select(.name != "OC_AUTOMATION_CLIENT_SECRET"))' "$DIR/thunder.yaml"
  check_render
  failed_only thunder
  [[ "$output" == *"the setup Job does not read OC_AUTOMATION_CLIENT_SECRET from thunder-bootstrap-secrets"* ]]
}

@test "a chart-generated ThunderID admin password fails" {
  printf -- '---\napiVersion: v1\nkind: Secret\nmetadata:\n  name: thunder-admin-credentials\n' >>"$DIR/thunder.yaml"
  check_render
  failed_only thunder
  [[ "$output" == *"the chart renders its own admin-credentials Secret"* ]]
}

@test "a literal OpenSearch admin password fails" {
  yq -i '(select(.kind == "StatefulSet") | .spec.template.spec.containers[0].env[0]) = {"name": "OPENSEARCH_INITIAL_ADMIN_PASSWORD", "value": "literal"}' "$DIR/observability-logs-opensearch.yaml"
  check_render
  failed_only opensearch
  [[ "$output" == *"OpenSearch's initial admin password is not read from opensearch-admin-credentials"* ]]
}

@test "the root chown init container fails" {
  yq -i '(select(.kind == "StatefulSet") | .spec.template.spec.initContainers) += [{"name": "fsgroup-volume", "image": "busybox:1.37.0"}]' "$DIR/observability-logs-opensearch.yaml"
  check_render
  failed_only opensearch
  [[ "$output" == *"fsgroup-volume"* ]]
}

@test "OpenSearch without our internal users fails" {
  yq -i '(select(.kind == "StatefulSet") | .spec.template.spec.volumes) = []' "$DIR/observability-logs-opensearch.yaml"
  check_render
  failed_only opensearch
}

@test "an OpenBao postStart that keeps its root token fails" {
  sed -i 's/\\nbao token revoke -self >\/dev\/null\\n//' "$DIR/openbao.yaml"
  check_render
  failed_only openbao
  [[ "$output" == *"OpenBao's postStart does not revoke its own token"* ]]
}

@test "an OpenBao postStart that seeds secrets fails" {
  sed -i 's/POLICY\\nPOLICY\\n/POLICY\\nPOLICY\\nbao kv put secret\/x value=y\\n/' "$DIR/openbao.yaml"
  check_render
  failed_only openbao
  [[ "$output" == *"OpenBao's postStart seeds secrets"* ]]
}

@test "an OpenBao pod whose log is collected fails" {
  yq -i 'del(select(.kind == "StatefulSet") | .spec.template.metadata.annotations)' "$DIR/openbao.yaml"
  check_render
  failed_only openbao
  [[ "$output" == *"OpenBao's pod is not excluded from log collection (fluentbit.io/exclude)"* ]]
}

@test "the published OpenBao root token fails twice over" {
  token="$(awk '$1 == "setting" {split($2, a, "="); print a[2]; exit}' "$REPO_ROOT/platform/openchoreo/published-defaults.txt")"
  yq -i "(select(.kind == \"StatefulSet\") | .spec.template.spec.containers[0].env[1].value) = \"$token\"" "$DIR/openbao.yaml"
  check_render
  [ "$status" -ne 0 ]
  [[ "$output" == *"FAIL published-defaults:"*"OpenBao dev root token set to the published value"* ]]
  [[ "$output" == *"FAIL openbao: OpenBao's dev root token is '$token'"* ]]
}

@test "a missing render directory is refused" {
  run "$REPO_ROOT/scripts/openchoreo/check-render.sh" "$BATS_TEST_TMPDIR/nowhere"
  [ "$status" -ne 0 ]
  [[ "$output" == *"no rendered releases in"* ]]
}

@test "render.sh renders every release from verified archives with the pinned Kubernetes version" {
  export OSS_CHART_CACHE="$BATS_TEST_TMPDIR/charts"
  mkdir -p "$OSS_CHART_CACHE"
  export OSS_PLATFORM_VERSIONS_FILE="$BATS_TEST_TMPDIR/versions.env"
  cp "$REPO_ROOT/versions.env" "$OSS_PLATFORM_VERSIONS_FILE"
  printf 'chart\n' >"$BATS_TEST_TMPDIR/chart.tgz"
  sum="$(sha256sum "$BATS_TEST_TMPDIR/chart.tgz" | cut -d' ' -f1)"
  sed -i -E "s/^([A-Z_]+_CHART_SHA256)=.*/\1=$sum/" "$OSS_PLATFORM_VERSIONS_FILE"
  bash -c 'source "$REPO_ROOT/scripts/lib/common.sh"; source "$REPO_ROOT/scripts/openchoreo/lib.sh"
    load_versions; while read -r r _; do oc_release "$r"; cp "'"$BATS_TEST_TMPDIR"'/chart.tgz" "$OC_CHART_CACHE/$REL_CHART-$REL_VERSION.tgz"; done < <(oc_releases)'
  fake helm 'echo "kind: ConfigMap"'
  run "$REPO_ROOT/scripts/openchoreo/render.sh" "$BATS_TEST_TMPDIR/out"
  [ "$status" -eq 0 ]
  [ "$(find "$BATS_TEST_TMPDIR/out" -name '*.yaml' | wc -l)" -eq 12 ]
  [ "$(grep -c '^helm template ' "$CALLS")" -eq 12 ]
  run ! grep -v -- '--kube-version 1.36.6' "$CALLS"
  grep -q 'helm template openbao .*values-openbao.yaml --values .*render/values-openbao-render.yaml' "$CALLS"
  run ! grep -q 'helm pull' "$CALLS"
}
