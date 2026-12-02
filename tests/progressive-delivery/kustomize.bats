#!/usr/bin/env bats
# Tests for scripts/progressive-delivery/render.sh with the pinned kustomize and the cached release
# manifests: digests, hardening, the dashboard's NodePort, read-only role and ingress policy, and
# the namespace. They skip while the cache is cold; check-progressive-delivery fetches it first.
# covers: scripts/progressive-delivery/render.sh

load ../helpers
load fixture

setup_file() {
  if pd_manifests_cached && command -v kustomize >/dev/null; then
    "$REPO_ROOT/scripts/progressive-delivery/render.sh" 2>/dev/null >"$BATS_FILE_TMPDIR/render.yaml"
  fi
}

setup() {
  pd_setup
  pd_manifests_cached || skip "the Argo Rollouts manifests are not cached (just fetch-rollouts)"
  command -v kustomize >/dev/null || skip "kustomize is not installed (just install-tools)"
  RENDER="$BATS_FILE_TMPDIR/render.yaml"
}

# deployment <name>: the Deployment as JSON
deployment() {
  yq -o=json "select(.kind == \"Deployment\" and .metadata.name == \"$1\")" "$RENDER"
}

value() {
  sed -n "s/^$1=//p" "$REPO_ROOT/versions.env"
}

@test "both images are pinned by the versions.env digests" {
  version="$(value ARGO_ROLLOUTS_VERSION)"
  [ "$(deployment argo-rollouts | jq -r '.spec.template.spec.containers[0].image')" = \
    "quay.io/argoproj/argo-rollouts:v$version@$(value ARGO_ROLLOUTS_CONTROLLER_IMAGE_DIGEST)" ]
  [ "$(deployment argo-rollouts-dashboard | jq -r '.spec.template.spec.containers[0].image')" = \
    "quay.io/argoproj/kubectl-argo-rollouts:v$version@$(value ARGO_ROLLOUTS_DASHBOARD_IMAGE_DIGEST)" ]
}

@test "the controller and the dashboard are hardened" {
  for name in argo-rollouts argo-rollouts-dashboard; do
    d="$(deployment "$name")"
    jq -e '.spec.template.spec.securityContext | .runAsNonRoot == true and .runAsUser == 999
      and .runAsGroup == 999 and .fsGroup == 999 and .seccompProfile.type == "RuntimeDefault"' <<<"$d"
    jq -e '.spec.template.spec.containers[0] | .imagePullPolicy == "IfNotPresent"
      and .securityContext.allowPrivilegeEscalation == false and .securityContext.capabilities.drop == ["ALL"]
      and .securityContext.readOnlyRootFilesystem == true
      and (.resources.requests | has("cpu") and has("memory")) and (.resources.limits | has("cpu") and has("memory"))' <<<"$d"
  done
  deployment argo-rollouts | jq -e '.spec.template.spec.containers[0].resources.limits["ephemeral-storage"] == "1Gi"'
}

@test "the dashboard has a writable /tmp, HOME there and a readiness probe on the UI" {
  d="$(deployment argo-rollouts-dashboard)"
  jq -e '.spec.template.spec.volumes[] | select(.name == "tmp") | .emptyDir == {}' <<<"$d"
  jq -e '.spec.template.spec.containers[0] | (.volumeMounts[] | select(.name == "tmp") | .mountPath == "/tmp")
    and (.env[] | select(.name == "HOME") | .value == "/tmp")
    and .readinessProbe.httpGet.path == "/rollouts/" and .readinessProbe.httpGet.port == 3100' <<<"$d"
}

@test "the dashboard Service is NodePort 30031, the registry row rollouts" {
  svc="$(yq -o=json 'select(.kind == "Service" and .metadata.name == "argo-rollouts-dashboard")' "$RENDER")"
  jq -e '.spec.type == "NodePort" and (.spec.ports | length == 1) and .spec.ports[0].nodePort == 30031 and .spec.ports[0].port == 3100' <<<"$svc"
  row="$(awk -F'\t' '$1 == "rollouts"' "$REPO_ROOT/platform/foundation/ports.tsv")"
  [ "$(cut -f3 <<<"$row")" = 30031 ]
  [ "$(cut -f2 <<<"$row")" = 3100 ]
}

@test "the metrics Service keeps the labels and port observability's ServiceMonitor selects" {
  svc="$(yq -o=json 'select(.kind == "Service" and .metadata.name == "argo-rollouts-metrics")' "$RENDER")"
  jq -e '.metadata.labels["app.kubernetes.io/name"] == "argo-rollouts-metrics" and .spec.ports[0].name == "metrics" and .spec.type == null' <<<"$svc"
}

@test "the dashboard role is read-only" {
  role="$(yq -o=json 'select(.kind == "ClusterRole" and .metadata.name == "argo-rollouts-dashboard")' "$RENDER")"
  [ "$(jq -r '[.rules[].verbs[]] | unique | join(" ")' <<<"$role")" = "get list watch" ]
  jq -e '[.rules[].resources[]] | index("rollouts") != null and index("analysisruns") != null and index("deployments") != null' <<<"$role"
}

@test "the dashboard policy admits only 3100 from outside the pod network" {
  np="$(yq -o=json 'select(.kind == "NetworkPolicy")' "$RENDER")"
  jq -e '.metadata.namespace == "argo-rollouts" and .spec.podSelector.matchLabels["app.kubernetes.io/name"] == "argo-rollouts-dashboard"
    and .spec.policyTypes == ["Ingress"] and (.spec.ingress | length == 1)
    and .spec.ingress[0].from == [{"ipBlock": {"cidr": "0.0.0.0/0", "except": ["10.42.0.0/16"]}}]
    and .spec.ingress[0].ports == [{"protocol": "TCP", "port": 3100}]' <<<"$np"
}

@test "every namespaced object is in argo-rollouts and the five CRDs are there" {
  [ "$(yq -N 'select(.metadata.namespace != null) | .metadata.namespace' "$RENDER" | sort -u)" = argo-rollouts ]
  [ "$(yq -N 'select(.kind == "CustomResourceDefinition") | .metadata.name' "$RENDER" | sort | paste -sd' ')" = \
    "analysisruns.argoproj.io analysistemplates.argoproj.io clusteranalysistemplates.argoproj.io experiments.argoproj.io rollouts.argoproj.io" ]
  [ "$(yq -N 'select(.kind == "Namespace") | .metadata.name' "$RENDER")" = argo-rollouts ]
}

@test "a kustomize that is not the pinned version is refused" {
  fake kustomize 'echo v1.0.0'
  run "$REPO_ROOT/scripts/progressive-delivery/render.sh"
  [ "$status" -eq 1 ]
  [[ "$output" == *"kustomize reports 'v1.0.0', not the pinned v5.8.3"* ]]
}
