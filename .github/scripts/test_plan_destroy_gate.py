"""Behavior and contract tests for the DEV Terraform plan and apply workflows.

Run: python3 -m unittest discover -s .github/scripts -p 'test_plan_destroy_gate.py' -v
Needs bash and jq only. No AWS, Terraform, or network access. Fixtures contain no real values.

The workflow tests are static: they read the YAML as text, because the CI image does not guarantee PyYAML.
"""

import json
import os
import re
import subprocess
import tempfile
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent
REPO = HERE.parents[1]
GATE = HERE / "plan_destroy_gate.sh"
FIXTURES = HERE / "fixtures"

WORKFLOWS = REPO / ".github" / "workflows"
ACTION = REPO / ".github" / "actions" / "dev-terraform-plan" / "action.yml"
APPLY = WORKFLOWS / "dev-terraform-apply.yml"
CALLERS = {
    "shared": WORKFLOWS / "dev-shared-plan.yml",
    "platform": WORKFLOWS / "dev-platform-plan.yml",
}
SECRET_FOR_ROOT = {"shared": "DEV_SHARED_TFVARS_JSON", "platform": "DEV_PLATFORM_TFVARS_JSON"}
MAIN_PUSH = "github.event_name == 'push' && github.repository == 'ranikun-labs/platform-infra' && github.ref == 'refs/heads/main'"
ROLE_VAR = "vars.DEV_TERRAFORM_CI_ROLE_ARN"
PLAN_ROLE_VAR = "vars.DEV_PLAN_ROLE_ARN"


def read(path):
    return Path(path).read_text()


def jobs(text):
    """Split a workflow into {job_id: block}. Job ids are the two-space keys under the top-level jobs: key."""
    body = text.split("\njobs:\n", 1)[1]
    parts = re.split(r"^  ([A-Za-z_][\w-]*):\n", body, flags=re.M)
    return {parts[i]: parts[i + 1] for i in range(1, len(parts), 2)}


def run_gate(fixture, policy="block", nat_free="false"):
    env = {"PATH": os.environ["PATH"], "DESTROY_POLICY": policy, "NAT_FREE": nat_free}
    return subprocess.run(
        ["bash", str(GATE), str(FIXTURES / fixture)],
        env=env,
        capture_output=True,
        text=True,
        check=False,
    )


HAS_CHANGES = HERE / "plan_has_changes.sh"


def run_has_changes(plan):
    """Write a plan-shaped JSON object to a private temp file and run plan_has_changes.sh on it."""
    with tempfile.TemporaryDirectory() as tmp:
        path = Path(tmp) / "plan.json"
        path.write_text(plan if isinstance(plan, str) else json.dumps(plan))
        return subprocess.run(
            ["bash", str(HAS_CHANGES), str(path)],
            env={"PATH": os.environ["PATH"]},
            capture_output=True,
            text=True,
            check=False,
        )


def dev_files():
    """Every workflow and action file that belongs to the DEV Terraform path, plus the ECS release workflow."""
    paths = [CALLERS["shared"], CALLERS["platform"], APPLY, ACTION, WORKFLOWS / "dev-ecs-release.yml"]
    return {p.relative_to(REPO).as_posix(): read(p) for p in paths}


def all_workflow_files():
    """Every workflow (.yml and .yaml) and every composite action (action.yml or action.yaml, any depth)."""
    gh = REPO / ".github"
    paths = set()
    for pattern in ("*.yml", "*.yaml"):
        paths.update((gh / "workflows").glob(pattern))
    for name in ("action.yml", "action.yaml"):
        paths.update((gh / "actions").rglob(name))
    paths.add(ACTION)
    return {p.relative_to(REPO).as_posix(): read(p) for p in sorted(paths)}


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
        # The action maps the default allow_destroy='false' to DESTROY_POLICY=block.
        action = read(ACTION)
        self.assertIn("DESTROY_POLICY: ${{ inputs.allow_destroy == 'true' && 'report' || 'block' }}", action)

    def test_pinned_vars_are_passed_last_in_the_plan_command(self):
        action = read(ACTION)
        self.assertIn('var_files+=(-var-file="$pinned")   # last: overrides the secret tfvars', action)
        self.assertIn('[[ -f "$pinned" && ! -L "$pinned" ]] || { echo "Missing committed pinned input file', action)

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


MISSING = object()  # sentinel: the skip_destroy key is absent from the attribute object


def task_attrs(skip_destroy):
    attrs = {"family": "SECRETVAL-family"}
    if skip_destroy is not MISSING:
        attrs["skip_destroy"] = skip_destroy
    return attrs


def replace_change(address, rtype, before, after, actions=("create", "delete")):
    return {"address": address, "type": rtype, "change": {"actions": list(actions), "before": before, "after": after}}


def run_gate_plan(plan, policy="block"):
    """Write a plan-shaped JSON object to a private temp file and run the gate on it."""
    with tempfile.TemporaryDirectory() as tmp:
        path = Path(tmp) / "plan.json"
        path.write_text(json.dumps(plan))
        return subprocess.run(
            ["bash", str(GATE), str(path)],
            env={"PATH": os.environ["PATH"], "DESTROY_POLICY": policy, "NAT_FREE": "false"},
            capture_output=True,
            text=True,
            check=False,
        )


TD_ADDR = "module.svc.aws_ecs_task_definition.baseline"


class TaskDefinitionSkipDestroyExemptionTest(unittest.TestCase):
    """A task-definition replace with skip_destroy true on both sides deletes nothing in AWS, so it is exempt.

    Every other delete or replace stays destructive. The exemption is narrow on purpose: type, exact action set,
    and strict boolean true on both before and after.
    """

    def test_td_replace_with_skip_destroy_on_both_sides_is_exempt(self):
        result = run_gate("plan_td_replace_skip_destroy.json", policy="block")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("Destructive changes (delete or replace): 0", result.stdout)
        self.assertIn("Exempt task-definition replacements (skip_destroy, nothing deleted in AWS): 1", result.stdout)
        self.assertIn(f"{TD_ADDR} | create -> delete | changed attributes: family | exempt: skip_destroy replace", result.stdout)
        self.assertNotIn("SECRETVAL", result.stdout)
        self.assertNotIn("SECRETVAL", result.stderr)

    def test_td_replace_exemption_accepts_either_action_order(self):
        for actions in (("create", "delete"), ("delete", "create")):
            with self.subTest(actions=actions):
                plan = {"resource_changes": [replace_change(TD_ADDR, "aws_ecs_task_definition",
                                                            task_attrs(True), task_attrs(True), actions)]}
                result = run_gate_plan(plan, policy="block")
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertIn("Exempt task-definition replacements (skip_destroy, nothing deleted in AWS): 1", result.stdout)

    def test_standalone_td_delete_with_skip_destroy_is_still_blocked(self):
        plan = {"resource_changes": [replace_change(TD_ADDR, "aws_ecs_task_definition",
                                                    task_attrs(True), None, actions=("delete",))]}
        result = run_gate_plan(plan, policy="block")
        self.assertEqual(result.returncode, 1)
        self.assertIn("Destructive changes (delete or replace): 1", result.stdout)
        self.assertIn("Exempt task-definition replacements (skip_destroy, nothing deleted in AWS): 0", result.stdout)
        self.assertIn("Blocked", result.stderr)

    def test_replace_of_another_type_with_skip_destroy_is_still_blocked(self):
        plan = {"resource_changes": [replace_change("module.svc.aws_ecs_service.app", "aws_ecs_service",
                                                    task_attrs(True), task_attrs(True))]}
        result = run_gate_plan(plan, policy="block")
        self.assertEqual(result.returncode, 1)
        self.assertIn("Destructive changes (delete or replace): 1", result.stdout)
        self.assertIn("Exempt task-definition replacements (skip_destroy, nothing deleted in AWS): 0", result.stdout)

    def test_td_replace_is_blocked_unless_skip_destroy_is_strictly_true_on_both_sides(self):
        cases = {
            "before false": (task_attrs(False), task_attrs(True)),
            "after false": (task_attrs(True), task_attrs(False)),
            "before missing": (task_attrs(MISSING), task_attrs(True)),
            "after missing": (task_attrs(True), task_attrs(MISSING)),
            "before null": (task_attrs(None), task_attrs(True)),
            "after null": (task_attrs(True), task_attrs(None)),
            "before string true": (task_attrs("true"), task_attrs(True)),
            "after string true": (task_attrs(True), task_attrs("true")),
        }
        for name, (before, after) in cases.items():
            with self.subTest(case=name):
                plan = {"resource_changes": [replace_change(TD_ADDR, "aws_ecs_task_definition", before, after)]}
                result = run_gate_plan(plan, policy="block")
                self.assertEqual(result.returncode, 1, result.stdout)
                self.assertIn("Destructive changes (delete or replace): 1", result.stdout)
                self.assertIn("Exempt task-definition replacements (skip_destroy, nothing deleted in AWS): 0", result.stdout)

    def test_mixed_plan_counts_only_the_non_exempt_delete(self):
        plan = {"resource_changes": [
            replace_change(TD_ADDR, "aws_ecs_task_definition", task_attrs(True), task_attrs(True)),
            replace_change("aws_security_group.old", "aws_security_group", {"name": "SECRETVAL-sg"}, None, actions=("delete",)),
        ]}
        result = run_gate_plan(plan, policy="block")
        self.assertEqual(result.returncode, 1)
        self.assertIn("Destructive changes (delete or replace): 1", result.stdout)
        self.assertIn("Exempt task-definition replacements (skip_destroy, nothing deleted in AWS): 1", result.stdout)
        self.assertIn(f"{TD_ADDR} | create -> delete", result.stdout)
        self.assertIn("aws_security_group.old | delete", result.stdout)
        self.assertNotIn("SECRETVAL", result.stdout)
        self.assertIn("Blocked", result.stderr)


class CallerPlanJobTest(unittest.TestCase):
    """The plan job lives in each caller, runs in environment dev-plan, and is the only job that reads the tfvars secret."""

    def test_plan_job_is_gated_to_a_main_push_in_dev_plan(self):
        for root, path in CALLERS.items():
            plan = jobs(read(path))["plan"]
            self.assertIn(MAIN_PUSH, plan, root)
            self.assertIn("\n    environment: dev-plan\n", plan, root)
            self.assertIn("permissions:\n      contents: read\n      id-token: write", plan, root)

    def test_plan_job_reads_only_its_own_tfvars_secret_by_a_static_reference(self):
        for root, path in CALLERS.items():
            plan = jobs(read(path))["plan"]
            secret = SECRET_FOR_ROOT[root]
            self.assertEqual(plan.count(f"tfvars_json: ${{{{ secrets.{secret} }}}}"), 1, root)
            self.assertEqual(plan.count("secrets."), 1, root)
            other = [name for name in SECRET_FOR_ROOT.values() if name != secret][0]
            self.assertNotIn(other, plan, root)

    def test_plan_job_runs_the_shared_action_with_the_plan_role_input(self):
        for root, path in CALLERS.items():
            plan = jobs(read(path))["plan"]
            self.assertIn("uses: ./.github/actions/dev-terraform-plan", plan, root)
            self.assertIn(f"role_arn: ${{{{ {PLAN_ROLE_VAR} }}}}", plan, root)
            self.assertIn(f"root: {root}\n", plan, root)

    def test_plan_jobs_never_reference_the_apply_role_variable(self):
        for root, path in CALLERS.items():
            self.assertNotIn("DEV_TERRAFORM_CI_ROLE_ARN", read(path), root)
        self.assertNotIn("DEV_TERRAFORM_CI_ROLE_ARN", read(ACTION), "action")

    def test_plan_outputs_feed_the_apply_job(self):
        for root, path in CALLERS.items():
            plan = jobs(read(path))["plan"]
            self.assertIn("plan_sha256: ${{ steps.plan.outputs.sha256 }}", plan, root)
            self.assertIn("plan_key: ${{ steps.plan.outputs.key }}", plan, root)

    def test_shape_flags_match_the_live_roots(self):
        shared = jobs(read(CALLERS["shared"]))["plan"]
        platform = jobs(read(CALLERS["platform"]))["plan"]
        self.assertIn("nat_free: 'true'", shared)
        self.assertIn("pinned_vars: 'false'", shared)
        self.assertIn("nat_free: 'false'", platform)
        self.assertIn("pinned_vars: 'true'", platform)
        for block in (shared, platform):
            self.assertIn("allow_destroy: 'false'", block)

    def test_apply_job_calls_the_reusable_apply_after_plan_and_only_on_main_push(self):
        for root, path in CALLERS.items():
            apply = jobs(read(path))["apply"]
            self.assertIn("needs: plan", apply, root)
            self.assertIn(MAIN_PUSH, apply, root)
            self.assertIn("uses: ./.github/workflows/dev-terraform-apply.yml", apply, root)
            self.assertIn("plan_key: ${{ needs.plan.outputs.plan_key }}", apply, root)
            self.assertIn("plan_sha256: ${{ needs.plan.outputs.plan_sha256 }}", apply, root)
            # The approval environment is declared in the reusable apply job, not here.
            self.assertNotIn("environment:", apply, root)

    def test_callers_forward_no_secrets_to_the_reusable_apply(self):
        for root, path in CALLERS.items():
            text = read(path)
            self.assertNotIn("secrets: inherit", text, root)
            self.assertNotIn("\n      secrets:", text, root)

    def test_shared_caller_plans_only_after_the_diagnostics_gate(self):
        shared_jobs = jobs(read(CALLERS["shared"]))
        self.assertIn("needs: diagnostics", shared_jobs["plan"])
        self.assertIn("always()", shared_jobs["plan"])


class ReusableApplyTest(unittest.TestCase):
    def setUp(self):
        self.text = read(APPLY)
        self.job = jobs(self.text)["apply"]

    def test_apply_is_the_only_job_and_uses_the_approval_environment(self):
        self.assertEqual(list(jobs(self.text)), ["apply"])
        self.assertIn("\n    environment: dev-infra-apply\n", self.job)
        self.assertIn(MAIN_PUSH.replace(" && github.repository == 'ranikun-labs/platform-infra'", ""), self.job)

    def test_inputs_are_the_plan_reference_not_secrets(self):
        self.assertIn("      plan_key:\n", self.text)
        self.assertIn("      plan_sha256:\n", self.text)
        self.assertNotIn("secrets.", self.text)
        self.assertNotIn("secrets[", self.text)

    def test_apply_uses_the_ci_role_variable_directly(self):
        self.assertEqual(self.job.count(f"role-to-assume: ${{{{ {ROLE_VAR} }}}}"), 1)
        self.assertEqual(self.job.count(f"EXPECTED_ROLE_ARN: ${{{{ {ROLE_VAR} }}}}"), 1)
        self.assertIn("role-session-name: gha-${{ github.run_id }}-${{ github.run_attempt }}-apply-${{ inputs.root }}", self.job)

    def test_digest_and_key_are_verified_before_apply(self):
        self.assertIn('[[ "$EXPECTED_PLAN_SHA256" =~ ^[0-9a-f]{64}$ ]]', self.job)
        self.assertIn('[[ "$PLAN_KEY" =~ ^plans/${ROOT}/[0-9]+-[0-9]+\\.tfplan$ ]]', self.job)
        self.assertIn('aws s3 cp --no-progress -- "s3://${STATE_BUCKET}/${PLAN_KEY}"', self.job)
        self.assertIn("digest does not match the plan job output", self.job)

    def test_apply_is_the_reviewed_file_with_no_replan_and_filtered_output(self):
        self.assertIn('terraform apply -input=false -lock-timeout=5m -no-color "${RUNNER_TEMP}/reviewed/reviewed.tfplan"', self.job)
        self.assertNotIn("terraform plan", self.job)
        self.assertIn('> "$log" 2>&1 || status=$?', self.job)
        self.assertIn('bash "${GITHUB_WORKSPACE}/.github/scripts/filter_apply_log.sh" "$log" "$status"', self.job)
        self.assertIn('exit "$status"', self.job)

    def test_apply_never_runs_on_a_pull_request(self):
        self.assertNotIn("pull_request", self.text)


class PlanActionTest(unittest.TestCase):
    def setUp(self):
        self.text = read(ACTION)

    def test_action_has_no_environment_or_secret_access_of_its_own(self):
        # A composite action cannot select an environment, and it only sees secrets the caller passes as inputs.
        self.assertIsNone(re.search(r"^\s*environment:", self.text, flags=re.M))
        self.assertNotIn("secrets.", self.text)
        self.assertNotIn("secrets[", self.text)

    def test_tfvars_arrive_as_an_input_and_an_empty_value_stops_the_plan(self):
        self.assertIn("tfvars_json:\n    description:", self.text)
        self.assertIn("TFVARS_JSON: ${{ inputs.tfvars_json }}", self.text)
        self.assertIn('[[ -n "$TFVARS_JSON" ]] || { echo "Missing reviewed tfvars secret for root $ROOT" >&2; exit 1; }', self.text)

    def test_every_run_step_sets_a_shell(self):
        self.assertEqual(self.text.count("\n      run:"), self.text.count("shell: bash"))

    def test_aws_is_configured_with_the_ci_role_and_a_run_scoped_session(self):
        self.assertIn("role-to-assume: ${{ inputs.role_arn }}", self.text)
        self.assertIn("role-session-name: gha-${{ github.run_id }}-${{ github.run_attempt }}-plan-${{ inputs.root }}", self.text)
        self.assertEqual(self.text.count("uses: aws-actions/configure-aws-credentials@"), 1)

    def test_plan_is_saved_locked_and_run_with_fail_closed_destroy_gate(self):
        self.assertIn("terraform plan -input=false -lock-timeout=5m", self.text)
        self.assertIn("bash \"$GITHUB_WORKSPACE/.github/scripts/plan_destroy_gate.sh\" \"$work/plan.json\"", self.text)
        self.assertIn("DESTROY_POLICY: ${{ inputs.allow_destroy == 'true' && 'report' || 'block' }}", self.text)

    def test_stage_stores_the_plan_under_plans_prefix_on_push_only(self):
        self.assertIn('key="plans/${ROOT}/${GITHUB_RUN_ID}-${GITHUB_RUN_ATTEMPT}.tfplan"', self.text)
        self.assertIn('aws s3 cp --no-progress -- "$plan" "s3://${STATE_BUCKET}/${key}"', self.text)
        self.assertIn("if: ${{ github.event_name == 'push' }}", self.text)

    def test_tfvars_copy_is_removed_even_when_the_plan_fails(self):
        self.assertIn("if: ${{ always() }}", self.text)
        self.assertIn('rm -f -- "${RUNNER_TEMP}/dev-${ROOT}/terraform.tfvars.json"', self.text)

    def test_identity_check_logs_the_assumed_role_name_without_the_account(self):
        # The G4 check reads this line in the job log. It prints the role name only, never the account ID.
        self.assertIn('echo "Verified assumed role: assumed-role/${expected_role}"', self.text)

    def test_no_public_artifact_and_no_pull_request_trigger(self):
        self.assertNotIn("upload-artifact", self.text)
        self.assertNotIn("download-artifact", self.text)
        self.assertNotIn("pull_request", self.text)

    def test_no_read_only_plan_branch_remains(self):
        self.assertNotIn("READ_ONLY", self.text)
        self.assertNotIn("lock=false", self.text)


class SplitTrustContractTest(unittest.TestCase):
    """Static guard for the RPL-499 split. Proves the code, not the live IAM state (see README exit gate G5)."""

    ROOT = REPO / "environments" / "dev" / "github-terraform-apply"

    def setUp(self):
        self.main = read(self.ROOT / "main.tf")
        self.variables = read(self.ROOT / "variables.tf")

    def test_split_defaults_to_false(self):
        block = self.variables.split('variable "plan_role_split_enabled" {', 1)[1].split("\n}", 1)[0]
        self.assertIn("default     = false", block)

    def test_split_true_keeps_only_the_apply_subject_in_the_admin_trust(self):
        start = self.main.index("ci_subjects = var.plan_role_split_enabled ? [")
        true_part, rest = self.main[start:].split("] : [", 1)
        false_part = rest.split("]", 1)[0]
        self.assertIn("environment:dev-infra-apply", true_part)
        self.assertNotIn("environment:dev-plan", true_part)
        self.assertIn("environment:dev-infra-apply", false_part)
        self.assertIn("environment:dev-plan", false_part)


class PlanKeyValidationTest(unittest.TestCase):
    """Runs the real key-check line from the apply workflow, so the regex itself is tested, not just its text."""

    def check(self, root, key):
        line = next(
            line.strip()
            for line in read(APPLY).splitlines()
            if line.strip().startswith('[[ "$PLAN_KEY" =~ ')
        )
        script = f"set -euo pipefail\nROOT={root}\n{line}\n"
        return subprocess.run(
            ["bash", "-c", script],
            env={"PLAN_KEY": key, "PATH": os.environ["PATH"]},
            capture_output=True,
            text=True,
            check=False,
        )

    def test_accepts_the_key_the_stage_step_writes(self):
        for root in ("shared", "platform"):
            self.assertEqual(self.check(root, f"plans/{root}/123456789-1.tfplan").returncode, 0, root)

    def test_rejects_keys_outside_the_exact_shape(self):
        bad = [
            "plans/platform/123-1.tfplan",         # wrong root for the input
            "plans/shared/abc-1.tfplan",           # non-numeric run id
            "plans/shared/123-1.tfplan.bak",      # suffix after the extension
            "plans/shared/123-1.tfplanX",         # extension must be the end
            "plans/shared/123-1-x.tfplan",        # extra segment
            "plans/shared/../../123-1.tfplan",    # traversal
            "xplans/shared/123-1.tfplan",         # prefix before the key
            "plans/shared/123.tfplan",            # missing attempt
            "plans/shared/123-1.tfplan/../x",     # traversal after the extension
            "",                                    # empty
        ]
        for key in bad:
            result = self.check("shared", key)
            self.assertEqual(result.returncode, 1, key)
            self.assertIn("Missing or unexpected reviewed plan key", result.stderr, key)


class ChangeDecisionTest(unittest.TestCase):
    """plan_has_changes.sh decides whether the apply job runs. Fail-closed: a bad plan must not look like no changes."""

    def decide(self, plan):
        result = run_has_changes(plan)
        self.assertEqual(result.returncode, 0, result.stderr)
        return result.stdout.strip()

    def test_noop_fixture_has_no_changes(self):
        self.assertEqual(self.decide(json.loads(read(FIXTURES / "plan_noop.json"))), "false")

    def test_update_and_destroy_fixtures_have_changes(self):
        self.assertEqual(self.decide(json.loads(read(FIXTURES / "plan_update.json"))), "true")
        self.assertEqual(self.decide(json.loads(read(FIXTURES / "plan_delete.json"))), "true")
        self.assertEqual(self.decide(json.loads(read(FIXTURES / "plan_replace.json"))), "true")

    def test_read_only_data_actions_are_not_changes(self):
        plan = {"resource_changes": [{"address": "data.aws_x.y", "change": {"actions": ["read"]}}]}
        self.assertEqual(self.decide(plan), "false")

    def test_output_only_change_counts_as_a_change(self):
        plan = {"resource_changes": [], "output_changes": {"url": {"actions": ["update"]}}}
        self.assertEqual(self.decide(plan), "true")

    def test_empty_plan_has_no_changes(self):
        self.assertEqual(self.decide({}), "false")

    def test_moved_only_plan_is_a_change_even_with_no_op_actions(self):
        # A moved block changes state with actions ["no-op"]; it must still reach the gate.
        self.assertEqual(self.decide(json.loads(read(FIXTURES / "plan_moved_only.json"))), "true")

    def test_import_only_plan_is_a_change_even_with_no_op_actions(self):
        self.assertEqual(self.decide(json.loads(read(FIXTURES / "plan_import_only.json"))), "true")

    def test_drift_only_plan_is_intentionally_not_a_change(self):
        # resource_drift is skipped on purpose: drift does not change the plan. See plan_has_changes.sh header.
        self.assertEqual(self.decide(json.loads(read(FIXTURES / "plan_drift_only.json"))), "false")

    def test_invalid_json_fails_closed(self):
        result = run_has_changes("{not json")
        self.assertNotEqual(result.returncode, 0)
        self.assertNotIn(result.stdout.strip(), ("true", "false"))


class CallerChangeGateTest(unittest.TestCase):
    """The apply job runs only when the plan reports changes. The output path runs through the composite action."""

    def test_action_exposes_has_changes_from_the_decision_step(self):
        action = read(ACTION)
        self.assertIn("  has_changes:\n", action)
        self.assertIn("value: ${{ steps.changes.outputs.has_changes }}", action)
        self.assertIn('bash "$GITHUB_WORKSPACE/.github/scripts/plan_has_changes.sh" "$work/plan.json"', action)

    def test_callers_expose_has_changes_and_gate_apply_on_it(self):
        for root, path in CALLERS.items():
            text = read(path)
            plan = jobs(text)["plan"]
            self.assertIn("has_changes: ${{ steps.plan.outputs.has_changes }}", plan, root)
            apply = jobs(text)["apply"]
            self.assertIn("needs.plan.outputs.has_changes == 'true'", apply, root)
            self.assertIn(MAIN_PUSH, apply, root)

    def test_callers_rerun_the_plan_paths_when_the_decision_script_changes(self):
        for root, path in CALLERS.items():
            self.assertIn("'.github/scripts/plan_has_changes.sh'", read(path), root)


class RepositoryWideContractTest(unittest.TestCase):
    """Scans every workflow and action file, so a new workflow cannot quietly add a path to the CI role or the secrets."""

    def test_the_role_variables_are_split_between_the_plan_callers_and_the_apply(self):
        users = {name for name, text in all_workflow_files().items() if ROLE_VAR in text}
        self.assertEqual(users, {".github/workflows/dev-terraform-apply.yml"})
        plan_users = {name for name, text in all_workflow_files().items() if PLAN_ROLE_VAR in text}
        self.assertEqual(
            plan_users,
            {
                ".github/workflows/dev-shared-plan.yml",
                ".github/workflows/dev-platform-plan.yml",
            },
        )

    def test_only_the_plan_callers_read_a_tfvars_secret(self):
        readers = {name for name, text in all_workflow_files().items() if "secrets.DEV_" in text}
        self.assertEqual(
            readers,
            {".github/workflows/dev-shared-plan.yml", ".github/workflows/dev-platform-plan.yml"},
        )
        # Dynamic lookups (secrets[...]) are banned in the DEV Terraform path. The ECS release workflow is out of scope.
        for name, text in dev_files().items():
            if "dev-ecs-release" not in name:
                self.assertNotIn("secrets[", text, name)

    def test_aws_credentials_are_configured_only_in_the_plan_action_and_the_apply(self):
        users = {name for name, text in all_workflow_files().items() if "role-to-assume:" in text}
        self.assertEqual(
            users,
            {
                ".github/actions/dev-terraform-plan/action.yml",
                ".github/workflows/dev-terraform-apply.yml",
                ".github/workflows/dev-ecs-release.yml",
                # RPL-393: the GitHub settings state role. Each such job must be bound to dev-github-settings (next test).
                ".github/workflows/dev-github-settings-plan.yml",
                ".github/workflows/dev-github-settings-apply.yml",
            },
        )

    def test_no_pull_request_trigger_reaches_any_dev_terraform_file(self):
        # Checks the trigger block only: the header comments say "No pull_request trigger" on purpose.
        for name in ("dev-shared-plan.yml", "dev-platform-plan.yml", "dev-terraform-apply.yml"):
            text = read(WORKFLOWS / name)
            trigger = text.split("\non:\n", 1)[1].split("\npermissions:", 1)[0] if "\non:\n" in text else ""
            self.assertNotIn("pull_request", trigger, name)
        self.assertNotIn("pull_request", read(ACTION))

    def test_github_app_secrets_are_read_only_inside_the_approval_environment(self):
        """GH_SETTINGS_ secrets and variables (GitHub App key) may only be read by a job bound to environment dev-github-settings.

        A repository secret is readable by any workflow a same-repository PR adds, so the App key must stay in the environment.
        Every workflow that mentions the prefix must read it only inside such a job, and no other file may mention it.
        """
        env_line = re.compile(r"^    environment: dev-github-settings\s*$", re.M)
        ref = re.compile(r"(?:secrets|vars)\.GH_SETTINGS_")
        mentioning = {name for name, text in all_workflow_files().items() if ref.search(text) or "GH_SETTINGS_" in text}
        self.assertEqual(
            mentioning,
            {".github/workflows/dev-github-settings-plan.yml", ".github/workflows/dev-github-settings-apply.yml"},
        )
        for name in mentioning:
            for job_id, block in jobs(read(REPO / name)).items():
                if "GH_SETTINGS_" in block:
                    self.assertRegex(block, env_line, f"{name}:{job_id} reads GH_SETTINGS_ outside dev-github-settings")

    def test_the_app_environment_is_not_named_by_any_other_workflow(self):
        users = {name for name, text in all_workflow_files().items() if "environment: dev-github-settings" in text}
        self.assertEqual(
            users,
            {".github/workflows/dev-github-settings-plan.yml", ".github/workflows/dev-github-settings-apply.yml"},
        )

    def test_the_github_settings_oidc_role_is_assumed_only_inside_the_approval_environment(self):
        env_line = re.compile(r"^    environment: dev-github-settings\s*$", re.M)
        for name in (".github/workflows/dev-github-settings-plan.yml", ".github/workflows/dev-github-settings-apply.yml"):
            for job_id, block in jobs(read(REPO / name)).items():
                if "role-to-assume:" in block:
                    self.assertRegex(block, env_line, f"{name}:{job_id} assumes an AWS role outside dev-github-settings")
                    self.assertIn("role-to-assume: ${{ vars.GH_SETTINGS_AWS_ROLE_ARN }}", block, f"{name}:{job_id}")

    def test_old_per_purpose_role_variables_and_the_old_reusable_workflow_are_gone(self):
        for name, text in all_workflow_files().items():
            for old in ("DEV_TERRAFORM_PR_PLAN_ROLE_ARN", "DEV_TERRAFORM_PUSH_PLAN_ROLE_ARN", "DEV_TERRAFORM_APPLY_ROLE_ARN", "dev-terraform.yml"):
                self.assertNotIn(old, text, f"{name}: {old}")

    def test_no_read_only_or_lock_free_plan_remains_in_any_dev_file(self):
        for name, text in dev_files().items():
            self.assertNotIn("READ_ONLY", text, name)
            self.assertNotIn("lock=false", text, name)


class RoleSwitchRunbookTest(unittest.TestCase):
    """RPL-499 runbook guards: no automatic restore of the admin trust, and the G2 ARN check never prints the ARN."""

    README = REPO / "environments" / "dev" / "github-terraform-apply" / "README.md"
    # Restore or apply-on-failure wording that must not come back. Checked per line that names plan_role_split_enabled.
    RESTORE_WORDS = re.compile(r"restor|rollback|roll back|apply again|, apply|on fail|apply to", re.I)

    def setUp(self):
        self.readme = read(self.README)

    def test_no_auto_restore_or_apply_on_failure_wording_remains(self):
        for number, line in enumerate(self.readme.splitlines(), 1):
            if "plan_role_split_enabled" in line:
                self.assertIsNone(self.RESTORE_WORDS.search(line), f"README line {number}: {line}")
        for phrase in (
            "set `plan_role_split_enabled = false` and apply again",
            "set `plan_role_split_enabled = false`, apply",
            "This restores the `dev-plan` trust",
            "**Rollback:** set `plan_role_split_enabled",
        ):
            self.assertNotIn(phrase, self.readme)

    def test_failure_path_is_stop_then_cause_then_owner_approval(self):
        self.assertIn("On fail: stop.", self.readme)
        self.assertIn("do not apply any change automatically", self.readme)
        self.assertIn("separate Owner approval", self.readme)
        self.assertIn("no scripted rollback apply", self.readme)

    def test_g2_compares_the_full_arn_privately_and_records_only_match_or_mismatch(self):
        g2 = self.readme.split("- **G2:**", 1)[1].split("- **G3:**", 1)[0]
        self.assertNotIn("compare the role name only", g2)
        self.assertIn('role_out=$(terraform output -raw plan_role_arn)', g2)
        self.assertIn('role_var=$(gh variable get DEV_PLAN_ROLE_ARN', g2)
        self.assertIn('if [[ "$role_out" == "$role_var" ]]; then echo MATCH; else echo MISMATCH; fi', g2)
        self.assertNotRegex(g2, r"echo[^\n]*\$\{?role_(out|var)\b")
        self.assertIn("Do not run it with `set -x`", g2)

    def test_no_workflow_or_action_echoes_a_role_arn(self):
        files = dict(all_workflow_files())
        files[self.README.relative_to(REPO).as_posix()] = self.readme
        pattern = re.compile(r"echo[^\n]*\$\{?(\{\{\s*)?(EXPECTED_ROLE_ARN|CI_ROLE_ARN|role_arn|inputs\.role_arn|role_out|role_var)\b")
        for name, text in files.items():
            self.assertNotRegex(text, pattern, name)
        self.assertIn('echo "Verified assumed role: assumed-role/${expected_role}"', read(ACTION))


CHECKER = HERE / "check_g5_admin_trust.py"
G5_README = REPO / "environments" / "dev" / "github-terraform-apply" / "README.md"
SUB = "repo:ranikun-labs@211108135/platform-infra@1416285118:environment:"
OTHER_REPO_SUB = "repo:ranikun-labs@211108135/other-repo@999:environment:"
EXPECTED_ACCT = "000000000000"
OTHER_ACCT = "111111111111"
PROVIDER = f"arn:aws:iam::{EXPECTED_ACCT}:oidc-provider/token.actions.githubusercontent.com"
ADMIN_ARN = f"arn:aws:iam::{EXPECTED_ACCT}:role/ranikun-dev-terraform-ci"
ADMIN_OLD_ARN = f"arn:aws:iam::{EXPECTED_ACCT}:role/ranikun-dev-terraform-ci-old"
ADMIN_OTHER_ACCT_ARN = f"arn:aws:iam::{OTHER_ACCT}:role/ranikun-dev-terraform-ci"
PLAN_ARN = f"arn:aws:iam::{EXPECTED_ACCT}:role/ranikun-dev-terraform-plan"


def statement(*envs, action="sts:AssumeRoleWithWebIdentity", provider=PROVIDER, aud="sts.amazonaws.com",
              subs=None, operator="StringEquals", effect="Allow"):
    subs = [SUB + e for e in envs] if subs is None else subs
    return {"Effect": effect, "Action": action, "Principal": {"Federated": provider},
            "Condition": {operator: {"token.actions.githubusercontent.com:aud": aud,
                                     "token.actions.githubusercontent.com:sub": subs}}}


def doc(*statements):
    return {"Version": "2012-10-17", "Statement": list(statements)}


def trust_doc(*envs):
    return doc(statement(*envs))


def event(name, arn, subject, err=None, req=True, ident=True):
    ev = {"eventName": name}
    if req:
        ev["requestParameters"] = {"roleArn": arn}
    if ident:
        ev["userIdentity"] = {"type": "WebIdentityUser", "userName": subject}
    if err:
        ev["errorCode"] = err
    return {"CloudTrailEvent": json.dumps(ev)}


def lookup(*events):
    return {"Events": [event(name, arn, SUB + env, err) for name, arn, env, err in events]}


def run_checker(mode, payload, acct=EXPECTED_ACCT):
    """Run the checker with EXPECTED_AWS_ACCOUNT_ID=acct (None = unset). A str payload is sent verbatim."""
    env = {k: v for k, v in os.environ.items() if k != "EXPECTED_AWS_ACCOUNT_ID"}
    if acct is not None:
        env["EXPECTED_AWS_ACCOUNT_ID"] = acct
    text = payload if isinstance(payload, str) else json.dumps(payload)
    return subprocess.run(["python3", "-I", str(CHECKER), mode], input=text, env=env,
                          capture_output=True, text=True, check=False)


def cloudtrail_instruction_ok(text):
    """A G5 CloudTrail instruction is valid only if it filters on AssumeRoleWithWebIdentity AND the admin role."""
    return ("AssumeRoleWithWebIdentity" in text and "ranikun-dev-terraform-ci" in text
            and "roleArn" in text and "check_g5_admin_trust.py cloudtrail" in text)


class G5AdminTrustCheckerTest(unittest.TestCase):
    """RPL-499 G5: live-read checker for the admin trust and admin-role CloudTrail denials."""

    def test_trust_after_split_passes(self):
        r = run_checker("trust", trust_doc("dev-infra-apply"))
        self.assertEqual(r.returncode, 0, r.stdout)
        self.assertEqual(r.stdout.splitlines()[-1], "PASS")

    def test_counterexample_trust_still_containing_dev_plan_fails(self):
        r = run_checker("trust", trust_doc("dev-infra-apply", "dev-plan"))
        self.assertEqual(r.returncode, 1)
        self.assertEqual(r.stdout.splitlines()[-1], "FAIL")

    def test_trust_missing_apply_subject_fails(self):
        self.assertEqual(run_checker("trust", trust_doc()).returncode, 1)

    def test_trust_output_has_no_account_id_or_subject_prefix(self):
        r = run_checker("trust", trust_doc("dev-infra-apply", "dev-plan"))
        self.assertNotIn("000000000000", r.stdout)
        self.assertNotIn("repo:", r.stdout)

    def test_cloudtrail_admin_role_dev_plan_denied_passes(self):
        r = run_checker("cloudtrail", lookup(("AssumeRoleWithWebIdentity", ADMIN_ARN, "dev-plan", "AccessDenied")))
        self.assertEqual((r.returncode, r.stdout.splitlines()[-1]), (0, "PASS"))

    def test_cloudtrail_admin_role_dev_plan_success_fails(self):
        r = run_checker("cloudtrail", lookup(
            ("AssumeRoleWithWebIdentity", ADMIN_ARN, "dev-plan", "AccessDenied"),
            ("AssumeRoleWithWebIdentity", ADMIN_ARN, "dev-plan", None)))
        self.assertEqual((r.returncode, r.stdout.splitlines()[-1]), (1, "FAIL"))

    def test_cloudtrail_denials_on_other_roles_or_subjects_are_not_evidence(self):
        r = run_checker("cloudtrail", lookup(
            ("AssumeRoleWithWebIdentity", PLAN_ARN, "dev-plan", "AccessDenied"),
            ("AssumeRoleWithWebIdentity", ADMIN_ARN, "dev-infra-apply", "AccessDenied"),
            ("AssumeRole", ADMIN_ARN, "dev-plan", "AccessDenied")))
        self.assertEqual((r.returncode, r.stdout.splitlines()[-1]), (2, "NO_EVIDENCE"))

    def test_cloudtrail_success_on_plan_role_does_not_fail_admin_check(self):
        r = run_checker("cloudtrail", lookup(
            ("AssumeRoleWithWebIdentity", PLAN_ARN, "dev-plan", None),
            ("AssumeRoleWithWebIdentity", ADMIN_ARN, "dev-plan", "AccessDenied")))
        self.assertEqual(r.returncode, 0)

    # --- RPL-499 MAJOR-01: exact trust contract (counterexamples must FAIL) ---

    def _assert_trust_fails(self, payload):
        r = run_checker("trust", payload)
        self.assertEqual(r.returncode, 1, r.stdout)
        self.assertEqual(r.stdout.splitlines()[-1], "FAIL")
        self.assertNotIn("000000000000", r.stdout)
        self.assertNotIn("repo:", r.stdout)

    def test_trust_wildcard_sub_next_to_apply_subject_fails(self):
        self._assert_trust_fails(doc(statement(subs=[SUB + "dev-infra-apply", SUB + "*"])))

    def test_trust_wildcard_only_sub_fails(self):
        self._assert_trust_fails(doc(statement(subs=[SUB + "*"])))

    def test_trust_string_like_operator_fails(self):
        self._assert_trust_fails(doc(statement(subs=[SUB + "dev-infra-apply"], operator="StringLike")))

    def test_trust_extra_allow_statement_fails(self):
        self._assert_trust_fails(doc(statement("dev-infra-apply"), statement("dev-infra-apply")))

    def test_trust_deny_statement_fails(self):
        self._assert_trust_fails(doc(statement("dev-infra-apply", effect="Deny")))

    def test_trust_wrong_aud_fails(self):
        self._assert_trust_fails(doc(statement("dev-infra-apply", aud="sts.example.com")))

    def test_trust_wrong_provider_fails(self):
        self._assert_trust_fails(doc(statement(
            "dev-infra-apply", provider="arn:aws:iam::000000000000:oidc-provider/example.com")))

    def test_trust_action_assume_role_fails(self):
        self._assert_trust_fails(doc(statement("dev-infra-apply", action="sts:AssumeRole")))

    def test_trust_sub_for_other_repo_with_apply_environment_fails(self):
        self._assert_trust_fails(doc(statement(subs=[OTHER_REPO_SUB + "dev-infra-apply"])))

    def test_trust_exact_apply_subject_passes_with_real_contract(self):
        r = run_checker("trust", doc(statement("dev-infra-apply")))
        self.assertEqual((r.returncode, r.stdout.splitlines()[-1]), (0, "PASS"))

    # --- RPL-499 MAJOR-01: CloudTrail counterexamples ---

    def test_cloudtrail_similar_role_name_is_not_counted(self):
        r = run_checker("cloudtrail", {"Events": [event(
            "AssumeRoleWithWebIdentity", ADMIN_OLD_ARN, SUB + "dev-plan", "AccessDenied")]})
        self.assertEqual((r.returncode, r.stdout.splitlines()[-1]), (2, "NO_EVIDENCE"))

    def test_cloudtrail_dev_plan_subject_from_other_repo_is_not_counted(self):
        r = run_checker("cloudtrail", {"Events": [event(
            "AssumeRoleWithWebIdentity", ADMIN_ARN, OTHER_REPO_SUB + "dev-plan")]})
        self.assertEqual((r.returncode, r.stdout.splitlines()[-1]), (2, "NO_EVIDENCE"))

    def test_cloudtrail_event_missing_request_parameters_is_not_pass(self):
        r = run_checker("cloudtrail", {"Events": [
            event("AssumeRoleWithWebIdentity", ADMIN_ARN, SUB + "dev-plan", "AccessDenied", req=False),
            event("AssumeRoleWithWebIdentity", ADMIN_ARN, SUB + "dev-plan", "AccessDenied")]})
        self.assertNotEqual(r.returncode, 0)
        self.assertEqual(r.stdout.splitlines()[-1], "UNKNOWN")

    def test_cloudtrail_event_missing_user_identity_is_not_pass(self):
        r = run_checker("cloudtrail", {"Events": [
            event("AssumeRoleWithWebIdentity", ADMIN_ARN, SUB + "dev-plan", "AccessDenied", ident=False)]})
        self.assertNotEqual(r.returncode, 0)
        self.assertEqual(r.stdout.splitlines()[-1], "UNKNOWN")

    def test_cloudtrail_malformed_input_is_not_pass(self):
        r = run_checker("cloudtrail", "{not json")
        self.assertEqual((r.returncode, r.stdout.splitlines()[-1]), (3, "UNKNOWN"))

    def test_cloudtrail_success_on_admin_dev_plan_still_fails_with_unknown_event(self):
        r = run_checker("cloudtrail", {"Events": [
            event("AssumeRoleWithWebIdentity", ADMIN_ARN, SUB + "dev-plan"),
            event("AssumeRoleWithWebIdentity", ADMIN_ARN, SUB + "dev-plan", req=False)]})
        self.assertEqual((r.returncode, r.stdout.splitlines()[-1]), (1, "FAIL"))


    # --- RPL-499 MAJOR-01 residual: account binding (other-account counterexamples must not PASS or FAIL) ---

    def test_trust_provider_of_other_account_fails(self):
        self._assert_trust_fails(doc(statement("dev-infra-apply", provider=(
            f"arn:aws:iam::{OTHER_ACCT}:oidc-provider/token.actions.githubusercontent.com"))))

    def test_cloudtrail_same_name_role_in_other_account_only_is_no_evidence(self):
        r = run_checker("cloudtrail", {"Events": [event(
            "AssumeRoleWithWebIdentity", ADMIN_OTHER_ACCT_ARN, SUB + "dev-plan", "AccessDenied")]})
        self.assertEqual((r.returncode, r.stdout.splitlines()[-1]), (2, "NO_EVIDENCE"))

    def test_cloudtrail_other_account_success_does_not_block_correct_account_denial(self):
        r = run_checker("cloudtrail", {"Events": [
            event("AssumeRoleWithWebIdentity", ADMIN_OTHER_ACCT_ARN, SUB + "dev-plan"),
            event("AssumeRoleWithWebIdentity", ADMIN_ARN, SUB + "dev-plan", "AccessDenied")]})
        self.assertEqual((r.returncode, r.stdout.splitlines()[-1]), (0, "PASS"))
        self.assertIn("events counted: 1", r.stdout)

    def test_caller_account_mismatch_fails(self):
        r = run_checker("caller", {"Account": OTHER_ACCT})
        self.assertEqual((r.returncode, r.stdout.splitlines()[-1]), (1, "FAIL"))
        self.assertNotIn(OTHER_ACCT, r.stdout)
        self.assertNotIn(EXPECTED_ACCT, r.stdout)

    def test_caller_account_match_passes(self):
        r = run_checker("caller", {"Account": EXPECTED_ACCT})
        self.assertEqual((r.returncode, r.stdout.splitlines()[-1]), (0, "PASS"))

    def test_cloudtrail_malformed_subject_on_admin_role_is_unknown(self):
        r = run_checker("cloudtrail", {"Events": [
            event("AssumeRoleWithWebIdentity", ADMIN_ARN, "not-a-github-subject", "AccessDenied")]})
        self.assertEqual((r.returncode, r.stdout.splitlines()[-1]), (3, "UNKNOWN"))

    def test_missing_expected_account_is_unknown_not_pass(self):
        r = run_checker("trust", trust_doc("dev-infra-apply"), acct=None)
        self.assertEqual((r.returncode, r.stdout.splitlines()[-1]), (3, "UNKNOWN"))


class G5RunbookVerificationTest(unittest.TestCase):
    """RPL-499 G5 README: actual trust read and admin-role-scoped CloudTrail check, with explicit pass/fail."""

    def setUp(self):
        text = read(G5_README)
        self.g5 = text.split("**G5 exit gate", 1)[1].split("2. **Plan role still works.**", 1)[0]

    def test_g5_reads_the_live_admin_trust_and_checks_dev_plan_absent(self):
        self.assertIn("aws iam get-role --role-name ranikun-dev-terraform-ci --query Role.AssumeRolePolicyDocument", self.g5)
        self.assertIn("check_g5_admin_trust.py trust", self.g5)
        self.assertIn("`dev-infra-apply` present and `dev-plan` absent", self.g5)
        self.assertIn("`dev-plan` still present", self.g5)

    def test_g5_cloudtrail_instruction_is_scoped_to_admin_role(self):
        lines = [l for l in self.g5.splitlines() if "cloudtrail lookup-events" in l]
        self.assertTrue(lines)
        for line in lines:
            self.assertTrue(cloudtrail_instruction_ok(line + self.g5), line)
        self.assertIn("NO_EVIDENCE` is not a pass", self.g5)
        self.assertIn("ignored", self.g5)

    def test_unscoped_cloudtrail_instruction_is_rejected(self):
        old = ("`aws cloudtrail lookup-events --lookup-attributes AttributeKey=EventName,AttributeValue="
               "AssumeRoleWithWebIdentity --start-time <G5 time>`. Look for `errorCode` `AccessDenied` on the admin role.")
        self.assertFalse(cloudtrail_instruction_ok(old))
        self.assertNotIn("Look for `errorCode` `AccessDenied` on the admin role.", self.g5)

    def test_g5_failure_path_keeps_stop_and_owner_escalation(self):
        self.assertGreaterEqual(self.g5.count("On fail: stop."), 2)
        self.assertNotRegex(self.g5, re.compile(r"plan_role_split_enabled = false", re.I))


class G2SnippetExitStatusTest(unittest.TestCase):
    """RPL-499 MINOR-01: the G2 MATCH check must not report MATCH when a read failed or returned an empty value.

    Runs the README snippet itself with stub `terraform` and `gh` commands. Stub values use a fake ARN.
    """

    ARN = "arn:aws:iam::000000000000:role/ranikun-dev-terraform-plan"

    def setUp(self):
        text = read(RoleSwitchRunbookTest.README)
        g2 = text.split("- **G2:**", 1)[1].split("- **G3:**", 1)[0]
        self.snippet = g2.split("```bash\n", 1)[1].split("```", 1)[0]
        self.tmp = tempfile.TemporaryDirectory()
        for name, body in {
            "terraform": 'if [ "$1" != output ]; then exit 9; fi\nprintf %s "$STUB_TF_OUT"; exit "$STUB_TF_RC"\n',
            "gh": 'printf %s "$STUB_GH_OUT"; exit "$STUB_GH_RC"\n',
        }.items():
            path = Path(self.tmp.name) / name
            path.write_text("#!/bin/bash\n" + body)
            path.chmod(0o755)

    def tearDown(self):
        self.tmp.cleanup()

    def run_snippet(self, tf_out, tf_rc, gh_out, gh_rc):
        env = {"PATH": self.tmp.name + os.pathsep + "/usr/bin:/bin", "STUB_TF_OUT": tf_out, "STUB_TF_RC": str(tf_rc),
               "STUB_GH_OUT": gh_out, "STUB_GH_RC": str(gh_rc), "HOME": self.tmp.name}
        return subprocess.run(["bash", "-c", self.snippet], env=env, capture_output=True, text=True, check=False)

    def assert_no_match(self, r):
        self.assertNotIn("MATCH", r.stdout.replace("MISMATCH", ""))
        self.assertNotEqual(r.returncode, 0)
        self.assertNotIn(self.ARN, r.stdout + r.stderr)

    def test_terraform_output_failure_is_not_match(self):
        self.assert_no_match(self.run_snippet("", 1, self.ARN, 0))

    def test_gh_variable_failure_is_not_match(self):
        self.assert_no_match(self.run_snippet(self.ARN, 0, "", 1))

    def test_both_commands_succeed_with_empty_values_is_not_match(self):
        self.assert_no_match(self.run_snippet("", 0, "", 0))

    def test_one_side_empty_with_success_status_is_not_match(self):
        self.assert_no_match(self.run_snippet(self.ARN, 0, "", 0))

    def test_equal_non_empty_values_report_match(self):
        r = self.run_snippet(self.ARN, 0, self.ARN, 0)
        self.assertEqual((r.returncode, r.stdout.strip()), (0, "MATCH"))

    def test_different_non_empty_values_report_mismatch(self):
        r = self.run_snippet(self.ARN, 0, self.ARN + "x", 0)
        self.assertEqual((r.returncode, r.stdout.strip()), (0, "MISMATCH"))

    def test_snippet_checks_both_exit_statuses_and_non_empty_values_statically(self):
        for token in ("rc_out=$?", "rc_var=$?", "$rc_out -ne 0", "$rc_var -ne 0", '-z "$role_out"', '-z "$role_var"',
                      "exit 1"):
            self.assertIn(token, self.snippet)
        self.assertNotRegex(self.snippet, r"echo[^\n]*\$\{?role_(out|var)\b")


if __name__ == "__main__":
    unittest.main()
