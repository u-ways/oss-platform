#!/usr/bin/env bash
# All live operations enter through on-server.sh under the server lock.
set -euo pipefail
# shellcheck source=scripts/lib/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/../lib/common.sh"
cd "$ROOT"
case ${1:-} in
  plan) [[ $# == 1 ]] || die 'usage: just plan-queue' ;;
  runner-install | runner-remove)
    [[ $# == 2 && ( $2 == --dry-run || $2 == --apply ) ]] ||
      die "usage: just ${1#runner-}-receipt-runner --dry-run|--apply"
    ;;
  runner-verify) [[ $# == 1 ]] || die 'usage: just verify-receipt-runner' ;;
  install | remove)
    [[ ( ${2:-} == --dry-run || ${2:-} == --apply ) &&
      ( $# == 2 || ( $1 == remove && $# == 3 && $3 == --delete-storage ) ) ]] ||
      die "usage: just $1-queue --dry-run|--apply (removal also accepts --delete-storage)"
    ;;
  verify) [[ $# == 1 || ( $# == 2 && $2 == --broker-only ) ]] || die 'usage: just verify-queue [--broker-only]' ;;
  run)
    [[ ( $# == 2 && $2 =~ ^(publish|work|prove)$ ) ||
      ( $# == 3 && $2 == publish && $3 =~ ^receipt-[0-9a-f]{16}$ ) ]] ||
      die 'usage: just run-receipt publish [receipt-ID] | work | prove'
    ;;
  *) die 'unknown queue operation' ;;
esac
load_versions NATS_IMAGE TEAMS_CONTROLLER_IMAGE
if [[ $1 == plan ]]; then
  scripts/queue/install-client.sh --check
else
  # shellcheck source=scripts/lib/kube.sh
  source "$ROOT/scripts/lib/kube.sh"
  require_cmd kubectl python3 openssl
  require_cluster
  scripts/queue/install-client.sh
fi
export PYTHONPATH="$ROOT/.tools/queue/nats.whl:$ROOT/examples/payments-receipts:$ROOT/scripts/openchoreo"
if [[ $1 == runner-* ]]; then exec python3 -B scripts/queue/runner.py "$@"; fi
exec python3 -B scripts/queue/lifecycle.py "$@"
