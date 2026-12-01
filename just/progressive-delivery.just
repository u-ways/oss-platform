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

# Apply the rollout-service component type, its analysis template, PodMonitor and agent role
[group('progressive-delivery')]
[group('server')]
[positional-arguments]
apply-rollout-service *args:
    @scripts/on-server.sh {{ recipe_name() }} "$@"

# Install or converge the progressive-delivery layer: Argo Rollouts, then the rollout-service objects
[group('progressive-delivery')]
[group('server')]
[positional-arguments]
install-progressive-delivery *args:
    @scripts/on-server.sh {{ recipe_name() }} "$@"

# Apply the canary drill's project, component and workload, and wait for its development release
[group('progressive-delivery')]
[group('server')]
[positional-arguments]
apply-drill *args:
    @scripts/on-server.sh {{ recipe_name() }} "$@"

# Delete the canary drill's project, bindings and namespaces (its release record in git stays)
[group('progressive-delivery')]
[group('server')]
[positional-arguments]
delete-drill *args:
    @scripts/on-server.sh {{ recipe_name() }} "$@"

# Print a component's ComponentRelease as a cleaned snapshot for releases/ (read-only)
[group('progressive-delivery')]
[group('server')]
[positional-arguments]
export-release component release *namespace:
    @scripts/on-server.sh {{ recipe_name() }} "$@"

# Apply one component's production release record from releases/ after checking its owners
[group('progressive-delivery')]
[group('server')]
[positional-arguments]
apply-release component *namespace:
    @scripts/on-server.sh {{ recipe_name() }} "$@"

# Apply every production release record under releases/, skipping unregistered components
[group('progressive-delivery')]
[group('server')]
[positional-arguments]
apply-releases *args:
    @scripts/on-server.sh {{ recipe_name() }} "$@"

# List a component's releases with image, age and the environments bound to each
[group('progressive-delivery')]
[group('server')]
[positional-arguments]
list-releases component *namespace:
    @scripts/on-server.sh {{ recipe_name() }} "$@"

# Record a production release in releases/ and start its canary (workstation; prints the git commands)
[group('progressive-delivery')]
[group('workstation')]
[positional-arguments]
release-canary component release *namespace:
    @scripts/progressive-delivery/release-canary.sh "$@"

# Show a component's production Rollout: step, weight, ReplicaSets, pods and AnalysisRuns
[group('progressive-delivery')]
[group('server')]
[positional-arguments]
get-rollout component *namespace:
    @scripts/on-server.sh {{ recipe_name() }} "$@"

# Promote a component's paused production canary to the next step (--full skips the remaining steps)
[group('progressive-delivery')]
[group('server')]
[positional-arguments]
promote-rollout component *args:
    @scripts/on-server.sh {{ recipe_name() }} "$@"

# Abort a component's production canary: every pod goes back to the stable release
[group('progressive-delivery')]
[group('server')]
[positional-arguments]
abort-rollout component *namespace:
    @scripts/on-server.sh {{ recipe_name() }} "$@"

# Run the canary drill on a component (default rollout-drill): every check, evidence, then restore
[group('progressive-delivery')]
[group('server')]
[positional-arguments]
drill-canary *args:
    @scripts/on-server.sh {{ recipe_name() }} "$@"

# Check the installed progressive-delivery layer on the live cluster, read-only (one row per check)
[group('progressive-delivery')]
[group('server')]
[positional-arguments]
verify-progressive-delivery *args:
    @scripts/on-server.sh {{ recipe_name() }} "$@"
