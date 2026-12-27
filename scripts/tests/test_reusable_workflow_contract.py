"""Reusable workflow contract: workflow_call inputs and outputs must not change without a visible test edit (RPL-249).

Callers in product repositories pin these workflows by commit, so a renamed input, a changed type, or a new required
input breaks them silently or at the next pin bump. This test compares each workflow_call definition with a baseline
list written in this file. Changing a contract then fails here, and the baseline edit shows in the same PR.
It is a plain list comparison; it does not check how callers use the inputs.

Run: python3 -m unittest discover -s scripts/tests -p 'test_reusable_workflow_contract.py' -v
"""

import unittest
from pathlib import Path

import yaml

REPO = Path(__file__).resolve().parents[2]
WORKFLOWS = REPO / ".github" / "workflows"

# name -> {"inputs": {input: (type, required)}, "outputs": [output names]}
BASELINE = {
    "dev-ecs-release.yml": {
        "inputs": {
            "service": ("string", True),
            "dockerfile": ("string", True),
            "context": ("string", False),
            "deploy_enabled": ("boolean", True),
            "test_sha": ("string", True),
            "deploy_ref": ("string", False),
            "require_current_dev_tip": ("boolean", False),
            "db_applied_sha": ("string", False),
            "db_applied_sha_ssm_parameter": ("string", False),
            "migration_path_regex": ("string", False),
            "gateway_keepalive_origin": ("string", False),
        },
        "outputs": ["deploy_mode", "deploy_outcome"],  # deploy_outcome added in RPL-249; deploy_mode unchanged
    },
    "dev-lambda-release.yml": {
        "inputs": {
            "product": ("string", True),
            "mode": ("string", False),
            "test_sha": ("string", False),
            "artifact_name": ("string", False),
            "artifact_sha256": ("string", False),
            "rollback_version": ("string", False),
            "migration_path_regex": ("string", False),
            "db_applied_sha": ("string", False),
            "db_applied_sha_ssm_parameter": ("string", False),
        },
        "outputs": ["deploy_state"],
    },
    "dev-terraform-apply.yml": {
        "inputs": {
            "root": ("string", True),
            "plan_key": ("string", True),
            "plan_sha256": ("string", True),
        },
        "outputs": [],
    },
}


def workflow_call_of(path):
    doc = yaml.safe_load(path.read_text(encoding="utf-8"))
    # PyYAML reads the bare key `on` as the boolean True (YAML 1.1), so accept both spellings.
    trigger = doc.get(True, doc.get("on")) or {}
    return trigger.get("workflow_call")


def actual_contract(wc):
    inputs = {
        name: (spec.get("type"), bool(spec.get("required", False)))
        for name, spec in (wc.get("inputs") or {}).items()
    }
    outputs = sorted((wc.get("outputs") or {}).keys())
    return {"inputs": inputs, "outputs": outputs}


class ReusableWorkflowContractTest(unittest.TestCase):
    def test_reusable_workflow_set_is_exactly_the_baseline(self):
        found = {p.name for p in WORKFLOWS.glob("*.yml") if workflow_call_of(p) is not None}
        self.assertEqual(found, set(BASELINE), "reusable workflow added or removed; update BASELINE in this file")

    def test_inputs_and_outputs_match_baseline(self):
        for name, expected in BASELINE.items():
            with self.subTest(workflow=name):
                wc = workflow_call_of(WORKFLOWS / name)
                self.assertIsNotNone(wc, f"{name} has no workflow_call trigger")
                actual = actual_contract(wc)
                self.assertEqual(actual["inputs"], expected["inputs"], f"{name} inputs changed")
                self.assertEqual(actual["outputs"], sorted(expected["outputs"]), f"{name} outputs changed")


if __name__ == "__main__":
    unittest.main()
