## MODIFIED Requirements

### Requirement: Command surface

`osp` SHALL provide exactly these commands: `team list`, `team create`, `team delete`,
`app create`, `app list`, `app owner set`, `validate` and
`doctor`. Every command SHALL accept `--help`, `--format table|json` and `-v/--verbose` (repeatable).

#### Scenario: Every leaf command has help

- **WHEN** `osp <command> --help` runs for each of the eight commands
- **THEN** each prints its usage, options and an example on stdout and exits 0

#### Scenario: Unknown command

- **WHEN** a developer runs `osp app delete orders-api`
- **THEN** stderr names the invalid choice, stdout is empty and the exit code is 2

### Requirement: Fixed JSON documents

Each command's JSON document SHALL have one fixed shape that other tools can rely on: an array of objects for
`app list` and offline `team list`, and an object for the other commands including `team list --live`. Keys SHALL be camelCase and
a key SHALL be present even when its value is `null` or empty.

#### Scenario: App list document

- **WHEN** `osp app list --format json` runs
- **THEN** stdout is an array whose objects have exactly the keys `app`, `team`, `namespace`, `project`,
  `componentType`, `repository`, `registered` (`true`, `false` or `null` when unknown) and `environments` (the
  environments where the app is Ready)

#### Scenario: Doctor document

- **WHEN** `osp doctor --format json` runs
- **THEN** stdout is an object with `checks`, an array of objects with the keys `name`, `status`, `detail` and
  `hint`, and `ok`, a boolean that is `true` exactly when no check has status `fail`

#### Scenario: Validate document

- **WHEN** `osp validate --format json` runs
- **THEN** stdout is an object with `diagnostics` (objects with `severity`, `file`, `line` and `message`) and the
  counts `teams`, `apps`, `errors` and `warnings`

#### Scenario: Run document

- **WHEN** `osp app create` or `osp app owner set` runs with `--format json`, with or without `--dry-run`
- **THEN** stdout is an object with the keys `app`, `team`, `namespace`, `project`, `dryRun`, `steps` (objects with
  `marker`, `action`, `kind`, `target`, `detail` and `result`) and `links`

#### Scenario: Live team list document

- **WHEN** `osp team list --live --format json` succeeds
- **THEN** stdout is the API document with `mode`, `session`, `target`, `revision`, `hash`, `version`,
  `observedAt`, `controller`, `teams` and `operation` (null before the first request)
- **AND** each team has a name, namespace, revision, phase, reason, deletion eligibility, identity
  and observed resources

#### Scenario: Team write document

- **WHEN** a team create or delete succeeds with `--format json`, including a dry run
- **THEN** the document has `name`, `namespace`, `phase`, `reason`, `diff`, `dryRun` and `revision`

### Requirement: GitHub identity is checked first

Before any app change, and in an app dry run, `osp` SHALL confirm that the GitHub token it will use belongs to the owner
account, taking `GH_TOKEN` when set and otherwise the owner account's existing `gh` login, and SHALL stop with exit 1
when it does not.

#### Scenario: Token for another account

- **WHEN** `GH_TOKEN` belongs to the account `someone-else` and `osp app create orders-api --team payments` runs
- **THEN** no GitHub or OpenChoreo change is made, stderr names both logins and suggests unsetting `GH_TOKEN` or
  using `gh auth token --user u-ways`, and the exit code is 1

### Requirement: Team listing

Without `--live`, `osp team list` SHALL print every team in the checkout, sorted by name, with its name, display name, namespace,
project and code owners, using only local files.

#### Scenario: Three teams listed

- **WHEN** the checkout declares the teams `platform`, `payments` and `catalogue`
- **THEN** stdout lists `catalogue`, `payments` and `platform` in that order with the namespaces `team-catalogue`,
  `team-payments` and `team-platform` and their code owners, and the exit code is 0

#### Scenario: Live list is unavailable

- **WHEN** `osp team list --live` cannot reach the workstation Teams API or the source is unavailable
- **THEN** it exits 1 with an actionable hint on stderr and no offline fallback

## ADDED Requirements

### Requirement: Team requests

`osp team create NAME --display-name TITLE --codeowner HANDLE` (repeatable owner) and
`osp team delete NAME --confirm NAME` SHALL use the local Teams API of the selected checkout,
without GitHub or OpenChoreo credentials. Both MUST support `--dry-run`, never prompt and
report the diff, phase and next action. Deletion MUST bind to the observed revision.

#### Scenario: Both clients see the same creation

- **WHEN** a valid empty team is created through `osp` with two code owners
- **THEN** the portal and `osp team list --live` show the same phase and namespace and the
  new file has both bare handles in order

#### Scenario: Confirmed deletion

- **WHEN** a user omits confirmation or supplies a different team name
- **THEN** the CLI rejects the request without issuing a delete

#### Scenario: Preview and rejection

- **WHEN** a user previews a valid create or delete
- **THEN** only the proposed change is shown and a blocked operation exits non-zero with a hint
