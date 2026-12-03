"""Behavior tests for .github/scripts/plan_destroy_gate.sh using sample plan JSON fixtures.

Run: python3 -m unittest discover -s .github/scripts -p 'test_plan_destroy_gate.py' -v
Needs bash and jq only. No AWS, Terraform, or network access. Fixtures contain no real values.
"""

import os
import subprocess
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent
GATE = HERE / "plan_destroy_gate.sh"
FIXTURES = HERE / "fixtures"


def run_gate(fixture, policy="block", nat_free="false"):
    env = {"PATH": os.environ["PATH"], "DESTROY_POLICY": policy, "NAT_FREE": nat_free}
    return subprocess.run(
        ["bash", str(GATE), str(FIXTURES / fixture)],
        env=env,
        capture_output=True,
        text=True,
        check=False,
    )


class DestroyGateTest(unittest.TestCase):
    def test_no_op_plan_passes_and_reports_no_actions(self):
        result = run_gate("plan_noop.json")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("Resource actions: none", result.stdout)
        self.assertIn("Destructive changes (delete or replace): 0", result.stdout)

    def test_in_place_update_is_not_destructive(self):
        result = run_gate("plan_update.json")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("update=1", result.stdout)
        self.assertIn("Destructive changes (delete or replace): 0", result.stdout)

    def test_summary_lists_address_action_and_changed_attribute_names_only(self):
        result = run_gate("plan_update.json", policy="report")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("aws_vpc.main | update | changed attributes: tags", result.stdout)
        self.assertNotIn("SECRETVAL", result.stdout)
        self.assertNotIn("SECRETVAL", result.stderr)

    def test_delete_summary_never_prints_before_values(self):
        result = run_gate("plan_delete.json", policy="report")
        self.assertIn("aws_security_group.old | delete | changed attributes:", result.stdout)
        self.assertNotIn("SECRETVAL", result.stdout)

    def test_plain_delete_is_blocked(self):
        result = run_gate("plan_delete.json", policy="block")
        self.assertEqual(result.returncode, 1)
        self.assertIn("Destructive changes (delete or replace): 1", result.stdout)
        self.assertIn("Blocked", result.stderr)

    def test_replace_counts_as_destructive(self):
        result = run_gate("plan_replace.json", policy="block")
        self.assertEqual(result.returncode, 1)
        self.assertIn("delete -> create=1", result.stdout)
        self.assertIn("Destructive changes (delete or replace): 1", result.stdout)

    def test_report_policy_never_blocks_destructive_plans(self):
        result = run_gate("plan_replace.json", policy="report")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("Destructive changes (delete or replace): 1", result.stdout)

    def test_ecs_wake_disabled_input_deletes_live_wake_and_is_blocked(self):
        # Regression for the incident: a plan with the default ecs_wake_enabled=false deletes the 8 live wake resources.
        result = run_gate("plan_ecs_wake_disabled.json", policy="block")
        self.assertEqual(result.returncode, 1)
        self.assertIn("Destructive changes (delete or replace): 8", result.stdout)
        self.assertIn("aws_lambda_function.wake | delete", result.stdout)
        self.assertNotIn("SECRETVAL", result.stdout)
        self.assertIn("Blocked", result.stderr)

    def test_destroy_is_blocked_on_both_pr_and_push_by_default(self):
        # The workflow maps the default allow_destroy=false to DESTROY_POLICY=block for every event.
        workflow = (HERE.parents[1] / ".github" / "workflows" / "dev-terraform.yml").read_text()
        self.assertIn("DESTROY_POLICY: ${{ inputs.allow_destroy && 'report' || 'block' }}", workflow)
        self.assertNotIn("github.event_name == 'push' && !inputs.allow_destroy", workflow)

    def test_pinned_vars_are_passed_last_in_the_plan_command(self):
        workflow = (HERE.parents[1] / ".github" / "workflows" / "dev-terraform.yml").read_text()
        self.assertIn('var_files+=(-var-file="$pinned")   # last: overrides the secret tfvars', workflow)
        self.assertIn('[[ -f "$pinned" && ! -L "$pinned" ]] || { echo "Missing committed pinned input file', workflow)

    def test_nat_free_shape_passes_when_no_nat_is_planned(self):
        result = run_gate("plan_nat_free.json", nat_free="true")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("NAT-free DEV shape verified", result.stdout)

    def test_nat_free_shape_fails_when_nat_gateway_is_planned(self):
        result = run_gate("plan_nat_present.json", nat_free="true")
        self.assertEqual(result.returncode, 1)
        self.assertIn("NAT-free DEV shape check failed", result.stderr)

    def test_nat_gateway_without_nat_free_flag_is_not_checked(self):
        result = run_gate("plan_nat_present.json", nat_free="false")
        self.assertEqual(result.returncode, 0, result.stderr)

    def test_invalid_policy_is_rejected(self):
        result = run_gate("plan_noop.json", policy="allow")
        self.assertEqual(result.returncode, 2)


class RoleSeparationTest(unittest.TestCase):
    """The plan job may only use the read-only plan role; the apply job may only use the apply role."""

    def setUp(self):
        text = (HERE.parents[1] / ".github" / "workflows" / "dev-terraform.yml").read_text()
        self.plan_job, self.apply_job = text.split("\n  apply:\n", 1)
        self.plan_job = "  plan:" + self.plan_job.split("\n  plan:", 1)[1]

    def test_plan_job_uses_only_the_plan_role_input(self):
        self.assertIn("role-to-assume: ${{ inputs.plan_role_arn }}", self.plan_job)
        self.assertIn("PLAN_ROLE_ARN: ${{ inputs.plan_role_arn }}", self.plan_job)
        self.assertNotIn("DEV_TERRAFORM_APPLY_ROLE_ARN", self.plan_job)

    def test_apply_job_uses_only_the_apply_role_variable(self):
        self.assertIn("role-to-assume: ${{ vars.DEV_TERRAFORM_APPLY_ROLE_ARN }}", self.apply_job)
        self.assertNotIn("inputs.plan_role_arn", self.apply_job)
        self.assertNotIn("PLAN_ROLE_ARN", self.apply_job)

    def test_apply_runs_only_on_main_push_in_the_dev_infra_apply_environment(self):
        self.assertIn("environment: dev-infra-apply", self.apply_job)
        self.assertIn("if: ${{ github.event_name == 'push' && github.ref == 'refs/heads/main' }}", self.apply_job)


if __name__ == "__main__":
    unittest.main()
