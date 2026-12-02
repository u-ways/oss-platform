#!/usr/bin/env python3
"""Entry point of the capstone proof (OpenSpec change add-capstone-demo). Standard library only.

Usage: python3 scripts/capstone-demo/capstone.py <command> [args…]   (from the recipes)
Commands:
  verify [layer…]                 every verify layer (or those named): table, rubric, RESULT, report
  verify-layers [layer…]          server side of verify: run the layers, print rows between markers
  checks <layer>                  the checks of the capstone, golden-path, evidence or docs layer
  golden-path --confirm=… --relay=…
  policy-data <image> <sha>       record the release's scan and coverage data (record-policy-data)
  verify-image-admission <image> <sha>
  import-image <ref>
  drill                           the canary drill on the demo app (drill-capstone)
  demo [step]                     one narrated demo step (run-demo)
  demo-step <step>                the cluster side of a demo step (run-demo-step)
  prepare-demo                    reset to the demo's start state and check the UIs
  prove --rebuild=… --confirm=…   every proof phase into one report (prove-capstone)
  record-evidence                 the sanitised snapshot under docs/evidence/
  render                          regenerate the capstone map in docs/capstone.md
  stamp                           write docs/masterplan.drawio.sha256 (export-diagrams)
  check                           the offline consistency checks of check-capstone
Exit codes: 0 success; 1 a check or stage failed; 2 usage or configuration error; 130 interrupted.
"""

from __future__ import annotations

import sys
import time
from collections.abc import Callable, Sequence

import caplib
from caplib import UsageError, log


def cmd_verify(args: Sequence[str]) -> int:
    import catalogue
    import registry
    import report
    import runner

    reg = registry.load()
    layers = reg.select(list(args))
    cat = catalogue.load()
    here = caplib.run_here()
    host = "server" if here else "workstation"
    started = caplib.utcnow()
    start = time.monotonic()
    runner.sigterm_as_interrupt()
    rows: list[caplib.Row] = []
    runs: list[runner.LayerRun] = []
    footer: list[str] = []
    log_dir = caplib.EVIDENCE_DIR / f"{caplib.stamp(started)}-verify-logs"
    interrupted = False
    try:
        if here:
            local = []
            for layer in layers:
                if layer.host == "workstation":
                    rows.extend(runner.skipped_rows(layer, "workstation only"))
                else:
                    local.append(layer)
            got, got_runs = runner.run_layers(local, reg, True, log_dir, host)
            rows.extend(got)
            runs.extend(got_runs)
            if any(layer.host == "workstation" for layer in layers):
                footer.append("partial run: workstation-only layers were skipped; run just verify on the workstation for every layer")
        else:
            local = [layer for layer in layers if layer.host in ("workstation", "any")]
            remote = [layer for layer in layers if layer.host == "server"]
            got, got_runs = runner.run_layers(local, reg, False, log_dir, host)
            rows.extend(got)
            runs.extend(got_runs)
            if remote:
                got, got_runs = runner.run_hop(remote, reg)
                rows.extend(got)
                runs.extend(got_runs)
            rows = runner.merge_residue(rows)
    except runner.Interrupted as exc:
        interrupted = True
        log(f"interrupted during {exc}; its residue was swept")
    seconds = time.monotonic() - start
    lines = catalogue.rubric(cat, reg, rows)
    text = report.render(rows, lines, len(layers), seconds, footer)
    directory = report.write(
        "verify",
        text,
        rows,
        lines,
        {"started": caplib.iso(started), "seconds": round(seconds, 1), "commit": caplib.git_commit(), "host": host,
         "partial": bool(footer) or interrupted, "selected": [layer.id for layer in layers],
         "layers": [r.to_json() for r in runs]},
    )
    print(text)
    print(f"report: {caplib.rel(directory / 'report.md')}")
    if interrupted:
        return 130
    return 1 if any(r.status == "fail" for r in rows) else 0


def cmd_verify_layers(args: Sequence[str]) -> int:
    import registry
    import runner

    reg = registry.load()
    for layer_id in args:
        if layer_id not in reg.ids:
            raise UsageError(f"unknown layer {layer_id}; valid ids: {', '.join(reg.ids)}")
    return runner.server_side(list(args), reg)


def cmd_checks(args: Sequence[str]) -> int:
    import checks

    if len(args) != 1:
        raise UsageError("usage: checks <capstone|golden-path|evidence|docs>")
    return checks.main(args[0])


def cmd_golden_path(args: Sequence[str]) -> int:
    import golden_path

    return golden_path.main(args)


def cmd_policy_data(args: Sequence[str]) -> int:
    import policy_data

    return policy_data.main(args)


def cmd_admission(args: Sequence[str]) -> int:
    import policy_data

    return policy_data.admission_main(args)


def cmd_import_image(args: Sequence[str]) -> int:
    import golden_path

    return golden_path.import_main(args)


def cmd_drill(args: Sequence[str]) -> int:
    import canary_drill

    return canary_drill.main(args)


def cmd_demo(args: Sequence[str]) -> int:
    import demo

    return demo.main(args)


def cmd_demo_step(args: Sequence[str]) -> int:
    import demo

    return demo.step_main(args)


def cmd_prepare_demo(args: Sequence[str]) -> int:
    import demo

    return demo.prepare_main(args)


def cmd_prove(args: Sequence[str]) -> int:
    import prove

    return prove.main(args)


def cmd_record_evidence(args: Sequence[str]) -> int:
    import prove

    return prove.record_main(args)


def cmd_render(args: Sequence[str]) -> int:
    import docs_checks

    return docs_checks.render_main(args)


def cmd_stamp(args: Sequence[str]) -> int:
    import docs_checks

    return docs_checks.stamp_main(args)


def cmd_check(args: Sequence[str]) -> int:
    import docs_checks

    return docs_checks.check_main(args)


COMMANDS: dict[str, Callable[[Sequence[str]], int]] = {
    "verify": cmd_verify,
    "verify-layers": cmd_verify_layers,
    "checks": cmd_checks,
    "golden-path": cmd_golden_path,
    "policy-data": cmd_policy_data,
    "verify-image-admission": cmd_admission,
    "import-image": cmd_import_image,
    "drill": cmd_drill,
    "demo": cmd_demo,
    "demo-step": cmd_demo_step,
    "prepare-demo": cmd_prepare_demo,
    "prove": cmd_prove,
    "record-evidence": cmd_record_evidence,
    "render": cmd_render,
    "stamp": cmd_stamp,
    "check": cmd_check,
}


def main(argv: Sequence[str]) -> int:
    if not argv or argv[0] not in COMMANDS:
        print(__doc__, file=sys.stderr)
        return 2
    try:
        return COMMANDS[argv[0]](argv[1:])
    except UsageError as exc:
        print(f"error: {exc}", file=sys.stderr)
        return 2
    except KeyboardInterrupt:
        print("interrupted", file=sys.stderr)
        return 130


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
