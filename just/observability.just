# Observability (OpenSpec change add-observability): OpenChoreo's metrics module as the platform's
# only Prometheus, Grafana in monitoring with dashboards as code, and the PromQL checks.
# Logic lives in scripts/observability/; values, manifests and dashboards in platform/observability/.

# Install or converge the metrics module, the layer's manifests and Grafana (waits until healthy)
[group('server')]
[positional-arguments]
install-observability *args:
    @scripts/on-server.sh {{ recipe_name() }} "$@"

# Remove Grafana, the manifests and the module (--force while OpenChoreo uses it; --purge-data: PVCs too)
[group('server')]
[positional-arguments]
uninstall-observability *flags:
    @scripts/on-server.sh {{ recipe_name() }} "$@"

# Check the observability layer on the live cluster, read-only (PASS/FAIL/SKIP)
[group('server')]
[positional-arguments]
verify-observability *args:
    @scripts/on-server.sh {{ recipe_name() }} "$@"

# Prove the layer's behaviour with throwaway objects (logins, loader, scrape access), then clean up
[group('server')]
[positional-arguments]
test-observability *args:
    @scripts/on-server.sh {{ recipe_name() }} "$@"

# Run one PromQL check set (platform, rollouts, production, teams team=<name>) and print PASS/FAIL
[group('server')]
[positional-arguments]
verify-promql set *params:
    @scripts/on-server.sh {{ recipe_name() }} "$@"

# Run one instant PromQL query and print each series' labels and value (quote the expression)
[group('server')]
[positional-arguments]
query-prometheus expr:
    @scripts/on-server.sh {{ recipe_name() }} "$@"

# Print the generated Grafana admin password (the only recipe that prints it)
[group('server')]
[positional-arguments]
show-grafana-password *args:
    @scripts/on-server.sh {{ recipe_name() }} "$@"

# Open Grafana from this workstation at http://localhost:3000 through an ssh tunnel
[group('workstation')]
open-grafana:
    @just open-tunnels grafana

# Check the observability layer offline: pins, renders, policies, dashboards, PromQL and guards
[group('check')]
check-observability:
    scripts/observability/check-observability.sh

# Re-vendor the Argo Rollouts dashboard at ARGO_ROLLOUTS_VERSION and print its sha256 (needs the network)
[group('docs')]
update-rollouts-dashboard:
    scripts/observability/update-rollouts-dashboard.sh
