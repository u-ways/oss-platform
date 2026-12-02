"""kube.py, the drill's only process launcher (task 9.2): the context on every argv, and a foreign
KUBECONFIG refused before anything runs."""

import subprocess
import unittest

from pdtest import SCRIPTS  # noqa: F401  (puts scripts/progressive-delivery on sys.path)
import kube

ENV = {"HOME": "/home/op", "XDG_STATE_HOME": "/home/op/.local/state",
       "KUBECONFIG": "/home/op/.local/state/oss-platform/kubeconfig"}


class Recorder:
    def __init__(self, returncode=0, stdout="{}"):
        self.calls, self.returncode, self.stdout = [], returncode, stdout

    def __call__(self, argv, **kwargs):
        self.calls.append((argv, kwargs))
        return subprocess.CompletedProcess(argv, self.returncode, self.stdout, "boom" if self.returncode else "")


class KubeTest(unittest.TestCase):
    def test_every_cluster_argv_carries_the_context(self):
        rec = Recorder()
        k = kube.Kube(env=ENV, runner=rec)
        k.kubectl("get", "pods")
        k.plugin("promote", "r")
        k.json("get", "rollout", "r")
        k.apply({"kind": "ReleaseBinding"})
        k.apply({"kind": "Deployment"}, dry_run=True)
        self.assertEqual(len(rec.calls), 5)
        for argv, kwargs in rec.calls:
            self.assertIn(argv[0], ("kubectl", "kubectl-argo-rollouts"))
            self.assertEqual(argv[1:3], ["--context", "k3d-oss-platform"])
            self.assertEqual(kwargs["env"]["KUBECONFIG"], ENV["KUBECONFIG"])
        self.assertIn("--field-manager=oss-platform", rec.calls[3][0])
        self.assertIn("--dry-run=server", rec.calls[4][0])

    def test_foreign_kubeconfig_is_refused_before_any_call(self):
        rec = Recorder()
        for kubeconfig in ("/home/op/.kube/config", "", "/tmp/other/oss-platform/kubeconfig"):
            env = dict(ENV, KUBECONFIG=kubeconfig)
            with self.assertRaises(kube.ForeignKubeconfig) as ctx:
                kube.Kube(env=env, runner=rec)
            self.assertNotEqual(ctx.exception.code, 0)
        self.assertEqual(rec.calls, [])

    def test_default_state_dir(self):
        env = {"HOME": "/home/op", "KUBECONFIG": "/home/op/.local/state/oss-platform/kubeconfig"}
        kube.Kube(env=env, runner=Recorder())

    def test_failures_raise_with_the_output(self):
        k = kube.Kube(env=ENV, runner=Recorder(returncode=1))
        with self.assertRaises(kube.KubeError) as ctx:
            k.kubectl("get", "nothing")
        self.assertIn("boom", str(ctx.exception))
        self.assertEqual(k.kubectl("get", "nothing", check=False).returncode, 1)

    def test_tool_refuses_cluster_tools(self):
        k = kube.Kube(env=ENV, runner=Recorder())
        with self.assertRaises(ValueError):
            k.tool("kubectl", "get", "pods")
        with self.assertRaises(ValueError):
            k.tool("/usr/bin/kubectl-argo-rollouts", "version")
        with self.assertRaises(ValueError):
            k.argv("helm", "list")
        k.tool("yq", "--version")


if __name__ == "__main__":
    unittest.main()
