# Progressive delivery (OpenSpec change add-progressive-delivery): Argo Rollouts, the
# rollout-service component type that renders production as a canary Rollout, Prometheus
# analysis with automatic rollback, releases recorded in git under releases/, and the canary drill.
# Logic lives in scripts/progressive-delivery/; manifests and the probe in platform/progressive-delivery/.

# Test and build the rollout probe image with Docker and print its tag and coverage (CI publishes it)
[group('progressive-delivery')]
[group('tools')]
[positional-arguments]
build-rollout-probe *args:
    @scripts/progressive-delivery/build-rollout-probe.sh "$@"
