#!/usr/bin/env bats
# Tests for scripts/foundation/check-foundation.sh. Each check runs against a scratch tree
# (--root) holding a copy of the repository's files with one defect, so the real files stay
# the passing case.

load ../helpers

setup() {
  common_setup
  FIX="$BATS_TEST_TMPDIR/root"
  mkdir -p "$FIX/platform"
  cp "$REPO_ROOT/versions.env" "$FIX/"
  cp -R "$REPO_ROOT/platform/foundation" "$FIX/platform/"
  ln -s "$REPO_ROOT/openspec" "$FIX/openspec"
  PORTS="$FIX/platform/foundation/ports.tsv"
}

# set_field <row> <column number, 1-based> <value>: rewrite one field of the scratch registry
set_field() {
  awk -F'\t' -v OFS='\t' -v name="$1" -v col="$2" -v value="$3" \
    '$1 == name { $col = value } { print }' "$PORTS" >"$PORTS.new"
  mv "$PORTS.new" "$PORTS"
}

# add_row <nine fields>: append a row to the scratch registry
add_row() {
  local IFS=$'\t'
  printf '%s\n' "$*" >>"$PORTS"
}

check_foundation() {
  "$REPO_ROOT/scripts/foundation/check-foundation.sh" "$@"
}

# set_key <KEY> <value>: rewrite (or add) one line of the scratch versions.env
set_key() {
  if grep -q "^$1=" "$FIX/versions.env"; then
    sed -i "s|^$1=.*|$1=$2|" "$FIX/versions.env"
  else
    printf '%s=%s\n' "$1" "$2" >>"$FIX/versions.env"
  fi
}

@test "every check passes on the repository itself" {
  run check_foundation
  [ "$status" -eq 0 ]
  [[ "$output" != *FAIL* ]]
  [[ "$output" == *"PASS pins"* ]]
  [[ "$output" == *"PASS installer-keys"* ]]
  [[ "$output" == *"PASS kubectl-skew"* ]]
  [[ "$output" == *"PASS registry"* ]]
  [[ "$output" == *"PASS owners"* ]]
}

@test "the registry checks pass on an unchanged copy" {
  run check_foundation --root "$FIX" registry gateway-rows hairpin-rows owners
  [ "$status" -eq 0 ]
  [ "${lines[4]}" = "4 passed, 0 failed" ]
}

@test "the pin checks pass on an unchanged copy of versions.env" {
  run check_foundation --root "$FIX" pins installer-keys kubectl-skew
  [ "$status" -eq 0 ]
  [ "${lines[3]}" = "3 passed, 0 failed" ]
}

@test "pins: a missing key fails and names it" {
  sed -i '/^HELM_SHA256_LINUX_AMD64=/d' "$FIX/versions.env"
  run check_foundation --root "$FIX" pins
  [ "$status" -eq 1 ]
  [[ "$output" == *"FAIL pins: versions.env: missing HELM_SHA256_LINUX_AMD64"* ]]
}

@test "pins: a version with a leading v fails" {
  set_key K3D_VERSION v5.9.0
  run check_foundation --root "$FIX" pins
  [ "$status" -eq 1 ]
  [[ "$output" == *"K3D_VERSION=v5.9.0 must be a bare version N.N.N"* ]]
}

@test "pins: a tag-only image fails" {
  set_key PROBE_IMAGE ghcr.io/stefanprodan/podinfo:6.17.0
  run check_foundation --root "$FIX" pins
  [ "$status" -eq 1 ]
  [[ "$output" == *"PROBE_IMAGE=ghcr.io/stefanprodan/podinfo:6.17.0 must be <repository>:<tag>@sha256:<64 hex digits>"* ]]
}

@test "pins: a tag-only k3d helper image fails" {
  set_key K3D_TOOLS_IMAGE ghcr.io/k3d-io/k3d-tools:5.9.0
  run check_foundation --root "$FIX" pins
  [ "$status" -eq 1 ]
  [[ "$output" == *"K3D_TOOLS_IMAGE=ghcr.io/k3d-io/k3d-tools:5.9.0 must be <repository>:<tag>@sha256:<64 hex digits>"* ]]
}

@test "pins: a k3d helper image tag other than K3D_VERSION fails" {
  set_key K3D_VERSION 5.9.1
  run check_foundation --root "$FIX" pins
  [ "$status" -eq 1 ]
  [[ "$output" == *"the tag of K3D_PROXY_IMAGE (5.9.0) is not K3D_VERSION (5.9.1); bump them together"* ]]
  [[ "$output" == *"the tag of K3D_TOOLS_IMAGE (5.9.0) is not K3D_VERSION (5.9.1)"* ]]
}

@test "pins: a short checksum fails" {
  set_key K3D_SHA256_LINUX_AMD64 06d8f25bc3a9
  run check_foundation --root "$FIX" pins
  [ "$status" -eq 1 ]
  [[ "$output" == *"K3D_SHA256_LINUX_AMD64 must be 64 lower-case hex digits (got 12 characters)"* ]]
}

@test "pins: a _LINUX_X86_64 key fails" {
  set_key K3D_SHA256_LINUX_X86_64 "$(printf 'a%.0s' {1..64})"
  run check_foundation --root "$FIX" pins
  [ "$status" -eq 1 ]
  [[ "$output" == *"K3D_SHA256_LINUX_X86_64 uses the suffix _LINUX_X86_64"* ]]
}

@test "installer-keys: an OCC_VERSION key fails" {
  set_key OCC_VERSION 1.3.3
  run check_foundation --root "$FIX" installer-keys
  [ "$status" -eq 1 ]
  [[ "$output" == *"versions.env sets OCC_VERSION; occ shares OPENCHOREO_VERSION through OCC_VERSION_KEY instead"* ]]
}

@test "installer-keys: a CLI that reads its own version fails" {
  sed -i 's/^GATOR_VERSION_KEY=.*/GATOR_VERSION=3.23.1/' "$FIX/versions.env"
  run check_foundation --root "$FIX" installer-keys
  [ "$status" -eq 1 ]
  [[ "$output" == *"gator: reads GATOR_VERSION; it must share GATEKEEPER_VERSION through GATOR_VERSION_KEY"* ]]
}

@test "installer-keys: a checksum key the installer looks up but versions.env lacks fails" {
  sed -i '/^OCC_SHA256_LINUX_AMD64=/d' "$FIX/versions.env"
  run check_foundation --root "$FIX" installer-keys
  [ "$status" -eq 1 ]
  [[ "$output" == *"occ: the installer reads OCC_SHA256_LINUX_AMD64, which versions.env does not set"* ]]
}

@test "installer-keys: a server group without a shared-version CLI fails" {
  sed -i 's/^TOOLS_SERVER=.*/TOOLS_SERVER="just k3d kubectl helm kubectl-argo-rollouts gator"/' "$FIX/versions.env"
  run check_foundation --root "$FIX" installer-keys
  [ "$status" -eq 1 ]
  [[ "$output" == *"TOOLS_SERVER lacks occ"* ]]
}

@test "kubectl-skew: a kubectl minor other than the node's fails and names both versions" {
  set_key KUBECTL_VERSION 1.37.1
  run check_foundation --root "$FIX" kubectl-skew
  [ "$status" -eq 1 ]
  [[ "$output" == *"KUBECTL_VERSION 1.37.1 (minor 1.37) differs from the K3S_IMAGE tag v1.36.6-k3s1 (minor 1.36)"* ]]
}

@test "an unknown check is rejected" {
  run check_foundation nonesuch
  [ "$status" -eq 1 ]
  [[ "$output" == *"unknown check 'nonesuch'"* ]]
}

@test "registry: duplicate names fail" {
  add_row probe 30001 30001 nodeport - no add-platform-foundation http://127.0.0.1:30001 -
  run check_foundation --root "$FIX" registry
  [ "$status" -eq 1 ]
  [[ "$output" == *"two rows share the name probe"* ]]
}

@test "registry: duplicate server ports fail and name both rows" {
  add_row extra 30000 30001 nodeport - no add-platform-foundation http://127.0.0.1:30000 -
  run check_foundation --root "$FIX" registry
  [ "$status" -eq 1 ]
  [[ "$output" == *"rows probe and extra share the server port 30000"* ]]
}

@test "registry: duplicate workstation ports fail, but several - do not" {
  add_row extra 30005 30005 nodeport 3000 no add-platform-foundation http://127.0.0.1:30005 -
  run check_foundation --root "$FIX" registry
  [ "$status" -eq 1 ]
  [[ "$output" == *"rows grafana and extra share the workstation port 3000"* ]]

  cp "$REPO_ROOT/platform/foundation/ports.tsv" "$PORTS"
  [ "$(awk -F'\t' '!/^#/ && $5 == "-"' "$PORTS" | wc -l)" -ge 2 ]
  run check_foundation --root "$FIX" registry
  [ "$status" -eq 0 ]
}

@test "registry: a reserved workstation port fails and names the row and the port" {
  set_field rollouts 5 8085
  run check_foundation --root "$FIX" registry
  [ "$status" -eq 1 ]
  [[ "$output" == *"row rollouts: workstation port 8085 is reserved on the workstation"* ]]
}

@test "registry: OSS_WORKSTATION_RESERVED_PORTS replaces the reserved list" {
  OSS_WORKSTATION_RESERVED_PORTS=3000 run check_foundation --root "$FIX" registry
  [ "$status" -eq 1 ]
  [[ "$output" == *"row grafana: workstation port 3000 is reserved on the workstation"* ]]
  OSS_WORKSTATION_RESERVED_PORTS="" run check_foundation --root "$FIX" registry
  [ "$status" -eq 0 ]
}

@test "registry: a NodePort above the static band fails and names the row" {
  set_field grafana 3 30086
  run check_foundation --root "$FIX" registry
  [ "$status" -eq 1 ]
  [[ "$output" == *"row grafana: NodePort 30086 is outside the static band 30000-30085"* ]]
}

@test "registry: a row on 8080 fails" {
  set_field openchoreo 2 8080
  set_field openchoreo 3 8080
  run check_foundation --root "$FIX" registry gateway-rows
  [ "$status" -eq 1 ]
  [[ "$output" == *"row openchoreo uses port 8080"* ]]
  [[ "$output" == *"FAIL gateway-rows"* ]]
}

@test "registry: a row without nine fields fails" {
  printf 'short\t1\n' >>"$PORTS"
  run check_foundation --root "$FIX" registry
  [ "$status" -eq 1 ]
  [[ "$output" == *"expected 9 tab-separated fields"* ]]
}

@test "gateway-rows: an asymmetric gateway row fails" {
  set_field observer 5 11081
  run check_foundation --root "$FIX" gateway-rows
  [ "$status" -eq 1 ]
  [[ "$output" == *"row observer: server 11080, node 11080 and workstation 11081 must be one number"* ]]
}

@test "gateway-rows: the control plane must use 8180" {
  set_field openchoreo 2 8280
  set_field openchoreo 3 8280
  set_field openchoreo 5 8280
  run check_foundation --root "$FIX" gateway-rows
  [ "$status" -eq 1 ]
  [[ "$output" == *"row openchoreo: the control-plane gateway uses 8180, not 8280"* ]]
}

@test "hairpin-rows: an asymmetric row on openchoreo.localhost fails and names it" {
  add_row console 3200 30032 nodeport 3200 no add-platform-foundation http://console.openchoreo.localhost:3200 -
  run check_foundation --root "$FIX" hairpin-rows
  [ "$status" -eq 1 ]
  [[ "$output" == *"row console (http://console.openchoreo.localhost:3200) is a hairpin row and must be symmetric"* ]]
}

@test "hairpin-rows: an asymmetric row elsewhere passes" {
  run check_foundation --root "$FIX" hairpin-rows
  [ "$status" -eq 0 ]
  grep -q $'^grafana\t3000\t30030' "$PORTS"
}

@test "owners: an unknown owner fails and names the row" {
  set_field grafana 7 add-dashboards
  run check_foundation --root "$FIX" owners
  [ "$status" -eq 1 ]
  [[ "$output" == *"row grafana: owner add-dashboards is not a change under openspec/changes/ or its archive"* ]]
}

@test "owners: an archived owner passes" {
  rm "$FIX/openspec"
  mkdir -p "$FIX/openspec/changes/archive/2026-12-02-add-observability" \
    "$FIX/openspec/changes/add-openchoreo-core" "$FIX/openspec/changes/add-progressive-delivery"
  run check_foundation --root "$FIX" owners
  [ "$status" -eq 0 ]
}

@test "access-docs: the generated table matches the registry" {
  mkdir -p "$FIX/docs"
  cp "$REPO_ROOT/docs/access.md" "$FIX/docs/"
  run check_foundation --root "$FIX" access-docs
  [ "$status" -eq 0 ]
}

@test "access-docs: a row edited without regenerating fails and names the fix" {
  mkdir -p "$FIX/docs"
  cp "$REPO_ROOT/docs/access.md" "$FIX/docs/"
  set_field rollouts 5 3101
  run check_foundation --root "$FIX" access-docs
  [ "$status" -eq 1 ]
  [[ "$output" == *"FAIL access-docs: docs/access.md: the ports table differs from platform/foundation/ports.tsv; run just show-ports --update-docs"* ]]
}

@test "access-docs: a document without the markers fails" {
  mkdir -p "$FIX/docs"
  printf '# Access\n' >"$FIX/docs/access.md"
  run check_foundation --root "$FIX" access-docs
  [ "$status" -eq 1 ]
  [[ "$output" == *"needs the lines <!-- ports:start --> and <!-- ports:end -->"* ]]
}

@test "no-8080-urls: an OpenChoreo URL on 8080 fails and names the file and line" {
  mkdir -p "$FIX/docs/adr" "$FIX/cli"
  url="http://api.openchoreo.localhost:$((8000 + 80))"
  printf 'first line\napi_url = "%s"\n' "$url" >"$FIX/cli/defaults.toml"
  printf 'Historical: %s\n' "$url" >"$FIX/docs/adr/009-old.md"
  run check_foundation --root "$FIX" no-8080-urls
  [ "$status" -eq 1 ]
  [[ "$output" == *"FAIL no-8080-urls: cli/defaults.toml:2: a URL on localhost:$((8000 + 80)); OpenChoreo uses port 8180"* ]]
  [[ "$output" != *"docs/adr/009-old.md"* ]]
}

@test "no-8080-urls: only tracked and unignored files count in a git tree" {
  url="http://openchoreo.localhost:$((8000 + 80))"
  printf 'ignored.txt\n' >"$FIX/.gitignore"
  rm "$FIX/openspec"
  make_repo "$FIX"
  printf '%s\n' "$url" >"$FIX/ignored.txt"
  run check_foundation --root "$FIX" no-8080-urls
  [ "$status" -eq 0 ]
  printf '%s\n' "$url" >"$FIX/new.md"
  run check_foundation --root "$FIX" no-8080-urls
  [ "$status" -eq 1 ]
  [[ "$output" == *"new.md:1:"* ]]
}

@test "tunnels-only: a second script with an ssh forward fails and names it" {
  cp -R "$REPO_ROOT/tests/fixtures/foundation/tunnels-only/." "$FIX/"
  run check_foundation --root "$FIX" tunnels-only
  [ "$status" -eq 1 ]
  [[ "$output" == *"FAIL tunnels-only: scripts/tools/"* ]]
  [[ "$output" == *"scripts/tools/forward.sh:4: opens an ssh forward; only scripts/foundation/open-tunnels.sh may"* ]]
}

@test "tunnels-only: forwards built in an array, on a continued line or as options fail" {
  cp -R "$REPO_ROOT/tests/fixtures/foundation/tunnels-only/." "$FIX/"
  run check_foundation --root "$FIX" tunnels-only
  [ "$status" -eq 1 ]
  for hit in forward-array.sh:4 forward-continued.sh:5 forward-option.sh:4 forward-option.sh:5; do
    [[ "$output" == *"scripts/tools/$hit: opens an ssh forward"* ]]
  done
}

@test "tunnels-only: a verbatim copy of open-tunnels.sh under another name fails" {
  mkdir -p "$FIX/scripts/tools"
  cp "$REPO_ROOT/scripts/foundation/open-tunnels.sh" "$FIX/scripts/tools/tunnel.sh"
  run check_foundation --root "$FIX" tunnels-only
  [ "$status" -eq 1 ]
  [[ "$output" == *"FAIL tunnels-only: scripts/tools/tunnel.sh:"*": opens an ssh forward"* ]]
}

@test "tunnels-only: open-tunnels.sh itself, comments, other -L flags and other folders pass" {
  mkdir -p "$FIX/scripts/foundation" "$FIX/docs"
  printf '#!/usr/bin/env bash\nexec ssh -N -L 1:127.0.0.1:1 host\n' >"$FIX/scripts/foundation/open-tunnels.sh"
  printf '#!/usr/bin/env bash\n# never run ssh -L 1:2:3 here\nssh -n host true\n' >"$FIX/scripts/foundation/other.sh"
  cat >"$FIX/scripts/foundation/links.sh" <<'SCRIPT'
#!/usr/bin/env bash
[[ -L "$link" && "$(readlink "$link")" == "$HOME"/* ]] && echo link
curl -fsSL https://example.com/a:b -o out
curl -L "https://example.com:8443/x"
kubectl get pods -L app.kubernetes.io/name
SCRIPT
  printf 'ssh -L 1:127.0.0.1:1 host\n' >"$FIX/docs/notes.md"
  run check_foundation --root "$FIX" tunnels-only
  [ "$status" -eq 0 ]
}

@test "node-ports: a manifest with an unregistered NodePort fails and names the file and port" {
  cp -R "$REPO_ROOT/tests/fixtures/foundation/node-ports/." "$FIX/"
  run check_foundation --root "$FIX" node-ports
  [ "$status" -eq 1 ]
  [[ "$output" == *"FAIL node-ports: platform/demo/service.yaml:15: nodePort 31100 is not the node port of a nodeport row"* ]]
}

@test "node-ports: registered NodePorts pass" {
  mkdir -p "$FIX/platform/demo"
  printf 'spec:\n  ports:\n    - {port: 80, nodePort: 30031}\n    - nodePort: "30030"\n' >"$FIX/platform/demo/ok.yaml"
  run check_foundation --root "$FIX" node-ports
  [ "$status" -eq 0 ]
}

# break_k3d <sed expression>: edit the scratch k3d config
break_k3d() {
  sed -i "$1" "$FIX/platform/foundation/k3d-config.yaml"
}

@test "k3d-config: the unchanged config passes" {
  run check_foundation --root "$FIX" k3d-config
  [ "$status" -eq 0 ]
}

@test "k3d-config: a port on 0.0.0.0 fails and names it" {
  break_k3d 's/127.0.0.1:3000:30030/0.0.0.0:3000:30030/'
  run check_foundation --root "$FIX" k3d-config
  [ "$status" -eq 1 ]
  [[ "$output" == *"k3d-config.yaml: port 0.0.0.0:3000:30030 does not bind 127.0.0.1"* ]]
}

@test "k3d-config: a registry row missing from the config fails and names the port" {
  break_k3d '/127.0.0.1:30000:30000/,+1d'
  run check_foundation --root "$FIX" k3d-config
  [ "$status" -eq 1 ]
  [[ "$output" == *"the registry row for 127.0.0.1:30000:30000 is not published"* ]]
}

@test "k3d-config: a port the registry lacks fails and names it" {
  break_k3d 's/127.0.0.1:3100:30031/127.0.0.1:3200:30031/'
  run check_foundation --root "$FIX" k3d-config
  [ "$status" -eq 1 ]
  [[ "$output" == *"port 127.0.0.1:3200:30031 is not in platform/foundation/ports.tsv"* ]]
}

@test "k3d-config: the API on another port fails" {
  break_k3d 's/hostPort: "6550"/hostPort: "6551"/'
  run check_foundation --root "$FIX" k3d-config
  [ "$status" -eq 1 ]
  [[ "$output" == *'kubeAPI is "127.0.0.1 127.0.0.1 6551"; expected host and hostIP 127.0.0.1 and hostPort 6550'* ]]
}

@test "k3d-config: Traefik left enabled fails" {
  break_k3d '/--disable=traefik/,+1d'
  run check_foundation --root "$FIX" k3d-config
  [ "$status" -eq 1 ]
  [[ "$output" == *"--disable=traefik is missing"* ]]
}

@test "k3d-config: a registries key fails" {
  printf 'registries:\n  create:\n    name: cache\n' >>"$FIX/platform/foundation/k3d-config.yaml"
  run check_foundation --root "$FIX" k3d-config
  [ "$status" -eq 1 ]
  [[ "$output" == *"has a registries key"* ]]
}

@test "k3d-config: a second \$ expansion fails" {
  break_k3d 's/timeout: "180s"/timeout: "${K3D_TIMEOUT}"/'
  run check_foundation --root "$FIX" k3d-config
  [ "$status" -eq 1 ]
  [[ "$output" == *'the image must be ${K3S_IMAGE} and no other $ may appear (image ${K3S_IMAGE}, 2 $ found)'* ]]
}

@test "k3d-config: a literal image fails" {
  break_k3d 's/image: ${K3S_IMAGE}/image: rancher\/k3s:v1.36.6-k3s1/'
  run check_foundation --root "$FIX" k3d-config
  [ "$status" -eq 1 ]
  [[ "$output" == *"(image rancher/k3s:v1.36.6-k3s1, 0 \$ found)"* ]]
}

@test "k3d-config: updateDefaultKubeconfig true fails" {
  break_k3d 's/updateDefaultKubeconfig: false/updateDefaultKubeconfig: true/'
  run check_foundation --root "$FIX" k3d-config
  [ "$status" -eq 1 ]
  [[ "$output" == *"updateDefaultKubeconfig and switchCurrentContext must both be false (found true false)"* ]]
}

@test "coredns: the unchanged override passes" {
  run check_foundation --root "$FIX" coredns
  [ "$status" -eq 0 ]
}

@test "coredns: upstream's host.k3d.internal target fails" {
  sed -i 's/ k3d-oss-platform-server-0$/ host.k3d.internal/' "$FIX/platform/foundation/coredns-custom.yaml"
  run check_foundation --root "$FIX" coredns
  [ "$status" -eq 1 ]
  [[ "$output" == *"a rewrite targets host.k3d.internal; the hairpin target is k3d-oss-platform-server-0"* ]]
}

@test "coredns: a missing domain fails and names it" {
  sed -i '/openchoreoapis/d' "$FIX/platform/foundation/coredns-custom.yaml"
  run check_foundation --root "$FIX" coredns
  [ "$status" -eq 1 ]
  [[ "$output" == *"no rewrite of openchoreoapis.localhost to k3d-oss-platform-server-0"* ]]
}

@test "probe: the unchanged manifest passes" {
  run check_foundation --root "$FIX" probe
  [ "$status" -eq 0 ]
}

@test "probe: an image literal fails" {
  sed -i 's|"@@PROBE_IMAGE@@"|ghcr.io/stefanprodan/podinfo:6.17.0|' "$FIX/platform/foundation/probe.yaml"
  run check_foundation --root "$FIX" probe
  [ "$status" -eq 1 ]
  [[ "$output" == *"the image line must hold the token @@PROBE_IMAGE@@"* ]]
}

@test "probe: a NodePort other than the probe row's fails" {
  sed -i 's/nodePort: 30000/nodePort: 30001/' "$FIX/platform/foundation/probe.yaml"
  run check_foundation --root "$FIX" probe
  [ "$status" -eq 1 ]
  [[ "$output" == *"the Service probe has nodePort 30001; the probe row says 30000"* ]]
}
