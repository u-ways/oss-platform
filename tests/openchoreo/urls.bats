#!/usr/bin/env bats
# The same-URL rule (design D3) on the layer's own values files and manifests, including those
# the install applies without rendering them. Wrong ports are computed, so no file spells one.

load ../helpers
load fixture

setup() {
  common_setup
  make_root
}

@test "the committed values files and manifests pass" {
  run_checks urls
  [ "$status" -eq 0 ]
}

@test "only the Teams link in the portal configuration may use the workstation URL" {
  values="$ROOT_COPY/platform/openchoreo/control-plane/values-control-plane.yaml"
  sed -i 's|127.0.0.1:8765/|127.0.0.1:8765/api/teams|' "$values"
  run_checks urls
  [ "$status" -ne 0 ]
  [[ "$output" == *"http://127.0.0.1:8765/api/teams: loopback URLs"* ]]
  sed -i 's|8765/api/teams|8765/|' "$values"
  printf 'extra: http://127.0.0.1:8765/\n' >>"$values"
  run_checks urls
  [ "$status" -ne 0 ]
  [[ "$output" == *"http://127.0.0.1:8765/: loopback URLs"* ]]
}

@test "the Teams link needs a Backstage support URL and a named group" {
  values="$ROOT_COPY/platform/openchoreo/control-plane/values-control-plane.yaml"
  for field in url 'items[0].title'; do
    cp "$REPO_ROOT/platform/openchoreo/control-plane/values-control-plane.yaml" "$values"
    yq -i "del(.backstage.appConfig.app.support.$field)" "$values"
    run_checks urls
    [ "$status" -ne 0 ]
    [[ "$output" == *"http://127.0.0.1:8765/: loopback URLs"* ]]
  done
}

@test "the observer on the console's port in a plane manifest fails and is named" {
  sed -i "s|observer.openchoreo.localhost:11080|observer.openchoreo.localhost:$((8000 + 180))|" \
    "$ROOT_COPY/platform/openchoreo/observability-plane/cluster-observability-plane.yaml"
  run_checks urls
  [ "$status" -ne 0 ]
  [[ "$output" == *"FAIL urls: platform/openchoreo/observability-plane/cluster-observability-plane.yaml: http://observer.openchoreo.localhost:8180: the observer is on port 11080"* ]]
}

@test "a gateway host on port 8080 in a values file fails" {
  sed -i "s|http://api.openchoreo.localhost:8180|http://api.openchoreo.localhost:$((8000 + 80))|" \
    "$ROOT_COPY/platform/openchoreo/control-plane/values-control-plane.yaml"
  run_checks urls
  [ "$status" -ne 0 ]
  [[ "$output" == *"platform/openchoreo/control-plane/values-control-plane.yaml: http://api.openchoreo.localhost:$((8000 + 80)): the console, API and ThunderID are on port 8180"* ]]
}

@test "a loopback URL in a manifest fails, an in-cluster Service URL passes" {
  printf 'a: http://openchoreo-api.openchoreo-control-plane.svc.cluster.local:%s\n' "$((8000 + 80))" \
    >"$ROOT_COPY/platform/openchoreo/control-plane/extra.yaml"
  run_checks urls
  [ "$status" -eq 0 ]
  printf 'b: http://localhost:%s/\n' "$((7000 + 7))" >>"$ROOT_COPY/platform/openchoreo/control-plane/extra.yaml"
  run_checks urls
  [ "$status" -ne 0 ]
  [[ "$output" == *"extra.yaml: http://localhost:7007/: loopback URLs are allowed only for the client callbacks"* ]]
}

@test "the vendored upstream files are not inspected" {
  printf '# http://localhost:%s/\n' "$((7000 + 7))" >>"$ROOT_COPY/platform/openchoreo/defaults/upstream/component-types/service.yaml"
  run_checks urls
  [ "$status" -eq 0 ]
}
