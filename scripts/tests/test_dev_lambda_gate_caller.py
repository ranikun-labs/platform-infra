"""RPL-647 C안: the caller workflow file check in gate.sh (no AWS call; gate.sh is static).

Run: python3 -m unittest discover -s scripts/tests -p 'test_dev_lambda_gate_caller.py' -v
"""

import os
import subprocess
import unittest
from pathlib import Path

REPO = Path(__file__).resolve().parents[2]
GATE = REPO / "scripts" / "dev-lambda-release" / "gate.sh"
HEAD_SHA = subprocess.run(["git", "-C", str(REPO), "rev-parse", "HEAD"], capture_output=True, text=True,
                          check=True).stdout.strip()

OMAI_AUTO = "ranikun-labs/oh-my-ai/.github/workflows/dev-lambda-auto-deploy.yml"
HUB_RELEASE = "ranikun-labs/platform-services/.github/workflows/dev-document-hub-release.yml"


class GateCallerWorkflowTest(unittest.TestCase):
    def gate(self, product, repo, workflow_ref, ref="refs/heads/dev", account="111122223333"):
        env = {
            "PATH": os.environ.get("PATH", "/usr/bin:/bin"),
            "LAMBDA_RELEASE_ENABLED": "",  # switch off: the gate only decides, it never calls AWS
            "PRODUCT": product,
            "MODE": "release",
            "CALLER_REPOSITORY": repo,
            "CALLER_REF": ref,
            "EVENT_NAME": "push",
            "TEST_SHA": HEAD_SHA,
            "CALLER_SHA": HEAD_SHA,
            "WORKFLOW_SHA": HEAD_SHA,
            "WORKFLOW_REPOSITORY": "ranikun-labs/platform-infra",
            "CALLER_WORKFLOW_REF": workflow_ref,
            "DEV_AWS_ACCOUNT_ID": account,
        }
        return subprocess.run(["bash", str(GATE)], env=env, capture_output=True, text=True, timeout=60)

    def test_allowed_file_on_dev_passes_the_check(self):
        proc = self.gate("devai-oauth", "ranikun-labs/oh-my-ai", f"{OMAI_AUTO}@refs/heads/dev")
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertIn("enabled=false", proc.stdout)

    def test_document_hub_allowed_file_passes(self):
        proc = self.gate("document-hub", "ranikun-labs/platform-services", f"{HUB_RELEASE}@refs/heads/dev")
        self.assertEqual(proc.returncode, 0, proc.stderr)

    def test_another_products_file_is_refused(self):
        proc = self.gate("document-hub", "ranikun-labs/platform-services", f"{OMAI_AUTO}@refs/heads/dev")
        self.assertNotEqual(proc.returncode, 0)
        self.assertIn("caller workflow is not allowed", proc.stderr)

    def test_other_branch_is_refused(self):
        proc = self.gate("devai-oauth", "ranikun-labs/oh-my-ai", f"{OMAI_AUTO}@refs/heads/feature")
        self.assertNotEqual(proc.returncode, 0)
        self.assertIn("caller workflow is not allowed", proc.stderr)

    def test_account_id_must_be_twelve_digits(self):
        for bad in ("", "1111", "11112222333X", "1111222233334"):
            proc = self.gate("devai-oauth", "ranikun-labs/oh-my-ai", f"{OMAI_AUTO}@refs/heads/dev", account=bad)
            self.assertNotEqual(proc.returncode, 0, bad)
            self.assertIn("DEV_AWS_ACCOUNT_ID", proc.stderr)

    def test_empty_workflow_ref_is_refused(self):
        proc = self.gate("devai-oauth", "ranikun-labs/oh-my-ai", "")
        self.assertNotEqual(proc.returncode, 0)
        self.assertIn("github.workflow_ref", proc.stderr)

    def test_product_without_a_caller_file_is_refused(self):
        for product, repo in (("finance", "ranikun-labs/finance-harness-be"),
                              ("carelog", "ranikun-labs/carelog-be"),
                              ("identity", "ranikun-labs/platform-services")):
            with self.subTest(product=product):
                proc = self.gate(product, repo, f"{HUB_RELEASE}@refs/heads/dev")
                self.assertNotEqual(proc.returncode, 0)
                self.assertIn("no caller workflow yet", proc.stderr)

    def test_wrong_repository_file_is_refused(self):
        # A file with the right name in another repository must not pass.
        proc = self.gate("document-hub", "ranikun-labs/platform-services",
                         "ranikun-labs/oh-my-ai/.github/workflows/dev-document-hub-release.yml@refs/heads/dev")
        self.assertNotEqual(proc.returncode, 0)


if __name__ == "__main__":
    unittest.main()
