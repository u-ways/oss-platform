#!/usr/bin/env bash
# Print one demo user's generated password (add-team-tenancy), on request only. USER is the
# username (payments-dev@example.org) or its key (payments-dev) from
# platform/team-tenancy/demo-users.yaml.
#
# Usage: scripts/team-tenancy/show-demo-password.sh USER
# Exit codes: 0 printed; 1 unknown user, or the Secret does not exist (run `just create-demo-users`).
set -euo pipefail
# shellcheck source=scripts/lib/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/../lib/common.sh"
# shellcheck source=scripts/lib/kube.sh
source "$ROOT/scripts/lib/kube.sh"
# shellcheck source=scripts/team-tenancy/lib.sh
source "$ROOT/scripts/team-tenancy/lib.sh"

(($# == 1)) || die "usage: show-demo-password.sh USER (for example payments-dev)"
require_cmd kubectl yq
key="$(USER_ARG="$1" yq -r '.users[] | select(.username == strenv(USER_ARG) or .secretKey == strenv(USER_ARG)) | .secretKey' \
  "$ROOT/platform/team-tenancy/demo-users.yaml")"
[[ -n "$key" ]] || die "unknown demo user '$1'; see platform/team-tenancy/demo-users.yaml"
require_cluster
secret_value "$TT_NS" team-demo-users "$key"
printf '\n'
