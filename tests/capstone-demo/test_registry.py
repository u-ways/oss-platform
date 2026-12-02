"""verify/layers.toml: the committed registry is valid, and every malformed one exits 2 (task 2.3)."""

from __future__ import annotations

import copy
import pathlib
import tempfile
import unittest
from typing import Any

import caphelp  # noqa: F401  (puts scripts/capstone-demo on sys.path)
import caplib
import registry

LAYER: dict[str, Any] = {
    "id": "alpha",
    "title": "Alpha",
    "mode": "verify",
    "host": "server",
    "command": ["just", "verify-alpha"],
    "kind": "rows",
    "checks": ["one", "two"],
    "may_skip": ["two"],
    "residue": ["namespace:alpha-test"],
    "platform": True,
    "timeout": 60,
}


def with_layer(**changes: Any) -> dict[str, Any]:
    layer = copy.deepcopy(LAYER) | changes
    return {"layer": [layer]}


class RegistryTest(unittest.TestCase):
    def test_committed_registry_is_valid_and_ordered(self) -> None:
        reg = registry.load()
        self.assertEqual(reg.ids[0], "platform-foundation")
        self.assertIn("capstone", reg.ids)
        self.assertEqual([layer.id for layer in reg.select([], "proof")], ["golden-path-run", "team-lifecycle", "drill"])
        guardrails = reg.get("policy-guardrails")
        self.assertIn("--require-rollouts", guardrails.command)
        self.assertIn("policy-guardrails.deny-root-container-rollout", reg.all_checks())

    def test_valid_registry(self) -> None:
        reg = registry.parse(with_layer())
        layer = reg.get("alpha")
        self.assertEqual(layer.declared, ("alpha.one", "alpha.two"))
        self.assertEqual(str(layer.residue[0]), "namespace:alpha-test")

    def test_exit_layer_declares_its_layer_row(self) -> None:
        reg = registry.parse(with_layer(kind="exit", checks=["x"], may_skip=[]))
        self.assertEqual(reg.get("alpha").declared, ("alpha.(layer)", "alpha.x"))

    def assert_rejected(self, data: dict[str, Any], text: str) -> None:
        with self.assertRaises(caplib.UsageError) as ctx:
            registry.parse(data)
        self.assertIn(text, str(ctx.exception))

    def test_rejections(self) -> None:
        self.assert_rejected({"layer": [LAYER, LAYER]}, "duplicate id")
        self.assert_rejected(with_layer(host="laptop"), "unknown host")
        self.assert_rejected(with_layer(mode="sometimes"), "unknown mode")
        self.assert_rejected(with_layer(kind="junit"), "unknown kind")
        self.assert_rejected(with_layer(residue=["pods:x"]), "unknown residue selector")
        self.assert_rejected(with_layer(residue=["namespace-label:novalue"]), "needs key=value")
        self.assert_rejected(with_layer(timeout=0), "timeout")
        self.assert_rejected(with_layer(grace=0), "grace")
        self.assert_rejected(with_layer(grace="1m"), "grace")
        self.assert_rejected(with_layer(may_skip=["three"]), "undeclared")
        self.assert_rejected(with_layer(command=[]), "command")
        self.assert_rejected(with_layer(id="Alpha"), "kebab-case")
        self.assert_rejected(with_layer(extra=1), "unknown key")
        self.assert_rejected({"layer": []}, "no [[layer]]")

    def test_invalid_toml(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            path = pathlib.Path(tmp, "layers.toml")
            path.write_text("[[layer]\nid =", encoding="utf-8")
            with self.assertRaises(caplib.UsageError) as ctx:
                registry.load(path)
            self.assertIn("invalid TOML", str(ctx.exception))

    def test_unknown_layer_is_rejected_with_the_valid_ids(self) -> None:
        reg = registry.load()
        with self.assertRaises(caplib.UsageError) as ctx:
            reg.select(["guardrail"])
        self.assertIn("unknown verify layer(s): guardrail", str(ctx.exception))
        self.assertIn("policy-guardrails", str(ctx.exception))

    def test_grace_defaults_to_20_seconds_and_the_restoring_phases_get_longer(self) -> None:
        reg = registry.load()
        self.assertEqual(reg.get("capstone").grace, registry.DEFAULT_GRACE)
        # the drill's restore and the team proof's clean-up take minutes (finding: a timeout must not
        # kill them half way)
        self.assertGreaterEqual(reg.get("drill").grace, 1200)
        self.assertGreaterEqual(reg.get("team-lifecycle").grace, 600)

    def test_subset_keeps_registry_order(self) -> None:
        reg = registry.load()
        chosen = reg.select(["progressive-delivery", "policy-guardrails"])
        self.assertEqual([layer.id for layer in chosen], ["policy-guardrails", "progressive-delivery"])


if __name__ == "__main__":
    unittest.main()
