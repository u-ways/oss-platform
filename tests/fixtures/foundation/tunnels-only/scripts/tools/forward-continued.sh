#!/usr/bin/env bash
# Fixture for check-foundation's tunnels-only check: the forward is on a continued line.
set -euo pipefail
ssh -o BatchMode=yes \
  -L 1:127.0.0.1:1 host
