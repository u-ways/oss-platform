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

# Check the progressive-delivery layer offline: pins, render, guardrails, probe, query and drill tests
[group('check')]
check-progressive-delivery:
    scripts/progressive-delivery/check-progressive-delivery.sh

# Download Argo Rollouts' release manifests into the cache and verify their SHA-256 pins
[group('progressive-delivery')]
[group('tools')]
fetch-rollouts:
    @scripts/progressive-delivery/fetch.sh >/dev/null

# Install or converge Argo Rollouts (verified manifests, hardened, read-only dashboard; idempotent)
[group('progressive-delivery')]
[group('server')]
[positional-arguments]
install-rollouts *args:
    @scripts/on-server.sh {{ recipe_name() }} "$@"

# Open the read-only Argo Rollouts dashboard at http://localhost:3100/rollouts through an ssh tunnel
[group('progressive-delivery')]
[group('workstation')]
open-rollouts:
    @just open-tunnels rollouts
