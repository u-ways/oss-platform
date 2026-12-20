"""`osp team list`: the teams declared as code, with the names the platform derives from them."""

import logging
from dataclasses import dataclass

from osp import output, teams
from osp.commands import Invocation, team_request
from osp.logs import event


@dataclass(frozen=True)
class Options:
    live: bool = False


def run(inv: Invocation, options: Options) -> int:
    if options.live:
        return team_request.list_live(inv)
    known = inv.teams()
    event(inv.log, logging.INFO, "team.list.read", f"read {len(known)} team(s)", checkout=str(inv.checkout()))
    if inv.fmt == "json":
        inv.write(
            output.to_json(
                [
                    {
                        "name": t.name,
                        "displayName": t.display_name,
                        "namespace": teams.namespace(t.name),
                        "project": teams.project(t.name),
                        "codeowners": teams.codeowner_handles(t),
                    }
                    for t in known
                ]
            )
        )
        return 0
    rows = [
        [t.name, t.display_name, teams.namespace(t.name), teams.project(t.name), " ".join(teams.codeowner_handles(t))]
        for t in known
    ]
    inv.write(output.table(["NAME", "DISPLAY NAME", "NAMESPACE", "PROJECT", "CODEOWNERS"], rows))
    return 0
