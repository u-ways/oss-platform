"""The only process launcher of the canary drill (design D12 of add-progressive-delivery).

Every kubectl and kubectl-argo-rollouts call goes through Kube, which refuses to start unless
KUBECONFIG is the foundation's dedicated file and adds ``--context k3d-oss-platform`` to every
call, so the drill can never act on another cluster. Other tools (yq, the PromQL runner) are
started through ``Kube.tool`` with the same environment. Standard library only.
"""

import json
import os
import pathlib
import subprocess

CONTEXT = "k3d-oss-platform"
KUBECTL = "kubectl"
PLUGIN = "kubectl-argo-rollouts"


class ForeignKubeconfig(SystemExit):
    """Raised before any cluster call when KUBECONFIG is not the dedicated file."""


def dedicated_kubeconfig(env):
    state = env.get("XDG_STATE_HOME") or str(pathlib.Path(env.get("HOME", "~")).expanduser() / ".local" / "state")
    return str(pathlib.Path(state) / "oss-platform" / "kubeconfig")


class KubeError(RuntimeError):
    def __init__(self, argv, returncode, output):
        super().__init__(f"{' '.join(argv[:6])}{' …' if len(argv) > 6 else ''} exited {returncode}: {output.strip()[:400]}")
        self.returncode = returncode
        self.output = output


class Kube:
    def __init__(self, env=None, runner=subprocess.run):
        self.env = dict(os.environ if env is None else env)
        want = dedicated_kubeconfig(self.env)
        got = self.env.get("KUBECONFIG", "")
        if got != want:
            raise ForeignKubeconfig(
                f"error: KUBECONFIG is '{got}', not the platform's dedicated {want}; "
                "run the drill through `just drill-canary`")
        self.runner = runner

    def argv(self, tool, *args):
        """The argv of a kubectl or plugin call, always with the platform's context first."""
        if tool not in (KUBECTL, PLUGIN):
            raise ValueError(f"not a cluster tool: {tool}")
        return [tool, "--context", CONTEXT, *[str(a) for a in args]]

    def _run(self, argv, stdin=None, check=True, timeout=None):
        result = self.runner(argv, input=stdin, capture_output=True, text=True, env=self.env, timeout=timeout)
        if check and result.returncode != 0:
            raise KubeError(argv, result.returncode, (result.stderr or "") + (result.stdout or ""))
        return result

    def kubectl(self, *args, stdin=None, check=True, timeout=120):
        return self._run(self.argv(KUBECTL, *args), stdin=stdin, check=check, timeout=timeout)

    def plugin(self, *args, check=True, timeout=120):
        return self._run(self.argv(PLUGIN, *args), check=check, timeout=timeout)

    def json(self, *args):
        return json.loads(self.kubectl(*args, "-o", "json").stdout)

    def apply(self, obj, field_manager="oss-platform", dry_run=False):
        args = ["apply", "--server-side", f"--field-manager={field_manager}", "-f", "-"]
        if dry_run:
            args.insert(1, "--dry-run=server")
        return self.kubectl(*args, stdin=json.dumps(obj), check=not dry_run)

    def tool(self, *argv, stdin=None, check=True, timeout=300):
        """Start a non-cluster tool (yq, a repository script) with the drill's environment."""
        if argv and pathlib.Path(argv[0]).name in (KUBECTL, PLUGIN):
            raise ValueError("cluster tools go through kubectl() and plugin()")
        return self._run([str(a) for a in argv], stdin=stdin, check=check, timeout=timeout)

    def yaml(self, path):
        """Every document of a YAML file, as Python objects (through yq)."""
        out = self.tool("yq", "-o=json", "-I=0", ".", str(path)).stdout
        return [json.loads(line) for line in out.splitlines() if line.strip() not in ("", "null")]
