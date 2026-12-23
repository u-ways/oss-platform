# oss-platform: the only command surface. CI, docs and agents call these recipes.
# [server] recipes run where the platform lives: from a workstation they sync this tree
# to the server and run the same recipe there over ssh (scripts/on-server.sh, ADR 003).
# Capability recipes live in just/<capability>.just, imported below. No modules.

set shell := ["bash", "-euo", "pipefail", "-c"]
set dotenv-load

export OSS_PLATFORM_HOME := env("OSS_PLATFORM_HOME", env("XDG_DATA_HOME", home_directory() / ".local/share") / "oss-platform")
export PATH := (justfile_directory() / ".tools/bin") + ":" + env("PATH")
export OPENSPEC_TELEMETRY := "0"
export OPENSPEC_NO_UPDATE_CHECK := "1"

# Later changes add one line each here.
import "just/foundation.just"
import "just/openchoreo.just"
import "just/policy-guardrails.just"
import "just/runtime-security.just"
import "just/observability.just"
import "just/progressive-delivery.just"
import "just/team-tenancy.just"
import "just/osp-cli.just"
import "just/capstone-demo.just"
import "just/portal.just"
import "just/queue.just"

# List the recipes
default:
    @just --list --unsorted

# Install the pinned tools that `just check` needs (checksum-verified, no sudo)
[group('tools')]
install-tools:
    scripts/install-tools.sh check
    uv sync --project tools --locked --quiet
    scripts/portal/install-portal-tools.sh
    scripts/queue/install-client.sh

# Run every offline check, exactly as CI does
[group('check')]
check: check-lint check-tests check-foundation check-openchoreo check-policies check-runtime-security check-observability check-progressive-delivery check-teams check-cli check-capstone check-portal check-portal-render test-portal-browser check-queue

# Lint scripts, YAML, workflows, versions, justfiles, JSON, docs and OpenSpec (optionally only some steps)
[group('check')]
[positional-arguments]
check-lint *steps:
    scripts/check-lint.sh "$@"

# Run every bats test under tests/
[group('check')]
check-tests:
    bats --recursive tests

# Install the pinned server tools on the server and report the host and tools
[group('server')]
[positional-arguments]
setup-server *args:
    @scripts/on-server.sh {{ recipe_name() }} "$@"

# Copy this working tree to the server (ignored files such as .env never leave)
[group('server')]
sync-server:
    scripts/sync-server.sh

# Create or update the managed rulesets on GitHub from .github/rulesets/
[group('github')]
apply-rulesets:
    scripts/apply-rulesets.sh

# Show drift between GitHub and .github/rulesets/, and any recent bypass on main (non-zero if either)
[group('github')]
diff-rulesets:
    scripts/diff-rulesets.sh

# Apply the merge, security, release and Actions settings in .github/repository.json
[group('github')]
apply-repo-settings:
    scripts/apply-repo-settings.sh

# Squash-merge a pull request once its required checks are green on its head commit
[group('github')]
[positional-arguments]
merge-pr number:
    scripts/merge-pr.sh "$@"

# Replace the draft release with one for the next version (CI runs this on main)
[group('release')]
draft-release:
    scripts/draft-release.sh

# Publish the current draft release, which creates its immutable vX.Y.Z tag
[group('release')]
publish-release:
    scripts/publish-release.sh

# Re-export every page of docs/*.drawio to PNG (needs draw.io Desktop)
[group('docs')]
export-diagrams:
    scripts/export-diagrams.sh

# Rewrite the justfile and every imported *.just file in just's canonical format
[group('check')]
format-justfile:
    git ls-files -z -- justfile '*.just' | xargs -0 -r -n1 just --fmt --justfile
