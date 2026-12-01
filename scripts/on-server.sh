#!/usr/bin/env bash
# Run a [server] recipe where the platform lives (design D3). Every server recipe's body is
#   @scripts/on-server.sh {{ recipe_name() }} [--run <command> [<fixed-arg>…] --] "$@"
#
# On the server (already delegated, OSS_PLATFORM_SERVER empty or "local", or this host is
# the server) it takes the server lock and runs the implementation in place. Anywhere else
# it syncs the working tree to the server and runs `just <recipe> <args>` there over ssh,
# through bash whatever the remote login shell is, so arguments arrive unchanged. Only the
# remote directory, the recipe name and its arguments travel: no local variable or .env
# value is put on the remote command line.
#
# Usage: scripts/on-server.sh <recipe> [--run <command> [<fixed-arg>…] --] [<recipe-arg>…]
#   The implementation is the --run command, else scripts/<recipe>.sh, else the single
#   scripts/*/<recipe>.sh; it is resolved before anything is synced.
# Environment: see scripts/lib/delegate.sh.
# Exit codes: the implementation's status (the remote recipe's, when delegated); 75 the
#   server lock stayed busy for 900 s; 255 ssh failed; 1 no or several implementations, or
#   the server cannot be reached.
set -euo pipefail
# shellcheck source=scripts/lib/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib/common.sh"
# shellcheck source=scripts/lib/delegate.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib/delegate.sh"

(($# >= 1)) || die "usage: on-server.sh <recipe> [--run <command> [<fixed-arg>…] --] [<recipe-arg>…]"
recipe=$1
shift
cd "$ROOT"
resolve_impl "$ROOT" "$recipe" "$@" || exit 1
shift "$IMPL_ARGC"

if run_here; then
  if [[ "${OSS_PLATFORM_LOCKED:-}" != 1 ]]; then
    take_server_lock
  fi
  export OSS_PLATFORM_ON_SERVER=1 OSS_PLATFORM_LOCKED=1
  exec "${IMPL[@]}" "$@"
fi

if [[ -n "${VERIFY_ROWS:-}" ]]; then
  warn "VERIFY_ROWS is not sent to the server, so \`just $recipe\` writes no rows; run it on the server with a path there to collect them"
fi
take_workstation_lock
"$ROOT/scripts/sync-server.sh"

args=""
for arg in "$@"; do
  args+=" $(printf '%q' "$arg")"
done
script="cd $(printf '%q' "$OSS_PLATFORM_REMOTE_DIR") && export OSS_PLATFORM_ON_SERVER=1"
# shellcheck disable=SC2016 # $PWD, $HOME and $PATH expand on the server
script+=' PATH="$PWD/.tools/bin:$HOME/.local/bin:$PATH"'
script+=" && scripts/install-tools.sh --quiet just && exec just $(printf '%q' "$recipe")$args"

tty=()
if [[ -t 0 && -t 1 ]]; then
  tty=(-t)
fi
exec ssh "${tty[@]}" -o BatchMode=yes "$OSS_PLATFORM_SERVER" "bash -c $(printf '%q' "$script")"
