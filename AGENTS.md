# Rules for agents and contributors

This file holds rules only. Current state lives in the files linked below and is never
copied here.

## Where the truth lives

- **Behaviour:** the specs in [`openspec/specs/`](openspec/specs/); changes in flight in
  [`openspec/changes/`](openspec/changes/).
- **Decisions:** [`docs/adr/README.md`](docs/adr/README.md). An ADR wins over any other
  document.
- **The big picture:** [`docs/masterplan.drawio`](docs/masterplan.drawio).
- **Commands:** the [`justfile`](justfile) and `just/*.just`; `just` lists them.
- **Versions:** [`versions.env`](versions.env).
- **Capstone coverage:** [`docs/capstone.md`](docs/capstone.md).
- **GitHub settings:** [`.github/rulesets/`](.github/rulesets/) and
  [`.github/repository.json`](.github/repository.json).

## Binding rules

- **just is the only command surface.** CI, docs and checks call recipes. A repeatable
  operation becomes a recipe whose logic lives in `scripts/` with a bats test; hand-run
  authoring tools (git, gh, openspec, draw.io) are fine.
- **Server recipes run on the server, through delegation.** Never copy credentials or
  `.env` to the server. Change the cluster only through recipes; read-only inspection is
  fine.
- **Specs first.** Every change to platform behaviour is an OpenSpec change validated
  with `--strict`, implemented task by task, and archived in the pull request that
  implements it.
- **Every task ends with `just check` green.**
- **Every pin lives in `versions.env`**, apart from the exceptions its header names. No
  `latest`, no floating tags.
- **Secrets** are generated per cluster into Kubernetes Secrets. They are never committed,
  never printed in logs, and no default password is left in place.
- **Commits and branches.** Conventional Commits (`type(scope): summary`, lower case,
  present tense; types feat, fix, docs, refactor, test, build, ci and chore; `!` for a
  breaking change), and every commit signed. Branches are named
  `<type>/<short-kebab-summary>` with one of those types. Pull requests use the template.
- **Merge only with `just merge-pr <number>`.** Never use `gh pr merge` directly, never
  `--admin`, never the REST or GraphQL merge calls, and never bypass a ruleset.
- **Independence.** This is personal open-source work. Never name or hint at an employer
  or client, and never copy from private repositories, internal tools, tickets or URLs;
  express conventions as this project's own.
- **Open source only.** Depend only on open-source tools and on services that are free for
  public repositories.
- **No tool attribution.** No AI or assistant co-author trailers, no "generated with"
  lines, and no assistant named as an author in commits, pull requests, code or docs.
- **Writing.** British English, plain direct prose, sentence-case headings. Emoji only in
  the pull request template and the release-note categories.

## Finding your way

- Capability recipes live in `just/<capability>.just`, each imported by one line of the
  root `justfile`. Recipe names stay flat: `[verb]-[noun]`.
- A recipe's logic lives in `scripts/<capability>/<recipe>.sh`, tested by
  `tests/<capability>/<recipe>.bats`. Logic too big for shell may be Python (standard library
  only, run with the system `python3`) beside it in `scripts/<capability>/`, tested by unittest
  modules `tests/<capability>/test_*.py`; `just check-lint python` lints it with ruff.
- Groups say where a recipe runs: `server` recipes run on the server (delegated from a
  workstation), `github` and `release` need a GitHub login, `docs` needs the workstation,
  `tools` and `check` run anywhere, `info` recipes print repository facts and run anywhere
  (read-only, apart from `show-ports --update-docs`, which regenerates the ports table in
  `docs/access.md`), and `workstation` recipes run only on the workstation and refuse to run
  where the platform lives.
- Shared shell helpers live in `scripts/lib/`; extend them rather than redefining them.
- The pinned Python tools that the checks use (yamllint, check-jsonschema, ruff and ruff's
  rules, and mypy with its strict configuration) live in the uv project `tools/`.
- The developer CLI `osp` is its own uv project in `cli/` (Python 3.14, its own ruff and mypy
  rules in `cli/pyproject.toml`), checked by `just check-cli`; `just check-lint python` leaves it
  out. Agents may run the verbs that change nothing: `osp --help`, `osp validate`, `osp doctor`,
  `osp team list` (including `--live`), `osp app list` and any command with `--dry-run`.
  Run `osp app create`, `osp app owner set`, `osp team create` and `osp team delete` without
  `--dry-run` only when asked. A live team rehearsal also needs explicit permission for
  the lab target (guide in [`docs/osp-cli.md`](docs/osp-cli.md)).
