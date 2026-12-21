# Capstone demo (OpenSpec change add-capstone-demo): one read-only `just verify` across every layer,
# the golden-path run, the canary drill on the demo app, the end-to-end proof and its evidence, the
# demo steps, and the checks that keep the capstone documents true. Logic lives in
# scripts/capstone-demo/ (standard-library Python behind thin shell wrappers); settings in verify/.

# Prove every verify layer (or those named): one PASS/FAIL table, a rubric summary and a redacted report
[group('capstone')]
[positional-arguments]
verify *layers:
    @scripts/capstone-demo/capstone.sh verify "$@"

# Run the server-side verify layers and print their rows as JSON between markers (called by verify)
[group('capstone')]
[group('server')]
[positional-arguments]
verify-layers *args:
    @scripts/on-server.sh {{ recipe_name() }} "$@"

# Golden path on the demo app: osp app create, policy data, staging, production, then a canary release
[arg("confirm", long="confirm", pattern="yes|no")]
[arg("relay", long="relay", pattern="yes|no")]
[group('capstone')]
[group('workstation')]
run-golden-path confirm="no" relay="no":
    @scripts/capstone-demo/capstone.sh golden-path --confirm={{ confirm }} --relay={{ relay }}

# Record an image's scan counts and coverage in the guardrails' data files, apply them, prove admission
[group('capstone')]
[group('workstation')]
[positional-arguments]
record-policy-data image sha:
    @scripts/capstone-demo/capstone.sh policy-data "$@"

# Dry-run a compliant parked Deployment with an image in a production-labelled throwaway namespace
[group('capstone')]
[group('server')]
[positional-arguments]
verify-image-admission *args:
    @scripts/on-server.sh {{ recipe_name() }} "$@"

# Import an image from the server's Docker into the cluster (the opt-in relay of the golden path)
[group('capstone')]
[group('server')]
[positional-arguments]
import-image *args:
    @scripts/on-server.sh {{ recipe_name() }} "$@"

# Canary drill on the demo app: split, promote, abort, automatic abort; always ends Healthy
[group('capstone')]
[group('server')]
[positional-arguments]
drill-capstone *args:
    @scripts/on-server.sh {{ recipe_name() }} "$@"

# Platform verify, golden path, teams controller proof, drill and a full verify into one report
[arg("confirm", long="confirm", pattern="yes|no")]
[arg("rebuild", long="rebuild", pattern="yes|no")]
[group('capstone')]
[group('workstation')]
prove-capstone rebuild="no" confirm="no":
    @scripts/capstone-demo/capstone.sh prove --rebuild={{ rebuild }} --confirm={{ confirm }}

# Write the sanitised summary of the latest complete proof to docs/evidence/ (prints the git add line)
[group('capstone')]
[group('workstation')]
record-evidence:
    @scripts/capstone-demo/capstone.sh record-evidence

# Reset production to the demo's start state, check the tunnelled UIs and run the fast layers
[group('capstone')]
[group('workstation')]
prepare-demo:
    @scripts/capstone-demo/capstone.sh prepare-demo

# Run one narrated step of the ten-minute demo (no step: list them)
[group('capstone')]
[group('workstation')]
[positional-arguments]
run-demo *step:
    @scripts/capstone-demo/capstone.sh demo "$@"

# Run the cluster side of one demo step (called by run-demo)
[group('capstone')]
[group('server')]
[positional-arguments]
run-demo-step *args:
    @scripts/on-server.sh {{ recipe_name() }} "$@"

# Regenerate the capstone map in docs/capstone.md from verify/catalogue.toml
[group('capstone')]
[group('docs')]
render-capstone:
    @scripts/capstone-demo/capstone.sh render

# Check the capstone layer offline: unit and bats tests, ruff, mypy, registry, catalogue, documents
[group('check')]
check-capstone:
    scripts/capstone-demo/check-capstone.sh
