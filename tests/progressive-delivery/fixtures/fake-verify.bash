# shellcheck shell=bash
# A fake kubectl for verify.bats (sourced by fake's body; never run by bats directly): a healthy
# progressive-delivery layer, steered by FAKE_BROKEN, a check id whose answer goes wrong.
broken() { [[ "${FAKE_BROKEN:-}" == "$1" ]]; }
case "$*" in
  "config current-context") echo k3d-oss-platform; exit 0 ;;
  "get --raw /readyz"*) echo ok; exit 0 ;;
  "get nodes -o name"*) echo node/k3d-oss-platform-server-0; exit 0 ;;
esac
args=" $* "
case "$args" in
  *" get crd "*) broken rollouts-crds && echo False || echo True ;;
  *" get deployment argo-rollouts -o jsonpath={.status.availableReplicas}"*) broken controller-available && echo 0 || echo 1 ;;
  *" get deployment argo-rollouts-dashboard "*) echo 1 ;;
  *" get deployment argo-rollouts -o jsonpath={.spec.template"*) echo "quay.io/argoproj/argo-rollouts:v1.10.2@sha256:$(printf 'a%.0s' {1..64})" ;;
  *" auth can-i create rollouts.argoproj.io --as=system:serviceaccount:openchoreo-data-plane:"*) echo yes ;;
  *" auth can-i "*) echo no ;;
  *" get networkpolicy "*)
    echo '{"spec":{"podSelector":{"matchLabels":{"app.kubernetes.io/name":"argo-rollouts-dashboard"}},"ingress":[{"from":[{"ipBlock":{"cidr":"0.0.0.0/0","except":["10.42.0.0/16"]}}],"ports":[{"protocol":"TCP","port":3100}]}]}}' ;;
  *" get clusteranalysistemplate success-rate "*) yq -o=json . "$REPO_ROOT/platform/progressive-delivery/analysis/success-rate.yaml" ;;
  *" get podmonitor "*) echo '{"spec":{"namespaceSelector":{"any":true},"selector":{"matchLabels":{"oss-platform.dev/scrape":"true"}},"podTargetLabels":["rollouts-pod-template-hash"]}}' ;;
  *" get clustercomponenttype "*) echo '{"spec":{"workloadType":"deployment","resources":[{"id":"deployment"},{"id":"rollout"}]}}' ;;
  *" get namespaces -l openchoreo.dev/environment=production -o jsonpath"*) echo dp-default-default-production-1a2b3c4d ;;
  *" get namespaces -l openchoreo.dev/environment=production -o json"*) echo '{"items":[{"metadata":{"name":"dp-p"}}]}' ;;
  *" get rollouts.argoproj.io -A -o name"*) echo rollout.argoproj.io/r ;;
  *" get rollouts.argoproj.io -A -o json"*)
    if broken production-rollouts-healthy; then phase=Degraded; else phase=Healthy; fi
    echo "{\"items\":[{\"metadata\":{\"namespace\":\"dp-p\",\"name\":\"r\"},\"status\":{\"phase\":\"$phase\"}}]}" ;;
esac
exit 0
