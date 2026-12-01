# Platform foundation (OpenSpec change add-platform-foundation): the k3d cluster, its tools,
# ports, hairpin, tunnels, health checks and teardown. Logic lives in scripts/foundation/.

# Check the foundation's pins, ports, k3d config, hairpin, probe and docs (offline)
[group('check')]
check-foundation:
    scripts/foundation/check-foundation.sh
