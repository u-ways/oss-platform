#!/usr/bin/env bash
# Print a client-credentials access token of ThunderID application service_mcp_client, for MCP
# clients that cannot sign in over plain HTTP (design "occ and MCP" of add-openchoreo-core). The
# chart binds this client to ClusterAuthzRole admin, so the token is an ADMIN token; it is
# valid for one hour and works on both MCP servers. Send it as "Authorization: Bearer <token>".
#
# Usage: scripts/openchoreo/show-mcp-token.sh
# Output: the token alone on stdout. The client secret reaches curl only in a 0600 config file.
# Exit codes: 0 printed; 1 the cluster, the Secret or ThunderID cannot be reached.
set -euo pipefail
# shellcheck source=scripts/lib/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/../lib/common.sh"
# shellcheck source=scripts/lib/kube.sh
source "$ROOT/scripts/lib/kube.sh"

TOKEN_URL=http://thunder.openchoreo.localhost:8180/oauth2/token

(($# == 0)) || die "usage: show-mcp-token.sh"
require_cmd kubectl python3 curl jq
require_cluster
config="$(umask 077 && mktemp)"
trap 'rm -f "$config"' EXIT
secret="$(python3 "$ROOT/scripts/openchoreo/credentials.py" get service-mcp-client-secret)"
printf 'user = "service_mcp_client:%s"\n' "$secret" >"$config"
secret=""
answer="$(curl -sS --max-time 15 -K "$config" -d grant_type=client_credentials "$TOKEN_URL")" ||
  die "ThunderID did not answer at $TOKEN_URL"
jq -er '.access_token' <<<"$answer" ||
  die "ThunderID refused the service MCP client: $(jq -r '.error_description // .error // "no answer"' <<<"$answer" 2>/dev/null)"
