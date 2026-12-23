# Type-check the portal and test its available modules with local fixtures
[group('check')]
check-portal:
    scripts/portal/check-portal.sh

# Render the stock control plane and compare an image-only portal override
[group('check')]
check-portal-render:
    scripts/portal/check-portal-render.sh

# Run synthetic journeys in Chromium (--built to repeat the compiled bundle tests)
[group('check')]
[positional-arguments]
test-portal-browser *args:
    scripts/portal/check-portal.sh --browser "$@"

# Exercise the pinned portal (--prepare to cache, --catalogue for ingestion, --offline for bundles, --image to package locally)
[group('workstation')]
[positional-arguments]
build-portal *args:
    scripts/portal/build-portal.sh "$@"

# Relay the tested portal image by its printed content tag for a lab preview
[group('workstation')]
[positional-arguments]
preview-portal tag:
    scripts/portal/preview-portal.sh "$@"

# Restore the public portal with stock, or accept a tested image from preview-portal
[group('server')]
[positional-arguments]
switch-portal *args:
    @scripts/on-server.sh {{ recipe_name() }} "$@"
