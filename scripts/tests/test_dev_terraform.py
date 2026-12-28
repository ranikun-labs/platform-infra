"""Behavior tests for scripts/dev-terraform with stubbed aws and terraform binaries.

Run: python3 -m unittest scripts/tests/test_dev_terraform.py
Covers the plan -> apply digest handshake, including uppercase digests (the script lowercases them) and the
BSD-compatible chmod call. No AWS or Terraform binary is needed.
"""

import hashlib
import json
import os
import shutil
import stat
import subprocess
import tempfile
import unittest
from pathlib import Path

REPO = Path(__file__).resolve().parents[2]
SCRIPT = REPO / "scripts" / "dev-terraform"
ACCOUNT = "111122223333"
ROLE = "example-dev-plan-role"

AWS_STUB = """#!/bin/sh
printf '%s\\t%s\\n' '{account}' 'arn:aws:sts::{account}:assumed-role/{role}/session'
"""

TERRAFORM_STUB = """#!/bin/sh
# Records every invocation; on plan writes the -out file; on show -json prints $STUB_SHOW_JSON; on apply succeeds.
echo "$@" >> "$STUB_LOG"
case " $* " in
  *" plan "*)
    for a in "$@"; do case "$a" in -out=*) printf 'fake-plan-bytes' > "${a#-out=}" ;; esac; done ;;
  *" show "*) cat "$STUB_SHOW_JSON" ;;
esac
exit 0
"""

# Plan JSON shapes for the destroy gate. Only action names and addresses matter; values are never printed.
NOOP_PLAN = {"resource_changes": []}
UPDATE_PLAN = {"resource_changes": [{"address": "aws_lambda_function.identity", "type": "aws_lambda_function",
                                     "change": {"actions": ["update"], "before": {"memory_size": 256}, "after": {"memory_size": 7319}}}]}
DELETE_PLAN = {"resource_changes": [{"address": "aws_lambda_function.identity", "type": "aws_lambda_function",
                                     "change": {"actions": ["delete"], "before": {"memory_size": 256}, "after": None}}]}
ROUTE = 'aws_apigatewayv2_route.identity["ANY /{proxy+}"]'
APPROVAL = "RPL-450"
ALLOWED_ROUTE_DELETE_PLAN = {"resource_changes": [{"address": ROUTE, "type": "aws_apigatewayv2_route",
                                                   "change": {"actions": ["delete"], "before": {"route_key": "ANY /{proxy+}"}, "after": None}}]}
ALLOWED_ROUTE_PLUS_LAMBDA_DELETE_PLAN = {"resource_changes": ALLOWED_ROUTE_DELETE_PLAN["resource_changes"] + DELETE_PLAN["resource_changes"]}
REPLACE_PLAN = {"resource_changes": [{"address": "aws_dynamodb_table.identity", "type": "aws_dynamodb_table",
                                      "change": {"actions": ["delete", "create"], "before": {"name": "old"}, "after": {"name": "new"}}}]}


class DevTerraformScriptTest(unittest.TestCase):
    def setUp(self):
        self.tmp = Path(tempfile.mkdtemp(prefix="dev-terraform-test-"))
        self.bin = self.tmp / "bin"
        self.bin.mkdir()
        self.log = self.tmp / "stub.log"
        self.plans = self.tmp / "plans"
        self.plans.mkdir()
        (self.bin / "aws").write_text(AWS_STUB.format(account=ACCOUNT, role=ROLE))
        (self.bin / "terraform").write_text(TERRAFORM_STUB)
        self.show_json = self.tmp / "show.json"
        self.show_json.write_text(json.dumps(NOOP_PLAN))
        for name in ("aws", "terraform"):
            (self.bin / name).chmod(0o755)
        self.env = {
            **{k: v for k, v in os.environ.items() if k not in ("TF_CLI_ARGS",)},
            "PATH": f"{self.bin}{os.pathsep}{os.environ['PATH']}",
            "DEV_AWS_ACCOUNT_ID": ACCOUNT,
            "DEV_AWS_ROLE_NAME": ROLE,
            "DEV_STATE_BUCKET": "example-state-bucket",
            "DEV_STATE_REGION": "ap-northeast-2",
            "STUB_LOG": str(self.log),
            "STUB_SHOW_JSON": str(self.show_json),
            "DEV_TERRAFORM_AUDIT_LOG": str(self.tmp / "audit.jsonl"),
        }

    def test_plan_passes_committed_pinned_vars_last(self):
        # platform has a committed dev-pinned.tfvars; it must be the last -var-file on the plan command line.
        plan = self.plans / "platform.tfplan"
        self.assertEqual(self.run_script("plan", "platform", str(plan)).returncode, 0)
        plan_line = [line for line in self.log.read_text().splitlines() if " plan " in f" {line} "][-1]
        self.assertIn("dev-pinned.tfvars", plan_line)
        self.assertTrue(plan_line.rstrip().endswith("-out=" + str(plan)))
        self.assertRegex(plan_line, r"-var-file=\S*dev-pinned\.tfvars -out=")

    def test_identity_lambda_is_an_allowed_root_and_plans_without_pinned_vars(self):
        plan = self.plans / "identity.tfplan"
        result = self.run_script("plan", "identity-lambda", str(plan))
        self.assertEqual(result.returncode, 0, result.stderr)
        lines = self.log.read_text().splitlines()
        plan_line = [line for line in lines if " plan " in f" {line} "][-1]
        self.assertIn("environments/dev/identity-lambda", plan_line)
        self.assertNotIn("-var-file=", plan_line)
        self.assertTrue((self.plans / "identity.tfplan.dev-context").is_file())

    def test_devai_alarms_is_an_allowed_root(self):
        plan = self.plans / "alarms.tfplan"
        result = self.run_script("plan", "devai-alarms", str(plan))
        self.assertEqual(result.returncode, 0, result.stderr)
        plan_line = [line for line in self.log.read_text().splitlines() if " plan " in f" {line} "][-1]
        self.assertIn("environments/dev/devai-alarms", plan_line)

    def test_operator_audit_is_an_allowed_root(self):
        plan = self.plans / "audit.tfplan"
        result = self.run_script("plan", "operator-audit", str(plan))
        self.assertEqual(result.returncode, 0, result.stderr)
        plan_line = [line for line in self.log.read_text().splitlines() if " plan " in f" {line} "][-1]
        self.assertIn("environments/dev/operator-audit", plan_line)

    def test_document_hub_is_an_allowed_root_and_plans_and_applies(self):
        plan = self.plans / "document-hub.tfplan"
        result = self.run_script("plan", "document-hub", str(plan))
        self.assertEqual(result.returncode, 0, result.stderr)
        plan_line = [line for line in self.log.read_text().splitlines() if " plan " in f" {line} "][-1]
        self.assertIn("environments/dev/document-hub", plan_line)
        self.assertNotIn("-var-file=", plan_line)
        digest = hashlib.sha256(b"fake-plan-bytes").hexdigest()
        apply = self.run_script("apply", "document-hub", str(plan), digest)
        self.assertEqual(apply.returncode, 0, apply.stderr)
        self.assertTrue(self.applied())

    def test_release_boundaries_stays_rejected_as_a_trust_root(self):
        # docs/decisions/0003 section 7: release-boundaries is a trust root with its own CI path, not a local-tool root.
        result = self.run_script("plan", "release-boundaries", str(self.plans / "rb.tfplan"))
        self.assertEqual(result.returncode, 2)
        self.assertIn("Usage:", result.stderr)
        self.assertFalse(self.log.exists())

    def test_similar_root_names_are_rejected_before_any_terraform_call(self):
        for root in ("document-hub2", "document_hub", "document-hub-x", "document-hub/..", "document-hub/", "Document-Hub"):
            with self.subTest(root=root):
                result = self.run_script("plan", root, str(self.plans / "x.tfplan"))
                self.assertEqual(result.returncode, 2)
                self.assertIn("Usage:", result.stderr)
                self.assertFalse(self.log.exists())

    def test_unknown_root_is_rejected_before_any_terraform_call(self):
        for root in ("identity", "identity-lambda/..", "github-terraform-apply"):
            with self.subTest(root=root):
                result = self.run_script("plan", root, str(self.plans / "x.tfplan"))
                self.assertEqual(result.returncode, 2)
                self.assertIn("Usage:", result.stderr)
                self.assertFalse(self.log.exists())

    def test_delete_in_identity_lambda_plan_is_blocked_and_plan_removed(self):
        self.show_json.write_text(json.dumps(DELETE_PLAN))
        plan = self.plans / "identity.tfplan"
        result = self.run_script("plan", "identity-lambda", str(plan))
        self.assertEqual(result.returncode, 1, result.stderr)
        self.assertIn("Blocked: plan deletes or replaces 1", result.stderr)
        self.assertFalse(plan.exists())
        self.assertFalse((self.plans / "identity.tfplan.dev-context").exists())

    def test_replace_in_identity_lambda_plan_is_blocked(self):
        self.show_json.write_text(json.dumps(REPLACE_PLAN))
        plan = self.plans / "identity.tfplan"
        result = self.run_script("plan", "identity-lambda", str(plan))
        self.assertEqual(result.returncode, 1, result.stderr)
        self.assertFalse(plan.exists())
        self.assertFalse((self.plans / "identity.tfplan.dev-context").exists())

    def test_in_place_update_plan_is_allowed_and_no_values_are_printed(self):
        self.show_json.write_text(json.dumps(UPDATE_PLAN))
        plan = self.plans / "identity.tfplan"
        result = self.run_script("plan", "identity-lambda", str(plan))
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("aws_lambda_function.identity | update", result.stdout)
        self.assertNotIn("7319", result.stdout + result.stderr)
        self.assertTrue((self.plans / "identity.tfplan.dev-context").is_file())

    def test_allowance_for_an_exact_delete_is_recorded_and_applied_after_a_gate_recheck(self):
        self.show_json.write_text(json.dumps(ALLOWED_ROUTE_DELETE_PLAN))
        plan = self.plans / "identity.tfplan"
        result = self.run_script("plan", "identity-lambda", str(plan), "--allow-delete-address", ROUTE, "--approval-ref", APPROVAL)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn(f"Allowed delete address: {ROUTE}", result.stdout)
        digest = hashlib.sha256(b"fake-plan-bytes").hexdigest()
        context = (self.plans / "identity.tfplan.dev-context").read_text().splitlines()
        self.assertEqual(context[-3], digest)
        self.assertEqual(context[-2], f"allow-delete-address {ROUTE}")
        self.assertEqual(context[-1], f"approval-ref {APPROVAL}")
        apply = self.run_script("apply", "identity-lambda", str(plan), digest)
        self.assertEqual(apply.returncode, 0, apply.stderr)
        self.assertTrue(self.applied())

    def test_allowance_for_an_address_missing_from_the_plan_fails_and_removes_the_plan(self):
        self.show_json.write_text(json.dumps(DELETE_PLAN))
        plan = self.plans / "identity.tfplan"
        result = self.run_script("plan", "identity-lambda", str(plan), "--allow-delete-address", ROUTE, "--approval-ref", APPROVAL)
        self.assertEqual(result.returncode, 1, result.stderr)
        self.assertFalse(plan.exists())
        self.assertFalse((self.plans / "identity.tfplan.dev-context").exists())

    def test_allowance_does_not_cover_an_extra_delete_in_the_same_plan(self):
        self.show_json.write_text(json.dumps(ALLOWED_ROUTE_PLUS_LAMBDA_DELETE_PLAN))
        plan = self.plans / "identity.tfplan"
        result = self.run_script("plan", "identity-lambda", str(plan), "--allow-delete-address", ROUTE, "--approval-ref", APPROVAL)
        self.assertEqual(result.returncode, 1)
        self.assertFalse(plan.exists())

    def test_wildcard_or_missing_value_is_rejected_before_any_terraform_call(self):
        for args in (["--allow-delete-address", 'aws_apigatewayv2_route.identity[*]'], ["--allow-delete-address"], ["--allow-something", ROUTE]):
            with self.subTest(args=args):
                result = self.run_script("plan", "identity-lambda", str(self.plans / "x.tfplan"), *args)
                self.assertNotEqual(result.returncode, 0)
                self.assertFalse(self.log.exists())

    def test_apply_refuses_a_context_with_an_unrecognized_extra_line(self):
        self.show_json.write_text(json.dumps(ALLOWED_ROUTE_DELETE_PLAN))
        plan = self.plans / "identity.tfplan"
        self.assertEqual(self.run_script("plan", "identity-lambda", str(plan), "--allow-delete-address", ROUTE, "--approval-ref", APPROVAL).returncode, 0)
        context = self.plans / "identity.tfplan.dev-context"
        context.write_text(context.read_text() + "extra-line\n")
        digest = hashlib.sha256(b"fake-plan-bytes").hexdigest()
        result = self.run_script("apply", "identity-lambda", str(plan), digest)
        self.assertEqual(result.returncode, 1)
        self.assertFalse(self.applied())

    def test_apply_regates_the_reviewed_bytes_and_blocks_a_plan_that_gained_a_delete(self):
        self.show_json.write_text(json.dumps(ALLOWED_ROUTE_DELETE_PLAN))
        plan = self.plans / "identity.tfplan"
        self.assertEqual(self.run_script("plan", "identity-lambda", str(plan), "--allow-delete-address", ROUTE, "--approval-ref", APPROVAL).returncode, 0)
        self.show_json.write_text(json.dumps(ALLOWED_ROUTE_PLUS_LAMBDA_DELETE_PLAN))
        digest = hashlib.sha256(b"fake-plan-bytes").hexdigest()
        result = self.run_script("apply", "identity-lambda", str(plan), digest)
        self.assertEqual(result.returncode, 1, result.stderr)
        self.assertFalse(self.applied())

    def test_allowance_without_approval_ref_fails_before_any_terraform_call(self):
        plan = self.plans / "identity.tfplan"
        result = self.run_script("plan", "identity-lambda", str(plan), "--allow-delete-address", ROUTE)
        self.assertEqual(result.returncode, 2)
        self.assertFalse(self.log.exists())
        self.assertFalse(plan.exists())

    def test_approval_ref_without_an_allowance_is_rejected(self):
        result = self.run_script("plan", "identity-lambda", str(self.plans / "identity.tfplan"), "--approval-ref", APPROVAL)
        self.assertEqual(result.returncode, 2)
        self.assertFalse(self.log.exists())

    def test_apply_rejects_a_context_whose_address_list_no_longer_matches_the_plan(self):
        self.show_json.write_text(json.dumps(ALLOWED_ROUTE_DELETE_PLAN))
        plan = self.plans / "identity.tfplan"
        self.assertEqual(self.run_script("plan", "identity-lambda", str(plan), "--allow-delete-address", ROUTE, "--approval-ref", APPROVAL).returncode, 0)
        context = self.plans / "identity.tfplan.dev-context"
        context.write_text(context.read_text().replace(ROUTE, 'aws_apigatewayv2_route.identity["ANY /other"]'))
        digest = hashlib.sha256(b"fake-plan-bytes").hexdigest()
        result = self.run_script("apply", "identity-lambda", str(plan), digest)
        self.assertEqual(result.returncode, 1)
        self.assertIn("not a planned delete-only change", result.stderr)
        self.assertFalse(self.applied())

    def test_audit_line_records_root_addresses_approval_and_digest_without_account(self):
        self.show_json.write_text(json.dumps(ALLOWED_ROUTE_DELETE_PLAN))
        plan = self.plans / "identity.tfplan"
        self.assertEqual(self.run_script("plan", "identity-lambda", str(plan), "--allow-delete-address", ROUTE, "--approval-ref", APPROVAL).returncode, 0)
        digest = hashlib.sha256(b"fake-plan-bytes").hexdigest()
        self.assertEqual(self.run_script("apply", "identity-lambda", str(plan), digest).returncode, 0)
        records = [json.loads(line) for line in (self.tmp / "audit.jsonl").read_text().splitlines()]
        self.assertEqual([r["result"] for r in records], ["planned", "apply-requested", "applied"])
        self.assertEqual(records[0]["allow_delete_addresses"], [ROUTE])
        self.assertEqual(records[0]["approval_ref"], APPROVAL)
        self.assertEqual(records[0]["plan_sha256"], digest)
        self.assertEqual(records[0]["root"], "identity-lambda")
        self.assertNotIn(ACCOUNT, (self.tmp / "audit.jsonl").read_text())

    def test_audit_log_inside_the_repository_is_refused(self):
        env = {**self.env, "DEV_TERRAFORM_AUDIT_LOG": str(REPO / "audit-test.jsonl")}
        result = subprocess.run(["bash", str(SCRIPT), "plan", "shared", str(self.plans / "s.tfplan")], env=env, capture_output=True, text=True)
        self.assertEqual(result.returncode, 2)
        self.assertFalse((REPO / "audit-test.jsonl").exists())

    def test_option_like_address_is_rejected_by_the_wrapper_before_terraform(self):
        for bad in ("-e", "--jsonargs"):
            with self.subTest(address=bad):
                result = self.run_script("plan", "identity-lambda", str(self.plans / "x.tfplan"), "--allow-delete-address", bad, "--approval-ref", APPROVAL)
                self.assertEqual(result.returncode, 2)
                self.assertFalse(self.log.exists())

    def test_apply_rejects_a_delete_plan_when_the_allowance_lines_are_removed_from_the_context(self):
        self.show_json.write_text(json.dumps(ALLOWED_ROUTE_DELETE_PLAN))
        plan = self.plans / "identity.tfplan"
        self.assertEqual(self.run_script("plan", "identity-lambda", str(plan), "--allow-delete-address", ROUTE, "--approval-ref", APPROVAL).returncode, 0)
        context = self.plans / "identity.tfplan.dev-context"
        base = context.read_text().splitlines()[:6]
        context.write_text("\n".join(base) + "\n")
        digest = hashlib.sha256(b"fake-plan-bytes").hexdigest()
        result = self.run_script("apply", "identity-lambda", str(plan), digest)
        self.assertEqual(result.returncode, 1, result.stderr)
        self.assertIn("Reviewed plan does not pass the destroy gate", result.stderr)
        self.assertFalse(self.applied())

    def applied(self):
        return any(" apply " in f" {line} " for line in self.log.read_text().splitlines())

    def run_script(self, *args):
        return subprocess.run(
            ["bash", str(SCRIPT), *args], env=self.env, capture_output=True, text=True
        )

    def test_plan_records_context_with_sha256_and_private_mode(self):
        plan = self.plans / "shared.tfplan"
        result = self.run_script("plan", "shared", str(plan))
        self.assertEqual(result.returncode, 0, result.stderr)
        expected = hashlib.sha256(b"fake-plan-bytes").hexdigest()
        self.assertIn(expected, result.stdout)
        context = (self.plans / "shared.tfplan.dev-context").read_text().splitlines()
        self.assertEqual(context[-1], expected)
        if os.name == "posix":
            self.assertEqual(stat.S_IMODE(plan.stat().st_mode), 0o600)

    def test_apply_accepts_uppercase_reviewed_digest(self):
        plan = self.plans / "shared.tfplan"
        self.assertEqual(self.run_script("plan", "shared", str(plan)).returncode, 0)
        digest = hashlib.sha256(b"fake-plan-bytes").hexdigest().upper()
        result = self.run_script("apply", "shared", str(plan), digest)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("apply", self.log.read_text())

    def test_apply_rejects_mismatched_digest(self):
        plan = self.plans / "shared.tfplan"
        self.assertEqual(self.run_script("plan", "shared", str(plan)).returncode, 0)
        wrong = "0" * 64
        result = self.run_script("apply", "shared", str(plan), wrong)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("Plan context does not match", result.stderr)


    def test_shasum_fallback_when_sha256sum_is_absent(self):
        # Force the macOS path: a PATH with shasum but no sha256sum. Only the tools the script needs are linked.
        shasum = shutil.which("shasum")
        if shasum is None:
            self.skipTest("shasum is not installed (Linux without perl shasum)")
        fallback = self.tmp / "fallback-bin"
        fallback.mkdir()
        for tool in ("bash", "dirname", "basename", "mktemp", "cat", "cp", "rm", "chmod", "tr", "mkdir", "jq"):
            found = shutil.which(tool)
            self.assertIsNotNone(found, tool)
            (fallback / tool).symlink_to(found)
        (fallback / "shasum").symlink_to(shasum)
        for name in ("aws", "terraform"):
            (fallback / name).write_text((self.bin / name).read_text())
            (fallback / name).chmod(0o755)
        self.assertIsNone(shutil.which("sha256sum", path=str(fallback)))
        env = {**self.env, "PATH": str(fallback)}
        plan = self.plans / "shared.tfplan"
        result = subprocess.run(["bash", str(SCRIPT), "plan", "shared", str(plan)], env=env, capture_output=True, text=True)
        self.assertEqual(result.returncode, 0, result.stderr)
        expected = hashlib.sha256(b"fake-plan-bytes").hexdigest()
        self.assertIn(expected, result.stdout)
        self.assertEqual((self.plans / "shared.tfplan.dev-context").read_text().splitlines()[-1], expected)


if __name__ == "__main__":
    unittest.main()
