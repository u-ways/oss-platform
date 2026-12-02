"""Entry point: main(argv, deps) maps every outcome to an exit code (0 success, 1 failure, 2 usage)."""

import contextlib
import logging
import sys
from collections.abc import Sequence

from osp import logs
from osp.cli import build_parser
from osp.commands import Invocation
from osp.deps import Deps
from osp.errors import OspError, UsageError
from osp.logs import Masker, event


def main(argv: Sequence[str] | None = None, deps: Deps | None = None) -> int:
    deps = deps or Deps.system()
    parser = build_parser()
    try:
        with contextlib.redirect_stdout(deps.stdout), contextlib.redirect_stderr(deps.stderr):
            args = parser.parse_args(list(argv) if argv is not None else sys.argv[1:])
    except SystemExit as exit_:
        return exit_.code if isinstance(exit_.code, int) else 2
    masker = Masker()
    for name in ("GH_TOKEN", "GITHUB_TOKEN", "OSP_OPENCHOREO_TOKEN"):
        masker.add(deps.env.get(name))
    log = logs.configure(deps.stderr, verbosity=args.verbose, env=deps.env, is_tty=deps.stderr_tty, masker=masker)
    inv = Invocation(deps=deps, log=log, masker=masker, fmt=args.format, platform_dir=args.platform_dir)
    try:
        return int(args.handler(inv, args.options(args)))
    except UsageError as exc:
        event(log, logging.ERROR, "osp.failed", str(exc), step="arguments")
        return 2
    except OspError as exc:
        event(log, logging.ERROR, "osp.failed", exc.message, step=exc.step or "osp", hint=exc.hint)
        return 1
    except KeyboardInterrupt:
        event(log, logging.ERROR, "osp.failed", "interrupted", step="osp", hint="re-running the same command resumes")
        return 130
    except Exception as exc:
        log.error(
            f"unexpected error: {exc.__class__.__name__}: {exc}",
            exc_info=args.verbose >= 2,
            extra={
                "event": "osp.failed",
                "fields": {"step": "osp", "hint": "re-run with -vv and report the traceback"},
            },
        )
        return 1


if __name__ == "__main__":
    sys.exit(main())
