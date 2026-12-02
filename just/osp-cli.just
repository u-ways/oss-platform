# The osp developer CLI (OpenSpec change add-osp-cli): a uv project in cli/ for Python 3.14, run on
# the workstation. Its checks run offline against fakes; `check` runs check-cli.

# Format the CLI's code and apply ruff's safe fixes
[group('cli')]
[working-directory('cli')]
format-cli:
    uv run --locked --python 3.14 ruff format .
    uv run --locked --python 3.14 ruff check --fix .

# Lint the CLI: ruff's formatter check, then its rules
[group('check')]
[group('cli')]
[working-directory('cli')]
lint-cli:
    uv run --locked --python 3.14 ruff format --check .
    uv run --locked --python 3.14 ruff check .

# Type-check the CLI and its tests with mypy in strict mode
[group('check')]
[group('cli')]
[working-directory('cli')]
typecheck-cli:
    uv run --locked --python 3.14 mypy

# Run the CLI's offline test suite (pytest, branch coverage of at least 90%; pass pytest arguments)
[group('check')]
[group('cli')]
[positional-arguments]
[working-directory('cli')]
test-cli *args:
    uv run --locked --python 3.14 pytest "$@"

# Lint, type-check and test the CLI
[group('check')]
[group('cli')]
check-cli: lint-cli typecheck-cli test-cli

# Install osp from this checkout as an editable uv tool, held to the versions in cli/uv.lock
[group('cli')]
install-osp:
    #!/usr/bin/env bash
    set -euo pipefail
    constraints="$(mktemp)"
    trap 'rm -f "$constraints"' EXIT
    uv export --project cli --locked --no-dev --no-emit-project --format requirements.txt --quiet -o "$constraints"
    uv tool install --force --python 3.14 --editable ./cli --constraints "$constraints"

# Run osp from this checkout without installing it, for example: just run-osp team list
[group('cli')]
[positional-arguments]
run-osp *args:
    uv run --project cli --locked --python 3.14 osp "$@"

# Install the pinned, checksum-verified workstation tools (TOOLS_DESK: occ) and link them into ~/.local/bin
[group('cli')]
[group('tools')]
install-desk-tools:
    scripts/install-tools.sh --link-user-bin desk
