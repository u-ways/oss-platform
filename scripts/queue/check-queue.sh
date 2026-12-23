#!/usr/bin/env bash
set -euo pipefail
# shellcheck source=scripts/lib/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/../lib/common.sh"
# shellcheck source=scripts/openchoreo/lib.sh
source "$ROOT/scripts/openchoreo/lib.sh"
cd "$ROOT"
load_versions OPENCHOREO_VERSION NATS_IMAGE NATS_SERVER_VERSION TEAMS_CONTROLLER_IMAGE
[[ $NATS_IMAGE =~ ^docker\.io/library/nats:"$NATS_SERVER_VERSION"@sha256:[a-f0-9]{64}$ ]] || die 'invalid NATS image pin'
scripts/queue/install-client.sh --check
app="$ROOT/examples/payments-receipts"
export PYTHONPATH="$ROOT/.tools/queue/nats.whl:$app:$ROOT/scripts/queue:$ROOT/platform/queue:$ROOT/scripts/openchoreo"
export KUBECONFIG=/dev/null
QUEUE_CP_CHART="$(fetch_chart openchoreo-control-plane)"
export QUEUE_CP_CHART
python3 "$app/contract.py"
python3 -m unittest discover -s "$app"
tools/.venv/bin/python -m unittest discover -s tests/queue
