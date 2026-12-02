# Production releases

Git describes production (design D8 of the OpenSpec change `add-progressive-delivery`): each
component that runs in production has a folder here, and the folder decides which release it
runs. Promote and abort stay imperative, because they act on a running canary, not on desired
state; see [`docs/progressive-delivery.md`](../docs/progressive-delivery.md).

## Layout

```text
releases/<openchoreo-namespace>/<component>/
  production.yaml          ReleaseBinding <component>-production; spec.releaseName is the release line
  <release>.yaml           a cleaned snapshot of a recorded ComponentRelease
```

Each file holds exactly one object. `production.yaml` is the ReleaseBinding
`<component>-production` in the folder's namespace, for environment `production` and owned by the
folder's component; each snapshot is the ComponentRelease named after its file, in that namespace
and owned by that component. `just apply-release`, `just apply-releases` and, offline, `just check`
(`check-progressive-delivery releases`) refuse anything else, so a record cannot carry an extra
object or point outside its folder.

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

**Snapshots are public.** They are committed to this public repository with every plain
environment value of the workload in them. Credentials belong in secret references (`valueFrom`),
never in plain variables: `release-canary` refuses, before writing anything, a release whose plain
variable names look like credentials (`DB_PASSWORD`, `API_KEY`, `GITHUB_TOKEN`, ...), and names
them. Only when a person has checked that such a name holds no credential, list it in
`RELEASE_CANARY_ALLOW_ENV`.

A snapshot stays only while its release can still be admitted to production, that is while the
guardrails hold scan and coverage data for its image; git history keeps the older ones.

## Owner checks

`just apply-release <component> [namespace]` and `just apply-releases` first check the record
itself (see [Layout](#layout)), then that the Component exists, that its Project exists, that the Project has a production
ProjectReleaseBinding and that its production cell namespace exists. `apply-release` fails naming
the first missing one before applying anything; `apply-releases` skips that record with a `WARN`
line, applies the others (each snapshot before its binding) and fails only on a real apply error.
A rebuild therefore restores production once the components are registered, and never leaves an
orphan binding. Every apply is server-side with the field manager `oss-platform`, so re-applying a
record also removes fields that manager added since, such as the canary drill's overrides.

## Rolling back

- **A canary in flight:** `just abort-rollout <component>` sends every pod back to the stable
  release at once.
- **Durably, to a release the cluster still has:** record the previous release again with
  `just release-canary <component> <previous release>` and commit it. When the Rollout was
  aborted, its template then matches the stable ReplicaSet again and it returns to Healthy
  without a new canary.
- **Durably, to a release that exists only in git** (a rebuilt cluster, where `release-canary`
  cannot export it): restore its snapshot from git history if it is no longer in the folder
  (`git restore --source=<commit> -- releases/<namespace>/<component>/<release>.yaml`), set
  `spec.releaseName` in `production.yaml` to it, commit both, and run
  `just apply-release <component> [namespace]`, which applies the snapshot before the binding.
  The release must still pass the guardrails: its image needs scan and coverage data.
