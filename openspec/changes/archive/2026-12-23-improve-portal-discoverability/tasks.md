## 1. Share one portal

- [x] 1.1 Define the module contract, scoped fixture host and test recipe. Cover both
  missing modules and independent registration in the harness. Run `just check`.
- [x] 1.2 Integrate the pinned frontend and shell with caller-scoped reads, routes and
  links. Test account switches, delayed replies, denied reads, back navigation and
  fallback to the existing entity pages. Run `just check`.

## 2. Help developers find and start work

- [x] 2.1 Build Home with recent deployments, shortcuts and removable preferences.
  Test a first visit, reload, clearing history and loss of access. Run `just check`.
- [x] 2.2 Add Teams and the Group overview. Test an owner link from the Payments API,
  deduplication, empty and denied teams, access guidance and the paired companion
  alongside its existing Support link. Run `just check`.
- [x] 2.3 Add the guided preview and scoped CLI actions. Test naming parity, rejected
  input, clipboard failure and the absence of command execution. Run `just check`.

## 3. Verify the complete journey

- [x] 3.1 Exercise compact layouts and recovery states in browser tests across both
  themes and widths with keyboard navigation. Verify optional module links and the
  complete Home to team to service to diagnostics journey. Run `just check`.
- [x] 3.2 Document usage, packaging and rollback in `docs/portal.md`. Test the build
  and rendered configuration for the enhanced and stock portal, including sign-in,
  existing routes, catalogue locations and disabled workflows. Run `just check`.
- [x] 3.3 Add an explicit lab preview and stock restore through delegated recipes.
  Test image checks, concurrency, automatic recovery and scope. Run `just check`.
