# Policy guardrails (OpenSpec change add-policy-guardrails): OPA Gatekeeper and the admission
# policies for OpenChoreo's staging and production environments. Logic lives in
# scripts/policies/; Helm values in platform/gatekeeper/; policies in policies/.

# Install or converge OPA Gatekeeper from the pinned chart and images (--force-upgrade: always run helm)
[group('server')]
[positional-arguments]
install-gatekeeper *args:
    @scripts/on-server.sh {{ recipe_name() }} "$@"

# Check the policies offline: pins, layout, gator suites, cross-policy isolation and the chart render
[group('check')]
check-policies:
    scripts/policies/check-policies.sh

# Apply every policy in order: templates, then constraints once each Gatekeeper pod has loaded them
[group('server')]
[positional-arguments]
apply-policies *args:
    @scripts/on-server.sh {{ recipe_name() }} "$@"
