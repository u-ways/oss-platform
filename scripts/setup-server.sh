#!/usr/bin/env bash
# Install the server tools (TOOLS_SERVER in versions.env) with links in ~/.local/bin, where
# interactive shells find them, then report the host, the tools and the foundation's host
# checks (scripts/foundation/verify-host.sh). A [server] recipe: it runs on the server. It
# never replaces a ~/.local/bin entry it did not create, and a failing host check is reported
# without changing the exit status.
#
# Usage: scripts/setup-server.sh
# Environment: OSS_PLATFORM_HOME (tool store)
# Exit codes: 0 installed; 1 the installation failed.
set -euo pipefail
# shellcheck source=scripts/lib/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib/common.sh"

load_versions TOOLS_SERVER

os="unknown"
if [[ -r /etc/os-release ]]; then
  os="$(. /etc/os-release && printf '%s' "${PRETTY_NAME:-${NAME:-unknown}}")"
fi
memory="$(awk '/^MemTotal:/ { printf "%.1f GiB", $2 / 1048576 }' /proc/meminfo 2>/dev/null || true)"
disk="$(df -h --output=avail "$HOME" 2>/dev/null | tail -n 1 | tr -d ' ' || true)"

printf 'Host\n'
printf '  %-8s %s\n' \
  host "$(hostname -s 2>/dev/null || uname -n)" \
  os "$os" \
  kernel "$(uname -r)" \
  arch "$(uname -m)" \
  cpus "$(nproc 2>/dev/null || echo unknown)" \
  memory "${memory:-unknown}" \
  disk "${disk:-unknown} free in $HOME"

printf 'Tools (TOOLS_SERVER, linked into ~/.local/bin)\n'
"$ROOT/scripts/install-tools.sh" --link-user-bin server | sed 's/^/  /'

printf 'Host checks (just verify-host)\n'
checks=0
report="$(VERIFY_ROWS='' "$ROOT/scripts/foundation/verify-host.sh" 2>&1)" || checks=$?
# shellcheck disable=SC2016 # the backticks quote a command for the reader
printf '%s\n' "$report" | sed -e '/^FAIL /s/$/ (fix it, then run `just verify-host`)/' -e 's/^/  /'
if ((checks != 0)); then
  log "the server is set up, but a host check failed: fix it, then run \`just verify-host\`"
fi
