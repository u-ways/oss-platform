# Production releases

Git describes production (design D8 of the OpenSpec change `add-progressive-delivery`): each
component that runs in production has a folder here, and the folder decides which release it
runs. Promote and abort stay imperative, because they act on a running canary, not on desired
state; see [`docs/progressive-delivery.md`](../docs/progressive-delivery.md).

## Layout

```text
releases/<openchoreo-namespace>/<component>/
  production.yaml          ReleaseBinding <component>-production; spec.releaseName is the release line
  <release>.yaml           a cleaned snapshot of each recorded ComponentRelease
```

`production.yaml` sets the environment, the owner, `releaseName` and
`componentTypeEnvironmentConfigs: {replicas: 4}` (the `rollout-service` type refuses fewer in
production, so each 25% step moves a whole pod).

## The release line

Record a release from the workstation, which holds the git checkout:

```sh
just list-releases <component> [namespace]
just release-canary <component> <release> [namespace]
```

`release-canary` refuses to run where the platform lives (a record written there is overwritten
by the next sync). It exports the release, failing before any file is touched when the release does
not exist, writes the snapshot, sets `spec.releaseName`, applies the record, and prints the
`git add` and `git commit` lines. When the release differs from the one running, OpenChoreo
re-renders production and the Rollout starts a canary that pauses at 25%. Commit the two files;
when the apply fails, it prints the commands that undo them instead.

## Why snapshots

A ComponentRelease is an immutable snapshot of the component's type, traits, parameters and
workload, and anyone allowed to may create one with the same name and content. Keeping the
snapshot next to the release line means a rebuilt cluster gets back exactly the release that ran,
even when the component's workload or the type have changed since. The snapshots are written by
`release-canary` as the cluster returns them, so yamllint leaves them alone.

## Owner checks

`just apply-release <component> [namespace]` and `just apply-releases` first check that the
Component exists, that its Project exists, that the Project has a production
ProjectReleaseBinding and that its production cell namespace exists. `apply-release` fails naming
the first missing one before applying anything; `apply-releases` skips that record with a `WARN`
line, applies the others (each snapshot before its binding) and fails only on a real apply error.
A rebuild therefore restores production once the components are registered, and never leaves an
orphan binding. Every apply is server-side with the field manager `oss-platform`, so re-applying a
record also removes fields that manager added since, such as the canary drill's overrides.

## Rolling back

- **A canary in flight:** `just abort-rollout <component>` sends every pod back to the stable
  release at once.
- **Durably:** record the previous release again with `just release-canary <component>
  <previous release>` and commit it. When the Rollout was aborted, its template then matches the
  stable ReplicaSet again and it returns to Healthy without a new canary.
