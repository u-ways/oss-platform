# Type-check the portal and test its available modules with local fixtures
[group('check')]
check-portal:
    scripts/portal/check-portal.sh

# Exercise the portal in a clean headless browser with synthetic data
[group('check')]
test-portal-browser:
    scripts/portal/check-portal.sh --browser

# Build and exercise the pinned frontend (--prepare to cache inputs, --offline to require the cache)
[group('workstation')]
[positional-arguments]
build-portal *args:
    scripts/portal/build-portal.sh "$@"
