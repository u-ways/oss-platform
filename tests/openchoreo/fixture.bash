# shellcheck shell=bash
# Shared by the tests of the OpenChoreo core's offline checks. Load it after ../helpers.
#
#   make_root                 copy the files the checks read into $ROOT_COPY and print nothing
#   run_checks <check>…       run check-openchoreo.sh --root $ROOT_COPY with the checks named
#   published <kind> [n]      print the n-th (default 1st) value of that kind from the list, so
#                             tests plant published values without spelling them out

make_root() {
  ROOT_COPY="$BATS_TEST_TMPDIR/root"
  mkdir -p "$ROOT_COPY"
  (cd "$REPO_ROOT" && cp -R --parents versions.env NOTICE LICENSES platform/openchoreo \
    platform/foundation/ports.tsv scripts/openchoreo scripts/lib/kube.sh just/openchoreo.just \
    docs/platform-core.md "$ROOT_COPY/")
  export ROOT_COPY
}

run_checks() {
  run "$REPO_ROOT/scripts/openchoreo/check-openchoreo.sh" --root "$ROOT_COPY" "$@"
}

published() {
  awk -v k="$1" -v n="${2:-1}" '$1 == k && ++i == n {print $2; exit}' "$REPO_ROOT/platform/openchoreo/published-defaults.txt"
}
