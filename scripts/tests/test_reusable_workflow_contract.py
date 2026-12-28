"""Reusable workflow contract: workflow_call inputs, outputs and secrets must not change without a visible test edit (RPL-249).

Callers in product repositories pin these workflows by commit, so a renamed input, a changed type, a new required
input, a changed default, a changed output expression or a new secret breaks them silently or at the next pin bump.
This test compares each workflow_call definition with the baseline written in this file. A change fails here, and
the baseline edit shows in the same PR. It is a plain comparison; it does not check how callers use the values.

Run: python3 -m unittest discover -s scripts/tests -p 'test_reusable_workflow_contract.py' -v
"""

import unittest
from pathlib import Path

import yaml

REPO = Path(__file__).resolve().parents[2]
WORKFLOWS = REPO / ".github" / "workflows"

NO_DEFAULT = None  # the input declares no default

# name -> inputs: {input: (type, required, default)}, outputs: {output: value expression}, secrets: [names]
BASELINE = {
    "dev-ecs-release.yml": {
        "inputs": {
            "service": ("string", True, NO_DEFAULT),
            "dockerfile": ("string", True, NO_DEFAULT),
            "context": ("string", False, "."),
            "deploy_enabled": ("boolean", True, NO_DEFAULT),
            "test_sha": ("string", True, NO_DEFAULT),
            "deploy_ref": ("string", False, ""),
            "require_current_dev_tip": ("boolean", False, False),
            "db_applied_sha": ("string", False, ""),
            "db_applied_sha_ssm_parameter": ("string", False, ""),
            "migration_path_regex": ("string", False, ""),
            "gateway_keepalive_origin": ("string", False, ""),
        },
        "outputs": {
            "deploy_mode": "${{ jobs.deploy.outputs.deploy_mode }}",  # value and meaning unchanged
            "deploy_outcome": "${{ jobs.outcome.outputs.deploy_outcome }}",  # added in RPL-249
        },
        "secrets": [],
    },
    "dev-lambda-release.yml": {
        "inputs": {
            "product": ("string", True, NO_DEFAULT),
            "mode": ("string", False, "release"),
            "test_sha": ("string", False, ""),
            "artifact_name": ("string", False, ""),
            "artifact_sha256": ("string", False, ""),
            "rollback_version": ("string", False, ""),
            "migration_path_regex": ("string", False, ""),
            "db_applied_sha": ("string", False, ""),
            "db_applied_sha_ssm_parameter": ("string", False, ""),
            "db_or_format_change": ("string", False, ""),
            "release_confirm_config_diff": ("string", False, "false"),
            "rollback_confirm_config_diff": ("string", False, "false"),
        },
        "outputs": {"deploy_state": "${{ jobs.release.outputs.deploy_state || jobs.rollback.outputs.deploy_state }}"},
        "secrets": [],
    },
    "dev-terraform-apply.yml": {
        "inputs": {
            "root": ("string", True, NO_DEFAULT),
            "plan_key": ("string", True, NO_DEFAULT),
            "plan_sha256": ("string", True, NO_DEFAULT),
        },
        "outputs": {},
        "secrets": [],
    },
}


def workflow_call_of(path):
    doc = yaml.safe_load(path.read_text(encoding="utf-8"))
    # PyYAML reads the bare key `on` as the boolean True (YAML 1.1), so accept both spellings.
    trigger = doc.get(True, doc.get("on")) or {}
    return trigger.get("workflow_call")


def actual_contract(wc):
    inputs = {
        name: (spec.get("type"), bool(spec.get("required", False)), spec.get("default", NO_DEFAULT))
        for name, spec in (wc.get("inputs") or {}).items()
    }
    outputs = {name: spec.get("value") for name, spec in (wc.get("outputs") or {}).items()}
    secrets = sorted((wc.get("secrets") or {}).keys())
    return {"inputs": inputs, "outputs": outputs, "secrets": secrets}


class ReusableWorkflowContractTest(unittest.TestCase):
    def test_reusable_workflow_set_is_exactly_the_baseline(self):
        found = {p.name for p in WORKFLOWS.glob("*.yml") if workflow_call_of(p) is not None}
        self.assertEqual(found, set(BASELINE), "reusable workflow added or removed; update BASELINE in this file")

    def test_inputs_outputs_and_secrets_match_baseline(self):
        for name, expected in BASELINE.items():
            with self.subTest(workflow=name):
                wc = workflow_call_of(WORKFLOWS / name)
                self.assertIsNotNone(wc, f"{name} has no workflow_call trigger")
                actual = actual_contract(wc)
                self.assertEqual(actual["inputs"], expected["inputs"], f"{name} inputs changed")
                self.assertEqual(actual["outputs"], expected["outputs"], f"{name} outputs changed")
                self.assertEqual(actual["secrets"], sorted(expected["secrets"]), f"{name} secrets changed")


if __name__ == "__main__":
    unittest.main()
