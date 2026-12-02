# Runtime security (OpenSpec change add-runtime-security): Falco on the modern eBPF probe with
# Falcosidekick, the platform rules, alert retrieval, the live detection test and the demo.
# Logic lives in scripts/runtime-security/; values, rules and manifests in platform/runtime-security/.

# Install or converge Falco and Falcosidekick (--forwarding auto|on|off; returns once the rules are loaded)
[group('runtime-security')]
[group('server')]
[positional-arguments]
install-falco *args:
    @scripts/on-server.sh {{ recipe_name() }} "$@"

# Remove the Falco release and the falco-system namespace
[group('runtime-security')]
[group('server')]
[positional-arguments]
uninstall-falco *args:
    @scripts/on-server.sh {{ recipe_name() }} "$@"

# Print recent Falco alerts, oldest first: [since (10m)] [namespace|-] [pods|all]
[group('runtime-security')]
[group('server')]
[positional-arguments]
show-alerts *args:
    @scripts/on-server.sh {{ recipe_name() }} "$@"

# Prove detection unattended in the throwaway namespace falco-test, then clean up (PASS/FAIL)
[group('runtime-security')]
[group('server')]
[positional-arguments]
test-runtime-detection *args:
    @scripts/on-server.sh {{ recipe_name() }} "$@"

# Verify the runtime-security layer on the live cluster, one line per stable check (PASS/FAIL/SKIP)
[group('runtime-security')]
[group('server')]
[positional-arguments]
verify-runtime-security *args:
    @scripts/on-server.sh {{ recipe_name() }} "$@"

# Open a root shell in a fresh pod that Falco watches, then print its alerts (needs a terminal)
[group('runtime-security')]
[group('server')]
[positional-arguments]
start-falco-demo *args:
    @scripts/on-server.sh {{ recipe_name() }} "$@"

# Validate a Falco rules file offline against the pinned stable ruleset (needs docker)
[group('check')]
[group('runtime-security')]
[positional-arguments]
lint-falco-rules *args:
    @scripts/runtime-security/lint-falco-rules.sh "$@"

# Check the runtime-security layer offline: pins, rules lint, unit tests and bats tests
[group('check')]
check-runtime-security:
    scripts/runtime-security/check-runtime-security.sh
