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
    """Each job uses only its own role variable, and each plan step is guarded by its event."""

    @classmethod
    def setUpClass(cls):
        cls.text = (HERE.parents[1] / ".github" / "workflows" / "dev-terraform.yml").read_text()
        cls.plan_job, cls.apply_job = cls.text.split("\n  apply:\n", 1)
        cls.plan_job = "  plan:" + cls.plan_job.split("\n  plan:", 1)[1]

    @staticmethod
    def steps(job_text):
        # Each step starts with "      - "; return the step blocks as strings.
        return ["      - " + block for block in job_text.split("\n      - ")[1:]]

    def role_steps(self):
        found = {}
        for block in self.steps(self.plan_job):
            for role in ("DEV_TERRAFORM_PR_PLAN_ROLE_ARN", "DEV_TERRAFORM_PUSH_PLAN_ROLE_ARN"):
                if f"role-to-assume: ${{{{ vars.{role} }}}}" in block:
                    found[role] = block
        return found

    def test_plan_job_environment_is_push_only_for_the_push_plan_environment(self):
        # Only a main push may use dev-plan (push role). PR and workflow_dispatch use dev-plan-pr.
        self.assertIn("environment: ${{ github.event_name == 'push' && 'dev-plan' || 'dev-plan-pr' }}", self.plan_job)
        self.assertNotIn("plan_environment", self.text)

    def test_workflow_dispatch_is_read_only_and_never_gets_the_push_role(self):
        self.assertIn("READ_ONLY: ${{ github.event_name != 'push' }}", self.plan_job)
        self.assertIn('if [[ "$READ_ONLY" == true ]]; then lock_option=\'-lock=false\'; fi', self.plan_job)
        self.assertNotIn("workflow_dispatch", self.text.split("on:", 1)[1].split("permissions:", 1)[0].replace("workflow_call", ""))
        block = self.role_steps()["DEV_TERRAFORM_PUSH_PLAN_ROLE_ARN"]
        self.assertIn("if: ${{ github.event_name == 'push' }}", block)
        self.assertNotIn("!= 'push'", block)

    def test_pr_plan_step_uses_only_the_pr_plan_role_and_runs_on_pull_requests(self):
        block = self.role_steps()["DEV_TERRAFORM_PR_PLAN_ROLE_ARN"]
        self.assertIn("if: ${{ github.event_name != 'push' }}", block)
        self.assertNotIn("DEV_TERRAFORM_PUSH_PLAN_ROLE_ARN", block)

    def test_push_plan_step_uses_only_the_push_plan_role_and_skips_pull_requests(self):
        block = self.role_steps()["DEV_TERRAFORM_PUSH_PLAN_ROLE_ARN"]
        self.assertIn("if: ${{ github.event_name == 'push' }}", block)
        self.assertNotIn("DEV_TERRAFORM_PR_PLAN_ROLE_ARN", block)

    def test_plan_job_never_uses_the_apply_role(self):
        self.assertNotIn("DEV_TERRAFORM_APPLY_ROLE_ARN", self.plan_job)

    def test_apply_job_uses_only_the_apply_role_variable(self):
        self.assertIn("role-to-assume: ${{ vars.DEV_TERRAFORM_APPLY_ROLE_ARN }}", self.apply_job)
        self.assertNotIn("DEV_TERRAFORM_PR_PLAN_ROLE_ARN", self.apply_job)
        self.assertNotIn("DEV_TERRAFORM_PUSH_PLAN_ROLE_ARN", self.apply_job)

    def test_apply_runs_only_on_main_push_in_the_dev_infra_apply_environment(self):
        self.assertIn("environment: dev-infra-apply", self.apply_job)
        self.assertIn("if: ${{ github.event_name == 'push' && github.ref == 'refs/heads/main' }}", self.apply_job)

    def test_no_public_artifact_is_uploaded_or_downloaded(self):
        self.assertNotIn("upload-artifact", self.text)
        self.assertNotIn("download-artifact", self.text)

    def test_plan_object_is_stored_under_plans_prefix_and_verified_before_apply(self):
        self.assertIn('key="plans/${ROOT}/${GITHUB_RUN_ID}-${GITHUB_RUN_ATTEMPT}.tfplan"', self.plan_job)
        self.assertIn('aws s3 cp --no-progress -- "$plan" "s3://${STATE_BUCKET}/${key}"', self.plan_job)
        self.assertIn('aws s3 cp --no-progress -- "s3://${STATE_BUCKET}/${PLAN_KEY}"', self.apply_job)
        self.assertIn("digest does not match the plan job output", self.apply_job)

    def test_apply_log_goes_through_the_filter_and_keeps_the_exit_status(self):
        # The full output (it includes the Outputs block) goes to a private temp file. Only the filter's lines are
        # printed (test_apply_log_filter.py). The exit status must still be returned to the job.
        self.assertIn('> "$log" 2>&1 || status=$?', self.apply_job)
        self.assertIn('bash "${GITHUB_WORKSPACE}/.github/scripts/filter_apply_log.sh" "$log" "$status"', self.apply_job)
        self.assertIn('exit "$status"', self.apply_job)
        self.assertIn('terraform apply -input=false -lock-timeout=5m -no-color "${RUNNER_TEMP}/reviewed/reviewed.tfplan"', self.apply_job)

    def test_callers_do_not_pass_a_plan_role_input(self):
        for caller in ("dev-shared-plan.yml", "dev-platform-plan.yml"):
            text = (HERE.parents[1] / ".github" / "workflows" / caller).read_text()
            self.assertNotIn("plan_role_arn", text, caller)


if __name__ == "__main__":
    unittest.main()
