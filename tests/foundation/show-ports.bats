#!/usr/bin/env bats
# Tests for scripts/foundation/show-ports.sh, run from a scratch checkout so --update-docs
# rewrites a scratch docs/access.md.

load ../helpers

setup() {
  common_setup
  CO="$BATS_TEST_TMPDIR/checkout"
  mkdir -p "$CO/scripts/lib" "$CO/scripts/foundation" "$CO/platform/foundation" "$CO/docs"
  cp "$REPO_ROOT/scripts/lib/common.sh" "$REPO_ROOT/scripts/lib/ports.sh" "$CO/scripts/lib/"
  cp "$REPO_ROOT/scripts/foundation/show-ports.sh" "$CO/scripts/foundation/"
  cp "$REPO_ROOT/platform/foundation/ports.tsv" "$CO/platform/foundation/"
  printf '# Access\n\nBefore.\n\n<!-- ports:start -->\nstale table\n<!-- ports:end -->\n\nAfter.\n' >"$CO/docs/access.md"
}

show_ports() {
  "$CO/scripts/foundation/show-ports.sh" "$@"
}

@test "the default table lists every row with its URL" {
  run show_ports
  [ "$status" -eq 0 ]
  [[ "${lines[0]}" == "NAME "*"SERVER "*"URL" ]]
  [ "${#lines[@]}" -eq "$(($(grep -vc '^#' "$CO/platform/foundation/ports.tsv") + 1))" ]
  [[ "$output" == *"grafana "*"3000 "*"30030 "*"http://localhost:3000"* ]]
}

@test "--markdown prints one table row per registry row" {
  run show_ports --markdown
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = "| Name | Server port | Node port | Kind | Workstation port | Default tunnel | Owner | URL | Health check |" ]
  [ "${lines[1]}" = "| --- | --- | --- | --- | --- | --- | --- | --- | --- |" ]
  [[ "$output" == *'| `probe` | 30000 | 30000 | nodeport | 30000 | no | `add-platform-foundation` | `http://127.0.0.1:30000/healthz` | `http://127.0.0.1:30000/healthz` |'* ]]
  [[ "$output" == *'| `kube-api` | 6550 | 6443 | kube-api | - | no | `add-platform-foundation` | `https://127.0.0.1:6550` | - |'* ]]
}

@test "--update-docs replaces only the block between the markers" {
  run show_ports --update-docs
  [ "$status" -eq 0 ]
  doc="$CO/docs/access.md"
  [[ "$(cat "$doc")" == "# Access"*"Before."*"<!-- ports:start -->"*"<!-- ports:end -->"*"After." ]]
  run ! grep -q 'stale table' "$doc"
  block="$(sed -n '/^<!-- ports:start -->$/,/^<!-- ports:end -->$/p' "$doc" | sed '1d;$d')"
  [ "$block" = "$(show_ports --markdown)" ]
  before="$(cat "$doc")"
  show_ports --update-docs
  [ "$(cat "$doc")" = "$before" ]
}

@test "--update-docs keeps the mode of docs/access.md and leaves no temporary file" {
  chmod 664 "$CO/docs/access.md"
  run show_ports --update-docs
  [ "$status" -eq 0 ]
  [ "$(stat -c %a "$CO/docs/access.md")" = 664 ]
  [ "$(find "$CO/docs" -type f | wc -l)" -eq 1 ]
}

@test "--update-docs fails when the markers are missing" {
  printf '# Access\n' >"$CO/docs/access.md"
  run show_ports --update-docs
  [ "$status" -eq 1 ]
  [[ "$output" == *"needs the lines <!-- ports:start --> and <!-- ports:end -->"* ]]
}

@test "a malformed registry fails" {
  printf 'broken\trow\n' >>"$CO/platform/foundation/ports.tsv"
  run show_ports
  [ "$status" -eq 1 ]
  [[ "$output" == *"expected 9 tab-separated fields"* ]]
}

@test "an unknown option is rejected" {
  run show_ports --html
  [ "$status" -eq 1 ]
  [[ "$output" == *"usage: show-ports.sh"* ]]
}
