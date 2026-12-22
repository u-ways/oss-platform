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

# Exercise both pinned bundles (--prepare to cache inputs, --offline to require the cache, --image to package locally)
[group('workstation')]
[positional-arguments]
build-portal *args:
    scripts/portal/build-portal.sh "$@"
