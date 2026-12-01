#!/usr/bin/env bash
# Fixture for check-foundation's tunnels-only check: a second script that opens a forward.
set -euo pipefail
exec ssh -N -T -L 127.0.0.1:3000:127.0.0.1:3000 u-server
