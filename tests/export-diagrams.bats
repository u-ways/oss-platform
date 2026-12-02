#!/usr/bin/env bats
# Tests for scripts/export-diagrams.sh with a fake drawio, from a scratch checkout.

load helpers

setup() {
  common_setup
  CO="$BATS_TEST_TMPDIR/checkout"
  mkdir -p "$CO/scripts/lib" "$CO/docs"
  cp "$REPO_ROOT/scripts/export-diagrams.sh" "$CO/scripts/"
  cp "$REPO_ROOT/scripts/lib/common.sh" "$CO/scripts/lib/"
  cat >"$CO/docs/plan.drawio" <<'XML'
<mxfile host="drawio">
  <diagram id="a" name="1 Golden path"><mxGraphModel/></diagram>
  <diagram name="2 Platform by plane" id="b"><mxGraphModel/></diagram>
  <diagram id="c" name="3 Build &amp; roadmap"><mxGraphModel/></diagram>
</mxfile>
XML
  export DISPLAY=:99
  # a PATH with only what the script needs, so drawio and xvfb-run are absent unless faked
  SYS="$BATS_TEST_TMPDIR/sys"
  mkdir -p "$SYS"
  for cmd in bash env dirname basename grep sed tr cat sha256sum; do
    ln -s "$(command -v "$cmd")" "$SYS/$cmd"
  done
}

export_diagrams() {
  env PATH="$BATS_TEST_TMPDIR/bin:$SYS" "$CO/scripts/export-diagrams.sh"
}

@test "each page exports to a 1-based index and a kebab-case slug" {
  fake drawio
  run export_diagrams
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = "docs/plan-1-golden-path.png" ]
  [ "${lines[1]}" = "docs/plan-2-platform-by-plane.png" ]
  [ "${lines[2]}" = "docs/plan-3-build-roadmap.png" ]
  run cat "$CALLS"
  [ "${lines[0]}" = "drawio --export --format png --page-index 1 --scale 2 --border 10 --embed-diagram --output $CO/docs/plan-1-golden-path.png $CO/docs/plan.drawio" ]
  [[ "${lines[2]}" == "drawio --export --format png --page-index 3 "* ]]
  [ -s "$CO/docs/plan-3-build-roadmap.png" ]
}

@test "a missing drawio is named" {
  run export_diagrams
  [ "$status" -eq 1 ]
  [[ "$output" == *"drawio not found: install draw.io Desktop"* ]]
}

@test "with no display and no xvfb-run it fails clearly" {
  fake drawio
  unset DISPLAY WAYLAND_DISPLAY
  run export_diagrams
  [ "$status" -eq 1 ]
  [[ "$output" == *"no display (DISPLAY or WAYLAND_DISPLAY) and no xvfb-run"* ]]
}

@test "with no display it runs drawio under xvfb-run" {
  fake drawio
  fake xvfb-run 'shift; exec "$@"'
  unset DISPLAY WAYLAND_DISPLAY
  run export_diagrams
  [ "$status" -eq 0 ]
  grep -q '^xvfb-run -a drawio --export' "$CALLS"
}

@test "a failed export is reported" {
  fake drawio 'exit 0'
  run export_diagrams
  [ "$status" -eq 1 ]
  [[ "$output" == *"drawio did not write docs/plan-1-golden-path.png"* ]]
}

@test "the masterplan gets a stamp of its source and images, in page order" {
  fake drawio 'out=""; while (($#)); do if [[ "$1" == --output ]]; then out=$2; fi; shift; done; printf "png %s" "$out" >"$out"'
  mv "$CO/docs/plan.drawio" "$CO/docs/masterplan.drawio"
  run export_diagrams
  [ "$status" -eq 0 ]
  [ "${lines[3]}" = "docs/masterplan.drawio.sha256" ]
  run cat "$CO/docs/masterplan.drawio.sha256"
  [ "${#lines[@]}" -eq 4 ]
  [[ "${lines[0]}" == *"  masterplan.drawio" ]]
  [[ "${lines[3]}" == *"  masterplan-3-build-roadmap.png" ]]
  (cd "$CO/docs" && sha256sum -c masterplan.drawio.sha256 >/dev/null)
}

@test "other diagrams get no stamp" {
  fake drawio 'out=""; while (($#)); do if [[ "$1" == --output ]]; then out=$2; fi; shift; done; printf "png" >"$out"'
  run export_diagrams
  [ "$status" -eq 0 ]
  [ ! -e "$CO/docs/plan.drawio.sha256" ]
}
