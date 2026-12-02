#!/usr/bin/env bash
# Publish the team files (design D2 of add-team-tenancy): render and validate teams/ with the
# controller's model only (the server has no check toolchain), refuse an empty set, publish the
# snapshot as the ConfigMap oss-platform-teams/teams-source with its SHA-256 annotation (a removal
# approval is cleared whenever a different snapshot is published), then wait up to 60 s until the controller reports
# that hash as observed and print each team's state; when removals are blocked, print the
# approve-team-removal command. Publish from an up-to-date main after review.
#
# Usage: scripts/team-tenancy/apply-teams.sh
# Environment: TEAMS_DIR (tests) replaces teams/; TT_APPLY_WAIT the wait in seconds (default 60).
# Exit codes: 0 the controller observed the snapshot; 1 invalid or empty teams, no controller
#   (nothing is published then), or the snapshot was not observed in time.
set -euo pipefail
# shellcheck source=scripts/lib/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/../lib/common.sh"
# shellcheck source=scripts/lib/kube.sh
source "$ROOT/scripts/lib/kube.sh"
# shellcheck source=scripts/team-tenancy/lib.sh
source "$ROOT/scripts/team-tenancy/lib.sh"

(($# == 0)) || die "usage: apply-teams.sh"
require_cmd kubectl yq python3
wait_s="${TT_APPLY_WAIT:-60}"

rendered="$(tt_render)" || die "the team files are not valid; nothing was published"
hash="${rendered%%$'\n'*}"
snapshot="${rendered#*$'\n'}"
require_cluster
kubectl -n "$TT_NS" get deployment teams-controller >/dev/null 2>&1 ||
  die "the teams controller is not installed, so nothing would apply the teams; run \`just install-team-tenancy\` (or \`just seed-teams\`)"

# An approval binds to the snapshot that was published when it was given: publishing any other
# snapshot clears it, even one whose hash equals an approval given long ago.
approval="$(kubectl -n "$TT_NS" get configmap "$TT_SOURCE" \
  -o "go-template={{with .metadata.annotations}}{{index . \"$TT_APPROVAL_ANNOTATION\"}}{{end}}" 2>/dev/null || true)"
published="$(tt_published_hash)"
if [[ -n "$approval" && "$approval" != "<no value>" && "$published" != "$hash" ]]; then
  kubectl -n "$TT_NS" annotate configmap "$TT_SOURCE" "$TT_APPROVAL_ANNOTATION-" >/dev/null
  log "cleared the removal approval given for the previously published snapshot"
fi

SNAPSHOT="$snapshot" HASH="$hash" tt_python -c '
import json, os
print(json.dumps({"apiVersion": "v1", "kind": "ConfigMap",
  "metadata": {"name": "teams-source", "namespace": "oss-platform-teams",
    "labels": {"app.kubernetes.io/part-of": "oss-platform", "app.kubernetes.io/component": "team-tenancy"},
    "annotations": {"oss-platform.dev/source-sha256": os.environ["HASH"]}},
  "data": {"teams.json": os.environ["SNAPSHOT"]}}))' |
  kubectl apply --server-side --field-manager=oss-platform-teams-publisher --force-conflicts -f - >/dev/null
printf 'published snapshot %s\n' "$hash"

deadline=$((SECONDS + wait_s))
while :; do
  doc="$(kubectl -n "$TT_NS" get configmap "$TT_STATUS" -o 'go-template={{index .data "status.json"}}' 2>/dev/null || true)"
  observed="$(printf '%s' "$doc" | tt_python -c 'import json,sys
try: print(json.load(sys.stdin)["source"]["hash"] or "")
except Exception: print("")')"
  [[ "$observed" == "$hash" ]] && break
  if ((SECONDS >= deadline)); then
    die "the controller did not observe snapshot $hash within ${wait_s}s; see \`just show-team-status\` and \`kubectl -n $TT_NS logs deploy/teams-controller\`"
  fi
  sleep "${KUBE_POLL_INTERVAL}"
done

printf '%s' "$doc" | tt_python -c 'import json, sys
from teams_controller.__main__ import format_status
sys.stdout.write(format_status(json.load(sys.stdin)))'
