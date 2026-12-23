#!/usr/bin/env bash
# Start only a disposable loopback broker. No target, login or cluster configuration.
set -euo pipefail
# shellcheck source=scripts/lib/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/../lib/common.sh"
[[ $# == 0 ]] || die 'usage: just test-queue'
require_cmd python3 openssl
cd "$ROOT"
scripts/install-tools.sh --quiet nats-server
scripts/queue/install-client.sh
exec env -i PATH="$PATH" PYTHONPATH="$ROOT/.tools/queue/nats.whl:$ROOT/examples/payments-receipts:$ROOT/scripts/queue:$ROOT/platform/queue" \
  python3 -B tests/queue/proof.py
