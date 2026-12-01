# Releasing

Releases are cut from `main` with a draft-then-publish flow. The release notes are the
changelog: there is no CHANGELOG file.

## The version rule

Versions are `vMAJOR.MINOR.PATCH`. The major lives in [`.project-version`](../.project-version);
`0` means "under construction". `scripts/next-version.sh` reads it and the existing tags:

- with no `v<major>.*.*` tag, the next version is `v0.1.0` for major 0 and `v<major>.0.0`
  otherwise;
- otherwise the minor of the highest such tag goes up by one and the patch resets to 0.

Each merged OpenSpec change is a feature, hence a minor bump. A tag whose major is higher
than `.project-version` stops the computation with an error.

## What happens on every push to main

The `Draft release` workflow ([`draft-release.yml`](../.github/workflows/draft-release.yml))
runs `just draft-release`, which:

1. computes the next version;
2. deletes every existing draft release;
3. creates one draft for the next version, targeting the pushed commit, with notes that
   GitHub generates from the merged pull requests. [`release.yml`](../.github/release.yml)
   groups them into "⬆️ Dependency updates" (label `dependencies`) and "🔧 Changes".

So there is always exactly one draft, and it always describes `main`.

## Publishing a release

A maintainer, with a `gh` login that may publish releases, runs:

```bash
just publish-release   # publishes the one draft as the latest release
```

The recipe refuses unless exactly one draft exists. Publishing makes GitHub create the
`vX.Y.Z` tag on the draft's target commit.

## Published releases are immutable

The repository has GitHub's immutable releases switched on (`.github/repository.json`), and
the `Managed: release tags` ruleset blocks updating or deleting `v*` tags. Once published, a
release's tag and assets cannot change for anyone, administrators included. Publishing
therefore cannot be undone; a mistake is fixed by the next release. Drafts stay editable.

## A patch release

To publish a fix as a patch rather than a minor, edit the draft's tag before publishing,
and publish before the next merge (which would redraft the minor):

```bash
gh release edit v0.4.0 --tag v0.3.1 --title v0.3.1   # the current draft, renamed
just publish-release
```

## A new major

Moving to a new major is a release decision:

1. Record it in an ADR (see [the decision records](adr/README.md)).
2. Change `.project-version` in the same pull request. After it merges, the draft becomes
   `v<major>.0.0`.
