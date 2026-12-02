#!/usr/bin/env bash
# Create the seeded teams' demo users in ThunderID (add-team-tenancy) when they do not exist yet:
# passwords are generated per cluster into the Secret oss-platform-teams/team-demo-users (never
# replaced), and each missing user is created with POST /users/tree/default (type
# openchoreo-user) through the gateway, its password read from the Secret into memory. Existing
# users are left unchanged. No password is printed; `just show-demo-password` prints one.
#
# Usage: scripts/team-tenancy/create-demo-users.sh
# Exit codes: 0 every demo user exists; 1 a step failed.
set -euo pipefail
# shellcheck source=scripts/lib/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/../lib/common.sh"
# shellcheck source=scripts/lib/kube.sh
source "$ROOT/scripts/lib/kube.sh"
# shellcheck source=scripts/team-tenancy/lib.sh
source "$ROOT/scripts/team-tenancy/lib.sh"

(($# == 0)) || die "usage: create-demo-users.sh"
require_cmd kubectl yq python3
require_cluster
users="$ROOT/platform/team-tenancy/demo-users.yaml"
mapfile -t keys < <(yq -r '.users[].secretKey' "$users")
((${#keys[@]} > 0)) || die "$users lists no user"
pairs=()
for key in "${keys[@]}"; do
  pairs+=("$key=@random")
done
ensure_secret "$TT_NS" team-demo-users "${pairs[@]}"
yq -o=json '.' "$users" | tt_python "$ROOT/scripts/team-tenancy/idp_admin.py" create-demo-users
