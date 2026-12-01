# Policy guardrails (OpenSpec change add-policy-guardrails): OPA Gatekeeper and the admission
# policies for OpenChoreo's staging and production environments. Logic lives in
# scripts/policies/; Helm values in platform/gatekeeper/; policies in policies/.

# Install or converge OPA Gatekeeper from the pinned chart and images (--force-upgrade: always run helm)
[group('server')]
[positional-arguments]
install-gatekeeper *args:
    @scripts/on-server.sh {{ recipe_name() }} "$@"
