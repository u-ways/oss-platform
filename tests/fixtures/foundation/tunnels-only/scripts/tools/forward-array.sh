#!/usr/bin/env bash
# Fixture for check-foundation's tunnels-only check: the forward is built in an array.
set -euo pipefail
args=(-N -L 127.0.0.1:9:127.0.0.1:9)
ssh "${args[@]}" host
