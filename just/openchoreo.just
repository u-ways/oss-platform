# Platform core (OpenSpec change add-openchoreo-core): OpenChoreo's control, data and
# observability planes, ThunderID, OpenBao and their prerequisites, installed as pinned code.
# Logic lives in scripts/openchoreo/; values and manifests in platform/openchoreo/.

# Bring the platform up: create or start the cluster, then install every layer in order
[group('server')]
[positional-arguments]
create-platform *args:
    @scripts/on-server.sh {{ recipe_name() }} "$@"

# Install or converge OpenChoreo, all phases or the ones named (credentials ... observability-plane)
[group('server')]
[positional-arguments]
install-openchoreo *args:
    @scripts/on-server.sh {{ recipe_name() }} "$@"

# Check the OpenChoreo layer on the live cluster, all checks or the ones named (PASS/FAIL)
[group('server')]
[positional-arguments]
verify-openchoreo *args:
    @scripts/on-server.sh {{ recipe_name() }} "$@"

# Print the console and ThunderID console logins (--all: every user) from the generated Secret
[group('server')]
[positional-arguments]
show-openchoreo-credentials *args:
    @scripts/on-server.sh {{ recipe_name() }} "$@"

# Print a one-hour admin access token for MCP clients that cannot sign in over plain HTTP
[group('server')]
[positional-arguments]
show-mcp-token *args:
    @scripts/on-server.sh {{ recipe_name() }} "$@"

# Start ThunderID over: uninstall it, delete its claims, then run the identity and control-plane phases
[group('server')]
[positional-arguments]
reset-identity *args:
    @scripts/on-server.sh {{ recipe_name() }} "$@"

# Start OpenSearch over (every stored log is lost): uninstall it, delete its claim and users, reinstall
[group('server')]
[positional-arguments]
reset-opensearch *args:
    @scripts/on-server.sh {{ recipe_name() }} "$@"

# Render every OpenChoreo release with the pinned charts and check the output (offline once cached)
[group('check')]
check-openchoreo:
    scripts/openchoreo/check-openchoreo.sh

# Re-vendor OpenChoreo's default types and traits from a release tag (development time)
[group('workstation')]
[positional-arguments]
update-openchoreo-defaults tag:
    scripts/openchoreo/update-openchoreo-defaults.sh "$@"

# Open the portal, API, ThunderID, observer and application tunnels from this workstation
[group('workstation')]
open-portal:
    @just open-tunnels openchoreo observer apps

# Install the pinned occ on this workstation and sign in to the platform (needs just open-portal)
[group('workstation')]
login-occ:
    @scripts/openchoreo/login-occ.sh

# Prove the portal, its sign-in redirect and the observer through a tunnel from this workstation
[group('workstation')]
verify-portal-access:
    @scripts/openchoreo/verify-portal-access.sh
