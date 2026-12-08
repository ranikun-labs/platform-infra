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

    def test_destroy_is_blocked_by_default_for_the_push_plan(self):
        # The workflow maps the default allow_destroy=false to DESTROY_POLICY=block.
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
    """One CI role variable for the AWS jobs. The GitHub environment per job is the only separator.

    Contract (2026-12-08 C안): pull requests get no AWS credentials. The plan job runs only on a push to main in
    environment dev-plan. The apply job runs only on a push to main in environment dev-infra-apply.
    """

    ROLE_VAR = "DEV_TERRAFORM_CI_ROLE_ARN"
    PLAN_IF = "    if: ${{ github.event_name == 'push' && github.ref == 'refs/heads/main' }}"

    @classmethod
    def setUpClass(cls):
        cls.text = (HERE.parents[1] / ".github" / "workflows" / "dev-terraform.yml").read_text()
        cls.plan_job, cls.apply_job = cls.text.split("\n  apply:\n", 1)
        cls.plan_job = "  plan:" + cls.plan_job.split("\n  plan:", 1)[1]

    @staticmethod
    def trigger_block(text):
        return text.split("\non:\n", 1)[1].split("\npermissions:", 1)[0]

    def test_plan_job_runs_only_on_a_main_push(self):
        self.assertEqual(self.plan_job.count(self.PLAN_IF), 1)

    def test_plan_job_uses_the_dev_plan_environment_only(self):
        self.assertIn("\n    environment: dev-plan\n", self.plan_job)
        self.assertNotIn("dev-plan-pr", self.text)
        self.assertNotIn("plan_environment", self.text)

    def test_no_read_only_plan_branch_remains(self):
        # Without PR plans, the -lock=false branch and its switch are dead code. They must not come back.
        self.assertNotIn("READ_ONLY", self.text)
        self.assertNotIn("lock=false", self.text)
        self.assertIn("terraform plan -input=false -lock-timeout=5m", self.plan_job)

    def test_no_pull_request_trigger_on_the_reusable_workflow_or_the_callers(self):
        # PR runs cannot reach any AWS step: none of these workflows is triggered by pull_request.
        for name in ("dev-terraform.yml", "dev-shared-plan.yml", "dev-platform-plan.yml"):
            text = (HERE.parents[1] / ".github" / "workflows" / name).read_text()
            self.assertNotIn("pull_request", self.trigger_block(text), name)

    def test_caller_terraform_jobs_run_only_on_a_main_push(self):
        gate = "github.event_name == 'push' && github.repository == 'ranikun-labs/platform-infra' && github.ref == 'refs/heads/main'"
        for caller in ("dev-shared-plan.yml", "dev-platform-plan.yml"):
            text = (HERE.parents[1] / ".github" / "workflows" / caller).read_text()
            self.assertIn(gate, text, caller)
            self.assertNotIn("pull_request", text.split("\njobs:", 1)[1], caller)

    def test_aws_credentials_are_configured_only_in_the_plan_and_apply_jobs(self):
        self.assertEqual(self.text.count("uses: aws-actions/configure-aws-credentials@"), 2)
        self.assertEqual(self.plan_job.count("uses: aws-actions/configure-aws-credentials@"), 1)
        self.assertEqual(self.apply_job.count("uses: aws-actions/configure-aws-credentials@"), 1)

    def test_every_job_uses_the_single_ci_role_variable(self):
        self.assertEqual(self.plan_job.count(f"role-to-assume: ${{{{ vars.{self.ROLE_VAR} }}}}"), 1)
        self.assertEqual(self.apply_job.count(f"role-to-assume: ${{{{ vars.{self.ROLE_VAR} }}}}"), 1)

    def test_every_ci_role_assumption_sets_a_run_scoped_session_name(self):
        # CloudTrail correlates actions by this session name (run id, attempt, job tag) plus the OIDC sub.
        prefix = "role-session-name: gha-${{ github.run_id }}-${{ github.run_attempt }}-"
        self.assertEqual(self.plan_job.count(prefix + "plan-${{ inputs.root }}"), 1)
        self.assertEqual(self.apply_job.count(prefix + "apply-${{ inputs.root }}"), 1)
        self.assertEqual(self.text.count("role-session-name:"), self.text.count("role-to-assume:"))

    def test_old_per_purpose_role_variables_are_gone(self):
        for old in ("DEV_TERRAFORM_PR_PLAN_ROLE_ARN", "DEV_TERRAFORM_PUSH_PLAN_ROLE_ARN", "DEV_TERRAFORM_APPLY_ROLE_ARN"):
            self.assertNotIn(old, self.text, old)

    def test_plan_job_fails_clearly_when_the_role_variable_is_missing(self):
        self.assertIn("Missing repository variable DEV_TERRAFORM_CI_ROLE_ARN", self.plan_job)
        self.assertIn("Missing repository variable DEV_TERRAFORM_CI_ROLE_ARN", self.apply_job)

    def test_identity_checks_compare_with_the_ci_role(self):
        self.assertEqual(self.text.count(f"EXPECTED_ROLE_ARN: ${{{{ vars.{self.ROLE_VAR} }}}}"), 2)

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


class TfvarsSecretWiringTest(unittest.TestCase):
    """The tfvars secret is read by a static reference inside the dev-plan job (environment secret).

    Regression for the main plan failing with "Missing reviewed tfvars secret" (run 47974532310). The reusable job
    reads environment secrets only through its own environment. Callers pass no secrets (no `secrets: inherit`), so no
    repository-level secret is forwarded into the AWS workflow.
    """

    PLAN_SECRET_ENV = (
        "          TFVARS_JSON: ${{ inputs.root == 'shared' && secrets.DEV_SHARED_TFVARS_JSON "
        "|| inputs.root == 'platform' && secrets.DEV_PLATFORM_TFVARS_JSON || '' }}"
    )

    @classmethod
    def setUpClass(cls):
        cls.text = (HERE.parents[1] / ".github" / "workflows" / "dev-terraform.yml").read_text()
        cls.plan_job, cls.apply_job = cls.text.split("\n  apply:\n", 1)
        cls.plan_job = "  plan:" + cls.plan_job.split("\n  plan:", 1)[1]
        cls.plan_step = "      - name: Plan (saved" + cls.plan_job.split("      - name: Plan (saved", 1)[1].split(
            "\n      - name:", 1
        )[0]

    def test_tfvars_is_read_by_a_static_reference_inside_the_plan_step(self):
        self.assertEqual(self.text.count(self.PLAN_SECRET_ENV + "\n"), 1)
        self.assertIn(self.PLAN_SECRET_ENV + "\n", self.plan_step)

    def test_no_dynamic_secret_lookup_remains(self):
        self.assertNotIn("secrets[", self.text)
        self.assertNotIn("tfvars_secret_name]", self.text)

    def test_job_level_env_does_not_read_the_secret(self):
        job_env = self.plan_job.split("\n    env:\n", 1)[1].split("\n    steps:\n", 1)[0]
        self.assertNotIn("secrets.", job_env)
        self.assertNotIn("TFVARS_JSON", job_env)

    def test_secret_is_read_only_in_the_plan_job(self):
        self.assertNotIn("secrets.DEV_", self.apply_job)
        self.assertEqual(self.plan_job.count("secrets.DEV_"), 2)

    def test_root_to_secret_name_mapping_is_enforced(self):
        self.assertIn("shared) expected=DEV_SHARED_TFVARS_JSON ;;", self.plan_job)
        self.assertIn("platform) expected=DEV_PLATFORM_TFVARS_JSON ;;", self.plan_job)
        self.assertIn('[[ "$SECRET_NAME" == "$expected" ]]', self.plan_job)

    def test_reusable_workflow_does_not_declare_or_accept_forwarded_secrets(self):
        self.assertNotIn("workflow_call:\n    secrets:", self.text)

    def test_callers_do_not_forward_secrets(self):
        for caller in ("dev-shared-plan.yml", "dev-platform-plan.yml"):
            text = (HERE.parents[1] / ".github" / "workflows" / caller).read_text()
            self.assertNotIn("secrets:", text, caller)
            self.assertNotIn("secrets: inherit", text, caller)

    def test_pull_request_path_still_has_no_aws_or_secret_step(self):
        self.assertIn("if: ${{ github.event_name == 'push' && github.ref == 'refs/heads/main' }}", self.plan_job)
        self.assertNotIn("pull_request", self.text)


if __name__ == "__main__":
    unittest.main()
