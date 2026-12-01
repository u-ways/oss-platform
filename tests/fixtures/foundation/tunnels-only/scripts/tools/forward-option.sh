#!/usr/bin/env bash
# Fixture for check-foundation's tunnels-only check: forwards set as ssh options.
set -euo pipefail
ssh -N -o "LocalForward 127.0.0.1:2 127.0.0.1:2" host
ssh -N -o remoteforward=3:127.0.0.1:3 host
