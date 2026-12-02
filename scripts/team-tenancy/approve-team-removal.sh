#!/usr/bin/env bash
# Approve a mass team removal (design D6 of add-team-tenancy): refuse unless HASH is the published
# snapshot's hash (as show-team-status prints it, and plan-teams once that snapshot is published),
# print the teams the approval lets the controller remove, then set
# oss-platform.dev/approve-mass-removal=HASH on teams-source. The approval binds to that exact
# snapshot: publishing another one needs a new approval. The order is plan-teams, apply-teams,
# then approve-team-removal with the published hash.
#
# Usage: scripts/team-tenancy/approve-team-removal.sh HASH
# Exit codes: 0 approved; 1 HASH is not the published snapshot's hash, or nothing is published;
#   2 HASH is not 64 lower-case hex digits.
set -euo pipefail
# shellcheck source=scripts/lib/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/../lib/common.sh"
# shellcheck source=scripts/lib/kube.sh
source "$ROOT/scripts/lib/kube.sh"
# shellcheck source=scripts/team-tenancy/lib.sh
source "$ROOT/scripts/team-tenancy/lib.sh"

(($# == 1)) || die 2 "usage: approve-team-removal.sh HASH"
want=$1
[[ "$want" =~ ^[0-9a-f]{64}$ ]] || die 2 "'$want' is not a snapshot hash (64 lower-case hex digits); copy it from \`just show-team-status\`"
require_cmd kubectl python3
require_cluster
published="$(tt_published_hash)"
[[ -n "$published" && "$published" != "<no value>" ]] || die "no snapshot is published; run \`just apply-teams\` first"
[[ "$published" == "$want" ]] ||
  die "refusing: $want is not the published snapshot ($published); publish the reviewed snapshot with \`just apply-teams\` first, then approve the hash \`just show-team-status\` prints"

doc="$(kubectl -n "$TT_NS" get configmap "$TT_STATUS" -o 'go-template={{index .data "status.json"}}' 2>/dev/null || true)"
printf '%s' "$doc" | WANT="$want" tt_python -c '
import json, os, sys
try:
    blocked = (json.load(sys.stdin).get("removals") or {}).get("blocked") or {}
except ValueError:
    blocked = {}
if blocked.get("hash") == os.environ["WANT"]:
    print("this approves removing: " + ", ".join(blocked.get("teams", [])))
else:
    print("no removal is blocked for this snapshot now; the approval applies to it only")'
kubectl -n "$TT_NS" annotate --overwrite configmap "$TT_SOURCE" "$TT_APPROVAL_ANNOTATION=$want" >/dev/null
printf 'approved snapshot %s; the controller removes the teams one per pass\n' "$want"
