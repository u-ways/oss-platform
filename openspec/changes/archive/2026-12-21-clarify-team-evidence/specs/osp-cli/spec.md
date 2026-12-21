## ADDED Requirements

### Requirement: Team publication guidance

When `osp doctor` or app registration suggests publishing team files, the hint SHALL
direct the user to check status and have the operator inspect the plan and publish
only from updated `main` after review and merge. The CLI MUST NOT publish for them.

#### Scenario: A local team has no namespace yet

- **WHEN** a developer runs `osp doctor` or tries to register an app for a team
  that exists locally but has yet to be published
- **THEN** the publication hint names `just show-team-status`, review and merge,
  `just plan-teams` and `just apply-teams` from updated `main`
- **AND** a caller who needs fresh access is told to wait for membership reconciliation
  and refresh the token, accounting for `OSP_OPENCHOREO_TOKEN` taking precedence

#### Scenario: A project has the wrong type

- **WHEN** the team's project exists with a type other than `team-project`
- **THEN** registration directs the caller to the operator's `project-type-mismatch`
  guidance and does not suggest republishing the team
