"""The parser tree (argparse, design D1) and the dispatch to commands."""

import argparse
from collections.abc import Callable
from typing import Any

from osp import version_text
from osp.commands import Invocation, app_create, app_list, app_owner_set, doctor, team_list, team_request, validate

Handler = Callable[[Invocation, Any], int]


def _positive(value: str) -> float:
    try:
        seconds = float(value)
    except ValueError:
        raise argparse.ArgumentTypeError(f"{value!r} is not a number of seconds") from None
    if seconds <= 0:
        raise argparse.ArgumentTypeError("the timeout must be a positive number of seconds")
    return seconds


def _common() -> argparse.ArgumentParser:
    common = argparse.ArgumentParser(add_help=False)
    group = common.add_argument_group("common options")
    group.add_argument("--format", choices=["table", "json"], default="table", help="output format (default: table)")
    group.add_argument("-v", "--verbose", action="count", default=0, help="more logs on stderr: -v info, -vv debug")
    group.add_argument(
        "--platform-dir",
        metavar="DIR",
        help="the oss-platform checkout (default: OSP_PLATFORM_DIR, then the nearest checkout)",
    )
    return common


def _leaf(
    parent: argparse._SubParsersAction[argparse.ArgumentParser],
    name: str,
    summary: str,
    example: str,
    common: argparse.ArgumentParser,
    handler: Handler,
    options: Callable[[argparse.Namespace], Any],
) -> argparse.ArgumentParser:
    parser = parent.add_parser(
        name,
        help=summary,
        description=summary,
        epilog=f"example:\n  {example}",
        formatter_class=argparse.RawDescriptionHelpFormatter,
        parents=[common],
        suggest_on_error=True,
    )
    parser.set_defaults(handler=handler, options=options)
    return parser


def build_parser() -> argparse.ArgumentParser:
    common = _common()
    root = argparse.ArgumentParser(
        prog="osp",
        description="osp: manage teams and register apps on the oss-platform IDP.",
        epilog="example:\n  osp app create orders-api --team payments --dry-run",
        formatter_class=argparse.RawDescriptionHelpFormatter,
        suggest_on_error=True,
    )
    root.add_argument("--version", action="version", version=version_text())
    groups = root.add_subparsers(dest="group", required=True, metavar="{team,app,validate,doctor}")

    team = groups.add_parser("team", help="teams declared in teams/*.yaml", suggest_on_error=True)
    team_commands = team.add_subparsers(dest="command", required=True)
    team_listing = _leaf(
        team_commands,
        "list",
        "List the teams and the names the platform derives from them.",
        "osp team list --format json",
        common,
        team_list.run,
        lambda a: team_list.Options(a.live),
    )
    team_listing.add_argument("--live", action="store_true", help="read reconciliation status from just serve-teams")
    team_create = _leaf(
        team_commands,
        "create",
        "Prepare a new team through the workstation Teams API.",
        'osp team create demo-orbit --display-name "Demo Orbit" --codeowner u-ways --dry-run',
        common,
        team_request.create,
        lambda a: team_request.Create(a.name, a.display_name, a.codeowner, a.dry_run),
    )
    team_create.add_argument("--display-name", required=True, help="team title, 1 to 64 characters")
    team_create.add_argument("--codeowner", action="append", required=True, help="bare GitHub handle (repeatable)")
    team_delete = _leaf(
        team_commands,
        "delete",
        "Request removal of an empty team, bound to the observed revision.",
        "osp team delete demo-orbit --confirm demo-orbit --dry-run",
        common,
        team_request.delete,
        lambda a: team_request.Delete(a.name, a.confirm, a.dry_run),
    )
    team_delete.add_argument("--confirm", required=True, metavar="NAME", help="repeat the exact team name")
    for command in (team_create, team_delete):
        command.add_argument("name", help="team name (2 to 24 lower-case letters, digits and single hyphens)")
        command.add_argument(
            "--dry-run", action="store_true", help="validate and show the diff without changing anything"
        )

    app = groups.add_parser("app", help="app repositories and their registration", suggest_on_error=True)
    app_commands = app.add_subparsers(dest="command", required=True)
    create = _leaf(
        app_commands,
        "create",
        "Create an app from the template, assign its team, register it and deploy it to development.",
        "osp app create orders-api --team payments --description 'Orders API' --dry-run",
        common,
        app_create.run,
        lambda a: app_create.Options(a.name, a.team, a.description, a.visibility, a.dry_run, a.timeout),
    )
    create.add_argument("name", help="the app and repository name (3 to 40 characters)")
    create.add_argument("--team", required=True, help="the owning team (a teams/<team>.yaml)")
    create.add_argument("--description", help="one line, at most 160 characters")
    create.add_argument("--visibility", choices=["public", "private"], default="public", help="repository visibility")
    create.add_argument("--dry-run", action="store_true", help="only read, and print the plan")
    create.add_argument("--timeout", type=_positive, metavar="SECONDS", help="the limit of every wait in the run")

    listing = _leaf(
        app_commands,
        "list",
        "List the apps known to GitHub and OpenChoreo.",
        "osp app list --team payments --format json",
        common,
        app_list.run,
        lambda a: app_list.Options(a.team),
    )
    listing.add_argument("--team", help="only this team's apps")

    owner = app_commands.add_parser("owner", help="app ownership", suggest_on_error=True)
    owner_commands = owner.add_subparsers(dest="action", required=True)
    transfer = _leaf(
        owner_commands,
        "set",
        "Transfer an app to another team: repository records and registration move together.",
        "osp app owner set orders-api --team catalogue --dry-run",
        common,
        app_owner_set.run,
        lambda a: app_owner_set.Options(a.app, a.team, a.dry_run, a.timeout),
    )
    transfer.add_argument("app", help="the app to transfer")
    transfer.add_argument("--team", required=True, help="the new owning team")
    transfer.add_argument("--dry-run", action="store_true", help="only read, and print the plan")
    transfer.add_argument("--timeout", type=_positive, metavar="SECONDS", help="the limit of every wait in the run")

    check = _leaf(
        groups,
        "validate",
        "Check team files and an app's descriptors offline.",
        "osp validate --app-dir ../orders-api",
        common,
        validate.run,
        lambda a: validate.Options(a.app_dir),
    )
    check.add_argument(
        "--app-dir",
        metavar="DIR",
        help="an app repository (default: the working directory when it has catalog-info.yaml)",
    )

    _leaf(
        groups,
        "doctor",
        "Check tools, logins, the tunnel, the API and team access.",
        "osp doctor --format json",
        common,
        doctor.run,
        lambda a: doctor.Options(),
    )
    return root
