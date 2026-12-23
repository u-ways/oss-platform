load ../helpers

setup() {
  common_setup
  cd "$BATS_TEST_TMPDIR" || return
  mkdir -p scripts/{portal,lib,openchoreo} cache
  cp "$REPO_ROOT/scripts/portal/check-portal-render.sh" scripts/portal/
  cp "$REPO_ROOT/scripts/lib/common.sh" scripts/lib/
  cp "$REPO_ROOT/scripts/openchoreo/lib.sh" scripts/openchoreo/
  printf '#!/usr/bin/env bash\nexit 0\n' >scripts/openchoreo/check-render.sh
  chmod +x scripts/openchoreo/check-render.sh
  cp "$REPO_ROOT/versions.env" .
  export OSS_CHART_CACHE="$PWD/cache"
  version="$(sed -n 's/^OPENCHOREO_VERSION=//p' versions.env)"
  archive="cache/openchoreo-control-plane-$version.tgz"
  printf 'fixture' >"$archive"
  sed -i "s/^OPENCHOREO_CP_CHART_SHA256=.*/OPENCHOREO_CP_CHART_SHA256=$(sha256sum "$archive" | cut -d' ' -f1)/" versions.env
  fake helm "$(cat <<'HELM'
[[ $1 == template ]] || exit 1
image="ghcr.io/openchoreo/openchoreo-ui:v$OPENCHOREO_VERSION"
replicas=1
if [[ $* == *--set-string* ]]; then
  image="localhost/oss-platform/portal:$PORTAL_SOURCE_COMMIT"
  replicas="${ENHANCED_REPLICAS:-1}"
fi
cat <<EOF
kind: Deployment
metadata: {name: backstage}
spec:
  replicas: $replicas
  template:
    spec:
      volumes:
        - name: backstage-db
          ${STORE:-emptyDir}: {}
      containers:
        - name: backstage
          image: $image
          volumeMounts:
            - {name: backstage-db, mountPath: /sqlite}
          args: [node, packages/backend, --config, app-config.yaml, --config, app-config.ci.yaml, --config, app-config.csp.yaml, --config, app-config.extra.yaml]
          env:
            - {name: DATABASE_CLIENT, value: better-sqlite3}
            - {name: SQLITE_STORAGE_DIR, value: /sqlite}
            - {name: OPENCHOREO_FEATURES_AUTH_ENABLED, value: "true"}
            - {name: OPENCHOREO_FEATURES_AUTHZ_ENABLED, value: "${AUTHZ:-true}"}
            - {name: OPENCHOREO_FEATURES_AUTH_REDIRECT_FLOW_ENABLED, value: "true"}
            - {name: OPENCHOREO_FEATURES_WORKFLOWS_ENABLED, value: "${WORKFLOWS:-false}"}
---
kind: ConfigMap
metadata: {name: backstage-ci-config}
data:
  app-config.ci.yaml: |
    jenkins: {}
---
kind: ConfigMap
metadata: {name: backstage-csp-config}
data:
  app-config.csp.yaml: |
    backend: {csp: {}}
---
kind: ConfigMap
metadata: {name: backstage-extra-config}
data:
  app-config.extra.yaml: |
    app: {support: {}}
    ${OVERRIDE:-}
EOF
HELM
)"
}

@test "the portal comparison renders both variants locally using one verified chart" {
  run scripts/portal/check-portal-render.sh
  [ "$status" -eq 0 ]
  [[ "$output" == *'differ only in the image'* ]]
  [ "$(calls | grep -c '^helm template openchoreo-control-plane ')" -eq 2 ]
  [ "$(calls | grep -c 'backstage.image.repository=localhost/oss-platform/portal')" -eq 1 ]
  [ "$(calls | wc -l)" -eq 2 ]
}

@test "the portal comparison rejects disabled authorisation and workflow-plane builds" {
  export AUTHZ=false
  run scripts/portal/check-portal-render.sh
  [ "$status" -ne 0 ]
  [[ "$output" == *'feature flags'* ]]
  export AUTHZ=true WORKFLOWS=true
  run scripts/portal/check-portal-render.sh
  [ "$status" -ne 0 ]
  [[ "$output" == *'feature flags'* ]]
}

@test "the portal image override cannot silently change another control-plane setting" {
  export ENHANCED_REPLICAS=2
  run scripts/portal/check-portal-render.sh
  [ "$status" -ne 0 ]
  [[ "$output" == *'changed more than the portal image'* ]]
}

@test "restoring the stock image cannot reuse a processed receipt API without its permission policy" {
  export STORE=persistentVolumeClaim
  run scripts/portal/check-portal-render.sh
  [ "$status" -ne 0 ]
  [[ "$output" == *'unexpected stock portal'* ]]
}

@test "a late config override cannot disable sign-in despite the chart flags" {
  export OVERRIDE='openchoreo: {features: {auth: {enabled: false}}}'
  run scripts/portal/check-portal-render.sh
  [ "$status" -ne 0 ]
  [[ "$output" == *'unexpected runtime override'* ]]
}

@test "an ambiguous stock image digest stops the comparison before rendering" {
  sed -i 's/^PORTAL_STOCK_IMAGE_DIGEST=.*/PORTAL_STOCK_IMAGE_DIGEST=unknown/' versions.env
  run scripts/portal/check-portal-render.sh
  [ "$status" -ne 0 ]
  [[ "$output" == *'invalid stock portal digest'* ]]
  [ -z "$(calls)" ]
}
