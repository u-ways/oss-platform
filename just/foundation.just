# Platform foundation (OpenSpec change add-platform-foundation): the k3d cluster, its tools,
# ports, hairpin, tunnels, health checks and teardown. Logic lives in scripts/foundation/.

# Check the foundation's pins, ports, k3d config, hairpin, probe and docs (offline)
[group('check')]
check-foundation:
    scripts/foundation/check-foundation.sh

# Show the port registry: host ports, workstation tunnels and URLs (--markdown, --update-docs)
[group('info')]
[positional-arguments]
show-ports *args:
    @scripts/foundation/show-ports.sh "$@"

# Check the server's prerequisites for the cluster: Docker, pinned tools, inotify, ports, disk
[group('server')]
[positional-arguments]
verify-host *args:
    @scripts/on-server.sh {{ recipe_name() }} "$@"

# Create the k3d cluster oss-platform, or start and repair an existing one (idempotent)
[group('server')]
[positional-arguments]
create-cluster *args:
    @scripts/on-server.sh {{ recipe_name() }} "$@"

# Delete the k3d cluster oss-platform, its network, volume and kubeconfig, and prove they are gone
[group('server')]
[positional-arguments]
delete-cluster *args:
    @scripts/on-server.sh {{ recipe_name() }} "$@"

# Run kubectl against the platform cluster, on the server (the workstation holds no kubeconfig)
[group('server')]
[positional-arguments]
run-kubectl *args:
    @scripts/on-server.sh {{ recipe_name() }} "$@"

# Deploy the probe workload (podinfo from GHCR on NodePort 30000) for the live checks
[group('server')]
[positional-arguments]
deploy-probe *args:
    @scripts/on-server.sh {{ recipe_name() }} "$@"

# Delete the probe workload and its namespace
[group('server')]
[positional-arguments]
delete-probe *args:
    @scripts/on-server.sh {{ recipe_name() }} "$@"

# Check the whole foundation layer on the live cluster, with a throwaway probe (PASS/FAIL table)
[group('server')]
[positional-arguments]
verify-foundation *args:
    @scripts/on-server.sh {{ recipe_name() }} "$@"

# Open ssh tunnels from this workstation to the platform's UIs (default rows, or the names given)
[group('workstation')]
[positional-arguments]
open-tunnels *args:
    @scripts/foundation/open-tunnels.sh "$@"

# Prove the tunnel path: deploy the probe, fetch it through a tunnel, close it and delete the probe
[group('workstation')]
verify-tunnels:
    @scripts/foundation/verify-tunnels.sh

# Remove the cluster, its pulled images and state (and with --tools the six foundation tools)
[group('server')]
[positional-arguments]
destroy-foundation *args:
    @scripts/on-server.sh {{ recipe_name() }} "$@"
