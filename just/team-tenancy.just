# Team tenancy (OpenSpec change add-team-tenancy): teams as files in teams/, published as one
# snapshot and reconciled by a small in-cluster controller into OpenChoreo namespaces, projects,
# bindings, access bindings and ThunderID groups. Logic lives in scripts/team-tenancy/; the
# controller and the manifests in platform/team-tenancy/.

# Check the team layer offline: team files, unit and bats tests, ruff, mypy, render and guardrails
[group('check')]
[group('team-tenancy')]
check-teams:
    scripts/team-tenancy/check-teams.sh

# Validate the team files against the schema and the controller's model (an empty folder is valid)
[group('check')]
[group('team-tenancy')]
[positional-arguments]
validate-teams *dir:
    @scripts/team-tenancy/validate-teams.sh "$@"

# Run the team layer's unit tests and bats tests (unittest, bats, or both)
[group('check')]
[group('team-tenancy')]
[positional-arguments]
test-team-model *suites:
    @scripts/team-tenancy/test-team-model.sh "$@"

# Install or converge the teams controller, its RBAC, admission policies and the team project type
[group('server')]
[group('team-tenancy')]
[positional-arguments]
install-team-tenancy *args:
    @scripts/on-server.sh {{ recipe_name() }} "$@"

# Remove the teams controller and its policies; every team stays unless given remove-teams
[group('server')]
[group('team-tenancy')]
[positional-arguments]
uninstall-team-tenancy *args:
    @scripts/on-server.sh {{ recipe_name() }} "$@"

# Publish teams/ as the team snapshot and wait until the controller has observed it
[group('server')]
[group('team-tenancy')]
[positional-arguments]
apply-teams *args:
    @scripts/on-server.sh {{ recipe_name() }} "$@"

# Approve removing more than two teams at once, bound to the published snapshot's hash
[group('server')]
[group('team-tenancy')]
[positional-arguments]
approve-team-removal hash:
    @scripts/on-server.sh {{ recipe_name() }} "$@"

# Preview what publishing teams/ would change, without changing anything
[group('server')]
[group('team-tenancy')]
[positional-arguments]
plan-teams *args:
    @scripts/on-server.sh {{ recipe_name() }} "$@"

# Show the controller's last pass: snapshot hash, age, outcome, ThunderID state and team states
[group('server')]
[group('team-tenancy')]
[positional-arguments]
show-team-status *args:
    @scripts/on-server.sh {{ recipe_name() }} "$@"

# Create the seeded teams' demo users in ThunderID with passwords generated into a Secret
[group('server')]
[group('team-tenancy')]
[positional-arguments]
create-demo-users *args:
    @scripts/on-server.sh {{ recipe_name() }} "$@"

# Print one demo user's generated password (USER: payments-dev or payments-dev@example.org)
[group('server')]
[group('team-tenancy')]
[positional-arguments]
show-demo-password user:
    @scripts/on-server.sh {{ recipe_name() }} "$@"

# Seed the teams: install the team layer, create the demo users, publish teams/
[group('server')]
[group('team-tenancy')]
[positional-arguments]
seed-teams *args:
    @scripts/on-server.sh {{ recipe_name() }} "$@"

# Verify the team tenancy on the live cluster, read-only, one line per stable check (PASS/FAIL/SKIP)
[group('server')]
[group('team-tenancy')]
[positional-arguments]
verify-teams *args:
    @scripts/on-server.sh {{ recipe_name() }} "$@"

# Prove the controller live with throwaway teams (creation, revocation, cleanup, drift and guards), then restore
[group('server')]
[group('team-tenancy')]
[positional-arguments]
test-team-tenancy *args:
    @scripts/on-server.sh {{ recipe_name() }} "$@"

# Inspect the published source, last controller pass and live team inventory as JSON
[group('server')]
[group('team-tenancy')]
[positional-arguments]
inspect-team-state *args:
    @scripts/on-server.sh {{ recipe_name() }} "$@"

# Conditionally publish one reviewed lab change for serve-teams (ADR 017)
[group('server')]
[group('team-tenancy')]
[positional-arguments]
publish-team-lab *args:
    @scripts/on-server.sh {{ recipe_name() }} "$@"

# Serve the linked Teams view and shared local API (review by default, --lab CLUSTER_UID for the rehearsal)
[group('team-tenancy')]
[group('workstation')]
[positional-arguments]
serve-teams *args:
    @scripts/team-tenancy/serve-teams.sh "$@"
