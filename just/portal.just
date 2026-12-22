# Type-check the portal and test its available modules with local fixtures
[group('check')]
check-portal:
    scripts/portal/check-portal.sh

# Exercise the portal in a clean headless browser with synthetic data
[group('check')]
test-portal-browser:
    scripts/portal/check-portal.sh --browser
