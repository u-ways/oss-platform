# ADR 003: Use just as the only command surface

| Status | Date | Owner | Deciders | Ticket |
| --- | --- | --- | --- | --- |
| Accepted | 2026-12-01 | u-ways | u-ways | none |

## Problem statement

The platform is operated from three places: a contributor's workstation, a headless server
that runs the cluster and is reachable only over ssh, and CI. Agents run most of the work.
Without one command surface, each place grows its own scripts and flags, documentation
drifts from what CI really runs, and nobody can list what the repository can do.

## Decision

- One root `justfile` is the only command surface, on the workstation, on the server and
  in CI. Capability recipes live in `just/<capability>.just`, brought in with `import`, so
  every recipe keeps a flat `[verb]-[noun]` name; modules (`mod`) are not used.
- Recipes are grouped by where they run. A recipe in the `server` group is delegated: on a
  workstation it syncs the working tree to the server with rsync (honouring every ignore
  rule) and runs the same recipe there over ssh, through bash, under a lock that lets one
  server recipe run at a time. On the server, or with `OSS_PLATFORM_SERVER=local`, it runs
  in place.
- Tools are pinned in `versions.env` and checksum-verified. `just install-tools` installs
  the tools that checks and CI need, with links in the checkout only; `just setup-server`
  installs the server's tools on the server, with links in its `~/.local/bin` that never
  replace a file the installer did not create. Keeping the two apart leaves the
  workstation's own `~/.local/bin` untouched.

## Reasons for just

just recipes are shell, listed with their descriptions by `just`, and support groups,
imports, positional arguments and a `recipe_name()` function (from 1.53.0) that lets every
server recipe share one delegation line
([just manual at 1.59.0](https://github.com/casey/just/blob/1.59.0/README.md)). just is
licensed CC0-1.0 ([licence](https://github.com/casey/just/blob/1.59.0/LICENSE)) and ships
one static binary per platform, which the installer pins by checksum.

| Alternative | Reason not chosen |
| --- | --- |
| [GNU Make](https://www.gnu.org/software/make/manual/make.html) | Tab-sensitive, `.PHONY` boilerplate, awkward argument passing, and no built-in listing of targets with descriptions. |
| [Task](https://github.com/go-task/task) (MIT) | Recipes are YAML, which is harder to read and review for shell-heavy work. |
| Bare scripts | No discoverable list of operations and nothing to enforce names. |
| A remote Docker context or a tunnelled kubeconfig instead of delegation | Puts cluster credentials and tool versions on the workstation, and long helm and k3d runs would depend on the link staying up. |

## Consequences

**Positive:**

- `just` lists everything the repository can do, and CI runs the same recipes as people.
- Server recipes behave the same from any workstation, and never carry workstation
  secrets: only the remote directory, the recipe name and its arguments travel.
- `just check-lint` enforces names, descriptions, groups and the server recipe shape.

**Negative:**

- Contributors need just 1.53 or later on their workstation.
- A long server recipe makes the next one wait, for up to 15 minutes.

**Neutral:**

- The server's working copy is disposable: every sync replaces it, and state lives in the
  cluster.

## Related documents

- [ADR 002: Adopt spec-driven development with OpenSpec](002-adopt-spec-driven-development-with-openspec.md)
- The `bootstrap-repository` OpenSpec change (design D2 to D6)
