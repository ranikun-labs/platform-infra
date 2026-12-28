"""Contract tests for the rendered DEV CI role trust document.

Input: environments/dev/github-terraform-apply/tests/rendered/ci_trust.json, rendered by Terraform from main.tf
(see render_bootstrap_policies.py). Checked in so CI can verify the trust without AWS credentials.
Re-render after changing main.tf.

Run: python3 -m unittest discover -s .github/scripts -p 'test_bootstrap_policies.py' -v
"""

import fnmatch
import json
import re
import unittest
from pathlib import Path

RENDERED = Path(__file__).resolve().parents[2] / "environments" / "dev" / "github-terraform-apply" / "tests" / "rendered"
PROVIDER = "arn:aws:iam::123456789012:oidc-provider/token.actions.githubusercontent.com"
PREFIX = "repo:ranikun-labs@211108135/platform-infra@1416285118:environment:"
EXPECTED_SUBS = sorted([PREFIX + "dev-infra-apply", PREFIX + "dev-plan"])


def load_trust():
    return json.loads((RENDERED / "ci_trust.json").read_text())


class CiRoleTrustTest(unittest.TestCase):
    def setUp(self):
        self.doc = load_trust()
        self.assertEqual(len(self.doc["Statement"]), 1)
        self.st = self.doc["Statement"][0]

    def test_single_allow_for_web_identity_from_the_existing_github_provider(self):
        self.assertEqual(self.st["Effect"], "Allow")
        self.assertEqual(self.st["Action"], "sts:AssumeRoleWithWebIdentity")
        self.assertEqual(self.st["Principal"], {"Federated": PROVIDER})

    def test_audience_is_sts(self):
        cond = self.st["Condition"]["StringEquals"]
        self.assertEqual(cond["token.actions.githubusercontent.com:aud"], "sts.amazonaws.com")

    def test_subjects_are_exactly_the_three_environments_of_this_repository(self):
        subs = self.st["Condition"]["StringEquals"]["token.actions.githubusercontent.com:sub"]
        self.assertEqual(sorted(subs), EXPECTED_SUBS)

    def test_pull_request_environment_is_not_trusted(self):
        # 2026-12-08 C안: PR runs get no AWS credentials, so dev-plan-pr must not be able to assume the admin role.
        subs = self.st["Condition"]["StringEquals"]["token.actions.githubusercontent.com:sub"]
        self.assertFalse(any(sub.endswith(":environment:dev-plan-pr") for sub in subs), subs)
        self.assertEqual(len(subs), 2)

    def test_no_wildcard_in_any_subject(self):
        subs = self.st["Condition"]["StringEquals"]["token.actions.githubusercontent.com:sub"]
        for sub in subs:
            self.assertNotIn("*", sub)

    def test_no_other_repository_or_unexpected_environment_can_assume_the_role(self):
        subs = self.st["Condition"]["StringEquals"]["token.actions.githubusercontent.com:sub"]
        for sub in subs:
            self.assertTrue(sub.startswith(PREFIX), sub)

    def test_no_ref_condition_is_used(self):
        self.assertNotIn("token.actions.githubusercontent.com:ref", json.dumps(self.doc))

    def test_only_string_equals_condition_operator(self):
        self.assertEqual(sorted(self.st["Condition"].keys()), ["StringEquals"])




SETTINGS_KEY = "dev/github-repo-settings/terraform.tfstate"
PLAN_PREFIX = "plans/github-settings/"  # platform-infra#68: approved settings plan files (Put and Get only)
SETTINGS_BUCKET_ARN = "arn:aws:s3:::ranikun-dev-tfstate-123456789012"
SETTINGS_SUB = PREFIX + "dev-github-settings"


def as_list(value):
    return value if isinstance(value, list) else [value]


def load_fixture(name):
    return json.loads((RENDERED / f"{name}.json").read_text())


class GitHubSettingsRoleTrustTest(unittest.TestCase):
    """RPL-393 F2: the role used by the GitHub repo settings workflows. Trust is the one environment, nothing else."""

    def setUp(self):
        self.doc = load_fixture("github_settings_trust")
        self.assertEqual(len(self.doc["Statement"]), 1)
        self.st = self.doc["Statement"][0]

    def test_subject_is_exactly_the_dev_github_settings_environment(self):
        subs = self.st["Condition"]["StringEquals"]["token.actions.githubusercontent.com:sub"]
        # Terraform renders a one-element list as a plain string.
        self.assertEqual([subs] if isinstance(subs, str) else subs, [SETTINGS_SUB])

    def test_subject_has_no_wildcard_and_no_branch_or_ref_condition(self):
        text = json.dumps(self.doc)
        self.assertNotIn("*", SETTINGS_SUB)
        self.assertNotIn("token.actions.githubusercontent.com:ref", text)
        self.assertNotIn("token.actions.githubusercontent.com:sub\": \"repo:ranikun-labs/", text)

    def test_web_identity_from_the_existing_provider_with_sts_audience(self):
        self.assertEqual(self.st["Action"], "sts:AssumeRoleWithWebIdentity")
        self.assertEqual(self.st["Principal"], {"Federated": PROVIDER})
        self.assertEqual(
            self.st["Condition"]["StringEquals"]["token.actions.githubusercontent.com:aud"], "sts.amazonaws.com"
        )


class GitHubSettingsRoleStateScopeTest(unittest.TestCase):
    """The state role may touch only the state object and its lock. Nothing else in the bucket, no other service."""

    def setUp(self):
        self.doc = load_fixture("github_settings_state")
        self.statements = {st["Sid"]: st for st in self.doc["Statement"]}

    def test_object_statement_is_exactly_the_state_key_and_its_lock(self):
        st = self.statements["StateObjectAndLock"]
        self.assertEqual(
            sorted(st["Resource"]),
            sorted([f"{SETTINGS_BUCKET_ARN}/{SETTINGS_KEY}", f"{SETTINGS_BUCKET_ARN}/{SETTINGS_KEY}.tflock"]),
        )
        self.assertEqual(sorted(st["Action"]), ["s3:GetObject", "s3:PutObject"])

    def test_delete_is_granted_on_the_lock_object_only(self):
        # RPL-402 N2: the state object must never be deletable by this role; only the lock is removed on unlock.
        st = self.statements["DeleteOwnLockOnly"]
        # Terraform renders a one-element list as a plain string.
        self.assertEqual(as_list(st["Action"]), ["s3:DeleteObject"])
        self.assertEqual(as_list(st["Resource"]), [f"{SETTINGS_BUCKET_ARN}/{SETTINGS_KEY}.tflock"])
        for other in self.doc["Statement"]:
            if other["Sid"] == "DeleteOwnLockOnly":
                continue
            self.assertNotIn("s3:DeleteObject", as_list(other["Action"]), other["Sid"])

    def test_list_is_limited_to_the_prefix_by_condition(self):
        st = self.statements["ListOwnPrefixOnly"]
        self.assertEqual(st["Action"], "s3:ListBucket")
        self.assertEqual(st["Resource"], SETTINGS_BUCKET_ARN)
        prefixes = st["Condition"]["StringLike"]["s3:prefix"]
        self.assertTrue(prefixes)
        for prefix in prefixes:
            self.assertTrue(prefix.startswith("dev/github-repo-settings"), prefix)

    def test_no_resource_is_a_wildcard_or_leaves_the_bucket(self):
        # The two allowed wildcards: the state prefix (ListBucket condition) and the settings plan prefix (plans/github-settings/*).
        allowed_wildcards = (
            f"{SETTINGS_BUCKET_ARN}/dev/github-repo-settings/*",
            f"{SETTINGS_BUCKET_ARN}/{PLAN_PREFIX}*",
        )
        for st in self.doc["Statement"]:
            resources = st["Resource"] if isinstance(st["Resource"], list) else [st["Resource"]]
            for resource in resources:
                self.assertTrue(resource.startswith(SETTINGS_BUCKET_ARN), resource)
                rest = resource
                for wildcard in allowed_wildcards:
                    rest = rest.replace(wildcard, "")
                self.assertNotIn("*", rest, resource)

    def test_no_kms_or_iam_or_other_service_is_granted(self):
        text = json.dumps(self.doc)
        for forbidden in ("kms:", "iam:", "sts:", "ec2:", "ecs:", "rds:", "s3:*", "s3:Delete*", "s3:Put*"):
            self.assertNotIn(forbidden, text)

    def test_settings_plan_statement_is_a_single_sid_limited_to_the_plans_prefix(self):
        sids = [st["Sid"] for st in self.doc["Statement"]]
        self.assertEqual(sids.count("GithubSettingsPlanObjects"), 1, sids)
        self.assertEqual(sorted(sids), sorted(["StateObjectAndLock", "DeleteOwnLockOnly", "ListOwnPrefixOnly", "GithubSettingsPlanObjects"]))

    def test_settings_plan_statement_grants_put_and_get_only_on_plans_github_settings(self):
        st = self.statements["GithubSettingsPlanObjects"]
        self.assertEqual(st["Effect"], "Allow")
        self.assertEqual(sorted(as_list(st["Action"])), ["s3:GetObject", "s3:PutObject"])
        self.assertEqual(as_list(st["Resource"]), [f"{SETTINGS_BUCKET_ARN}/{PLAN_PREFIX}*"])
        # SSE-S3 bucket: no KMS and no SSE condition is added (the existing statements have none either).
        self.assertNotIn("Condition", st)

    def test_settings_plan_statement_has_no_delete_or_list_action(self):
        st = self.statements["GithubSettingsPlanObjects"]
        for action in as_list(st["Action"]):
            self.assertNotIn(action, ("s3:DeleteObject", "s3:ListBucket"))
            self.assertFalse(action.startswith(("s3:Delete", "s3:List")), action)

    def test_plans_prefix_is_not_granted_by_any_other_statement(self):
        for st in self.doc["Statement"]:
            if st["Sid"] == "GithubSettingsPlanObjects":
                continue
            resources = as_list(st["Resource"])
            for resource in resources:
                self.assertNotIn(PLAN_PREFIX, resource, st["Sid"])


# ---- RPL-404: permissions boundary of the CI role --------------------------------------------------------------------
# The boundary caps the CI role (AdministratorAccess ∩ boundary). Checked against the rendered document only.
ACCOUNT = "123456789012"
CI_ROLE_ARN = f"arn:aws:iam::{ACCOUNT}:role/ranikun-dev-terraform-ci"
SSM_PARAMETER_ARN = f"arn:aws:ssm:ap-northeast-2:{ACCOUNT}:parameter"
DEV_BOUNDARY_POLICIES = f"arn:aws:iam::{ACCOUNT}:policy/dev-boundary/*"
CI_BOUNDARY_POLICIES = f"arn:aws:iam::{ACCOUNT}:policy/ci-boundary/*"  # RPL-404 MAJOR-3: the CI boundary path
POLICY_EDIT_ACTIONS = sorted([
    "iam:CreatePolicy",
    "iam:CreatePolicyVersion",
    "iam:DeletePolicy",
    "iam:DeletePolicyVersion",
    "iam:SetDefaultPolicyVersion",
    "iam:TagPolicy",
    "iam:UntagPolicy",
])
SELF_ROLE_ACTIONS = sorted([
    "iam:AttachRolePolicy",
    "iam:DeleteRolePermissionsBoundary",
    "iam:DeleteRolePolicy",
    "iam:DetachRolePolicy",
    "iam:PutRolePermissionsBoundary",
    "iam:PutRolePolicy",
    "iam:UpdateAssumeRolePolicy",
])


def as_list(value):
    return value if isinstance(value, list) else [value]


class CiRoleBoundaryTest(unittest.TestCase):
    def setUp(self):
        self.doc = load_fixture("ci_boundary")
        self.statements = {st["Sid"]: st for st in self.doc["Statement"]}

    def test_upper_bound_allows_everything_so_admin_plans_are_not_narrowed(self):
        st = self.statements["UpperBoundAllowAll"]
        self.assertEqual(st["Effect"], "Allow")
        self.assertEqual(st["Action"], "*")
        self.assertEqual(st["Resource"], "*")

    def test_only_allow_statement_is_the_upper_bound(self):
        allows = [st for st in self.doc["Statement"] if st["Effect"] == "Allow"]
        self.assertEqual([st["Sid"] for st in allows], ["UpperBoundAllowAll"])

    def test_policy_edits_are_denied_on_dev_boundary_and_ci_boundary_paths(self):
        st = self.statements["DenyBoundaryPolicyEdits"]
        self.assertEqual(st["Effect"], "Deny")
        self.assertEqual(sorted(as_list(st["Action"])), POLICY_EDIT_ACTIONS)
        self.assertEqual(sorted(as_list(st["Resource"])), sorted([DEV_BOUNDARY_POLICIES, CI_BOUNDARY_POLICIES]))

    def test_the_boundary_itself_sits_on_the_denied_ci_boundary_path(self):
        # Keeps the self-protection true: if the boundary moves off this path, the Deny above no longer covers it.
        self.assertIn(CI_BOUNDARY_POLICIES, as_list(self.statements["DenyBoundaryPolicyEdits"]["Resource"]))
        self.assertTrue(CI_BOUNDARY_POLICIES.startswith(f"arn:aws:iam::{ACCOUNT}:policy/ci-boundary/"))

    def test_self_role_boundary_trust_and_policy_edits_are_denied_on_the_ci_role_only(self):
        st = self.statements["DenySelfRoleBoundaryAndPolicyEdits"]
        self.assertEqual(st["Effect"], "Deny")
        self.assertEqual(sorted(as_list(st["Action"])), SELF_ROLE_ACTIONS)
        self.assertEqual(as_list(st["Resource"]), [CI_ROLE_ARN])

    def test_no_wildcard_resource_in_any_deny(self):
        for st in self.doc["Statement"]:
            if st["Effect"] != "Deny":
                continue
            for resource in as_list(st["Resource"]):
                self.assertNotEqual(resource, "*")
                self.assertTrue(resource.startswith((f"arn:aws:iam::{ACCOUNT}:", SSM_PARAMETER_ARN)), resource)

    def test_runtime_parameter_reads_are_denied_by_name_and_by_path(self):
        # RPL-636: GetParametersByPath is authorized on the parent path, so it needs its own statement.
        by_name = self.statements["DenyRuntimeParameterReads"]
        self.assertEqual((by_name["Effect"], by_name["Action"]), ("Deny", "ssm:GetParameter*"))
        self.assertEqual(by_name["Resource"], f"{SSM_PARAMETER_ARN}/ranikun/dev/*")
        by_path = self.statements["DenyParameterReadsByPath"]
        self.assertEqual((by_path["Effect"], by_path["Action"]), ("Deny", "ssm:GetParametersByPath"))
        self.assertEqual(by_path["Resource"], f"{SSM_PARAMETER_ARN}*")

    def test_ci_applied_roots_own_no_parameter_under_the_denied_path(self):
        # A parameter there would fail its refresh in the apply job.
        root = Path(__file__).resolve().parents[2] / "environments" / "dev"
        for name in ("platform", "shared"):
            for path in (root / name).glob("*.tf"):
                self.assertNotIn('"/ranikun/dev/', path.read_text(encoding="utf-8"), str(path))

    def test_boundary_denies_nothing_on_the_ci_role_except_its_own_boundary_and_policies(self):
        # Guard: the self-role Deny must not grow to cover actions the shared/platform roots need (e.g. CreateRole, TagRole).
        self.assertEqual(sorted(as_list(self.statements["DenySelfRoleBoundaryAndPolicyEdits"]["Action"])), SELF_ROLE_ACTIONS)
        for needed in ("iam:CreateRole", "iam:PassRole", "iam:TagRole", "iam:GetRole"):
            self.assertNotIn(needed, SELF_ROLE_ACTIONS)
            self.assertNotIn(needed, POLICY_EDIT_ACTIONS)

    def test_no_condition_keys_so_the_deny_cannot_be_bypassed_by_request_context(self):
        # Follow-up (not in RPL-404): condition-based boundaries (e.g. iam:PermissionsBoundary on CreateRole) are a
        # separate ticket. A Condition here must not be added without that ticket's review.
        for st in self.doc["Statement"]:
            self.assertNotIn("Condition", st, st["Sid"])


# ---- RPL-499: DEV plan-only role. Checked against the rendered trust and inline policy, no AWS call. ----------------
PLAN_SUB = PREFIX + "dev-plan"
PLAN_BUCKET_ARN = SETTINGS_BUCKET_ARN
PLAN_STATE_KEYS = ["dev/platform/terraform.tfstate", "dev/shared/terraform.tfstate"]
PLAN_LOCKS = [f"{PLAN_BUCKET_ARN}/{k}.tflock" for k in PLAN_STATE_KEYS]
PLAN_STATES = [f"{PLAN_BUCKET_ARN}/{k}" for k in PLAN_STATE_KEYS]
PLAN_FILE_PREFIXES = [f"{PLAN_BUCKET_ARN}/plans/platform/*", f"{PLAN_BUCKET_ARN}/plans/shared/*"]
IAM_WRITE_PATTERNS = {
    "iam:Create*", "iam:Put*", "iam:Attach*", "iam:Detach*", "iam:Delete*", "iam:Update*",
    "iam:Add*", "iam:Remove*", "iam:Tag*", "iam:Untag*", "iam:Set*", "iam:Enable*", "iam:Disable*",
    "iam:Upload*", "iam:Import*", "iam:Reset*", "iam:Change*", "iam:PassRole",
}


class PlanRoleTrustTest(unittest.TestCase):
    def setUp(self):
        self.doc = load_fixture("plan_trust")
        self.assertEqual(len(self.doc["Statement"]), 1)
        self.st = self.doc["Statement"][0]

    def test_subject_is_exactly_dev_plan(self):
        subs = self.st["Condition"]["StringEquals"]["token.actions.githubusercontent.com:sub"]
        self.assertEqual(as_list(subs), [PLAN_SUB])

    def test_never_trusts_the_apply_environment_or_a_wildcard(self):
        subs = as_list(self.st["Condition"]["StringEquals"]["token.actions.githubusercontent.com:sub"])
        for sub in subs:
            self.assertNotIn("dev-infra-apply", sub)
            self.assertNotIn("*", sub)

    def test_web_identity_from_the_existing_provider_with_sts_audience(self):
        self.assertEqual(self.st["Action"], "sts:AssumeRoleWithWebIdentity")
        self.assertEqual(self.st["Principal"], {"Federated": PROVIDER})
        self.assertEqual(
            self.st["Condition"]["StringEquals"]["token.actions.githubusercontent.com:aud"], "sts.amazonaws.com"
        )


class PlanRolePolicyTest(unittest.TestCase):
    def setUp(self):
        self.doc = load_fixture("plan_policy")
        self.statements = {st["Sid"]: st for st in self.doc["Statement"]}

    def test_iam_write_actions_are_denied_on_all_resources(self):
        deny = self.statements["DenyIamWrites"]
        self.assertEqual(deny["Effect"], "Deny")
        self.assertEqual(deny["Resource"], "*")
        self.assertTrue(IAM_WRITE_PATTERNS.issubset(set(as_list(deny["Action"]))))

    def test_state_object_put_and_delete_are_denied_except_lock_and_plans(self):
        deny = self.statements["DenyStateObjectWrites"]
        self.assertEqual(deny["Effect"], "Deny")
        self.assertEqual(sorted(as_list(deny["Action"])), ["s3:DeleteObject", "s3:PutObject"])
        # NotResource only: a Resource key next to it is invalid IAM.
        self.assertNotIn("Resource", deny)
        self.assertEqual(sorted(deny["NotResource"]), sorted(PLAN_LOCKS + PLAN_FILE_PREFIXES))

    def test_assume_role_is_denied(self):
        deny = self.statements["DenyAssumeRole"]
        self.assertEqual(deny["Effect"], "Deny")
        self.assertEqual(as_list(deny["Action"]), ["sts:AssumeRole"])

    def test_secret_and_parameter_values_are_denied(self):
        deny = self.statements["DenySecretAndParameterValues"]
        self.assertEqual(deny["Effect"], "Deny")
        self.assertEqual(sorted(as_list(deny["Action"])), ["secretsmanager:GetSecretValue", "ssm:GetParameter?*"])
        self.assertEqual(deny["Resource"], "*")

    def test_s3_grants_are_limited_to_the_platform_and_shared_state_lock_and_plans(self):
        allowed_resources = []
        for sid in ("StateRead", "LockWriteAndRelease", "PlanFilePut"):
            allowed_resources += as_list(self.statements[sid]["Resource"])
        # Locks appear in StateRead and LockWriteAndRelease, so compare as sets.
        self.assertEqual(set(allowed_resources), set(PLAN_STATES + PLAN_LOCKS + PLAN_FILE_PREFIXES))

    def test_delete_is_granted_on_lock_objects_only(self):
        for st in self.doc["Statement"]:
            if st["Effect"] != "Allow":
                continue
            if "s3:DeleteObject" in as_list(st["Action"]):
                self.assertEqual(sorted(as_list(st["Resource"])), sorted(PLAN_LOCKS), st["Sid"])

    def test_no_allow_grants_iam_or_sts_or_secret_actions(self):
        for st in self.doc["Statement"]:
            if st["Effect"] != "Allow":
                continue
            for action in as_list(st["Action"]):
                self.assertFalse(action.startswith(("iam:", "sts:", "secretsmanager:", "ssm:", "kms:")), action)

    def test_list_is_limited_to_platform_and_shared_prefixes(self):
        st = self.statements["ListOwnPrefixesOnly"]
        self.assertEqual(st["Action"], "s3:ListBucket")
        self.assertEqual(st["Resource"], PLAN_BUCKET_ARN)
        for prefix in st["Condition"]["StringLike"]["s3:prefix"]:
            self.assertTrue(prefix.startswith(("dev/platform", "dev/shared", "env:/")), prefix)


class PlanRoleParameterReadTest(unittest.TestCase):
    """RPL-557: Terraform reads the six operator parameters it owns with ssm:GetParameter on every plan. Nothing else opens."""

    PREFIX = f"arn:aws:ssm:ap-northeast-2:{ACCOUNT}:parameter"
    NAMES = ["account-status-table", "aws-account-id", "handoff-table", "identity-table", "operator-role-arn", "region"]

    def setUp(self):
        self.doc = load_fixture("plan_policy")

    def denied(self, action, resource):
        """IAM wildcard match of the Deny statements. A statement with a Condition is not counted as a Deny."""
        def hit(patterns, value):
            return any(fnmatch.fnmatchcase(value.lower(), p.lower()) for p in as_list(patterns))
        for st in self.doc["Statement"]:
            if st["Effect"] != "Deny" or "Condition" in st or not hit(st["Action"], action):
                continue
            if hit(st["Resource"], resource) if "Resource" in st else not hit(st["NotResource"], resource):
                return True
        return False

    def test_exception_is_six_exact_names_of_this_account_and_region(self):
        st = next(st for st in self.doc["Statement"] if st["Sid"] == "DenyParameterReadExceptOwnTargets")
        self.assertEqual((st["Effect"], as_list(st["Action"])), ("Deny", ["ssm:GetParameter"]))
        self.assertNotIn("Resource", st)
        self.assertNotIn("Condition", st)
        expected = [f"{self.PREFIX}/dev/platform/devai-grant/{n}" for n in self.NAMES]
        self.assertEqual(sorted(as_list(st["NotResource"])), sorted(expected))
        self.assertFalse([r for r in as_list(st["NotResource"]) if "*" in r or "?" in r])

    def test_only_get_parameter_on_the_six_names_is_not_denied(self):
        for name in self.NAMES:
            arn = f"{self.PREFIX}/dev/platform/devai-grant/{name}"
            self.assertFalse(self.denied("ssm:GetParameter", arn), name)
            for action in ("ssm:GetParameters", "ssm:GetParametersByPath", "ssm:GetParameterHistory"):
                self.assertTrue(self.denied(action, arn), (action, name))

    def test_every_other_parameter_stays_denied(self):
        paths = [
            "/dev/platform/devai-grant", "/dev/platform/devai-grant/", "/dev/platform/devai-grant/*",
            "/dev/platform/devai-grant/aurora-host", "/dev/platform/devai-grant/region2",
            "/dev/platform/devai-grant/region/x", "/dev/platform/devai-grant-2/region",
            "/dev/platform/oauth/provider-jwk", "/dev/platform/oauth/cookie-keys", "/prod/platform/devai-grant/region", "/*", "*",
        ]
        arns = [self.PREFIX + p for p in paths] + [
            f"arn:aws:ssm:us-east-1:{ACCOUNT}:parameter/dev/platform/devai-grant/region",
            "arn:aws:ssm:ap-northeast-2:999988887777:parameter/dev/platform/devai-grant/region", "*",
        ]
        for arn in arns:
            for action in ("ssm:GetParameter", "ssm:GetParameters", "ssm:GetParametersByPath", "ssm:GetParameterHistory"):
                self.assertTrue(self.denied(action, arn), (action, arn))

    def test_secret_values_and_kms_stay_denied_on_everything(self):
        for action in ("secretsmanager:GetSecretValue", "kms:Decrypt"):
            self.assertTrue(self.denied(action, "arn:aws:any:ap-northeast-2:1:x"), action)

    def test_names_match_the_parameters_the_plan_roots_own(self):
        dev = Path(__file__).resolve().parents[2] / "environments" / "dev"
        text = (dev / "platform" / "devai-grant-operator.tf").read_text()
        block = text[text.index("devai_grant_params = "):text.index("devai_grant_param_arns = ")]
        self.assertEqual(sorted(set(re.findall(r'"([a-z-]+)" += ', block))), self.NAMES)
        # Any other aws_ssm_parameter in a plan root or module would hit the Deny on its second plan.
        owners = [f.name for d in (dev / "platform", dev / "shared", dev.parents[1] / "modules")
                  for f in d.rglob("*.tf") if ".terraform" not in f.parts and 'resource "aws_ssm_parameter"' in f.read_text()]
        self.assertEqual(owners, ["devai-grant-operator.tf"])


class PlanRoleEffectiveScopeTest(unittest.TestCase):
    """RPL-499 review MAJOR-1/2: ReadOnlyAccess has s3:Get* and s3:List* on everything. The effective limit is the
    explicit Deny statements below. These tests check the Deny shape, not the Allow."""

    def setUp(self):
        self.doc = load_fixture("plan_policy")
        self.statements = {st["Sid"]: st for st in self.doc["Statement"]}
        self.state_and_locks = sorted(PLAN_STATES + PLAN_LOCKS)

    def denies_for(self, action):
        return [st for st in self.doc["Statement"] if st["Effect"] == "Deny" and action in as_list(st["Action"])]

    def test_object_reads_in_any_bucket_are_denied_except_the_two_state_objects_and_locks(self):
        matches = [st for st in self.denies_for("s3:GetObject*") if "NotResource" in st]
        self.assertEqual(len(matches), 1)
        self.assertNotIn("Resource", matches[0])  # NotResource only: applies to every bucket
        self.assertEqual(sorted(matches[0]["NotResource"]), self.state_and_locks)

    def test_state_bucket_listing_is_denied_unless_the_prefix_is_platform_or_shared(self):
        st = self.statements["DenyStateBucketListOutsidePrefixes"]
        self.assertEqual(st["Effect"], "Deny")
        self.assertEqual(as_list(st["Action"]), ["s3:ListBucket"])
        self.assertEqual(st["Resource"], PLAN_BUCKET_ARN)
        allowed = sorted(st["Condition"]["StringNotLike"]["s3:prefix"])
        self.assertEqual(allowed, sorted(["dev/platform", "dev/platform/*", "dev/shared", "dev/shared/*", "env:/"]))

    def test_data_body_reads_are_denied(self):
        actions = set(as_list(self.statements["DenyDataBodyReads"]["Action"]))
        required = {
            "kms:Decrypt",
            "dynamodb:GetItem", "dynamodb:BatchGetItem", "dynamodb:Query", "dynamodb:Scan",
            "dynamodb:PartiQLSelect", "dynamodb:GetRecords",
            "logs:GetLogEvents", "logs:FilterLogEvents", "logs:StartQuery", "logs:GetQueryResults",
            "ec2:GetPasswordData",
            "ecr:BatchGetImage", "ecr:GetDownloadUrlForLayer",
            "sqs:ReceiveMessage",
            "kinesis:GetRecords",
            "athena:GetQueryResults",
        }
        self.assertTrue(required.issubset(actions), required - actions)
        # API names are not IAM actions and must not be listed (IAM uses PartiQLSelect for ExecuteStatement reads).
        self.assertNotIn("dynamodb:ExecuteStatement", actions)
        self.assertNotIn("dynamodb:BatchExecuteStatement", actions)
        self.assertEqual(self.statements["DenyDataBodyReads"]["Resource"], "*")

    def test_every_deny_has_a_single_resource_form(self):
        # IAM rejects Resource and NotResource in one statement.
        for st in self.doc["Statement"]:
            self.assertFalse("Resource" in st and "NotResource" in st, st["Sid"])

    def test_state_object_put_delete_denial_is_bucket_wide_except_locks_and_plans(self):
        st = self.statements["DenyStateObjectWrites"]
        self.assertEqual(sorted(st["NotResource"]), sorted(PLAN_LOCKS + PLAN_FILE_PREFIXES))




class AdminRoleUnchangedByDefaultTest(unittest.TestCase):
    """RPL-499: the admin role trust still keeps dev-plan (the split is off by default)."""

    def test_admin_trust_keeps_both_subjects(self):
        subs = as_list(load_trust()["Statement"][0]["Condition"]["StringEquals"][
            "token.actions.githubusercontent.com:sub"])
        self.assertEqual(sorted(subs), EXPECTED_SUBS)


# ---- RPL-400: oh-my-ai remote-harness deploy role (moved from CloudFormation). Rendered trust and inline policy. ----------
OMAI_SUB = "repo:ranikun-labs@211108135/oh-my-ai@1253020391:environment:lambda-pilot"
OMAI_FN = "ranikun-remote-harness-pilot"
OMAI_ACCT = "123456789012"
OMAI_EXEC = f"arn:aws:iam::{OMAI_ACCT}:role/{OMAI_FN}-ap-northeast-2-exec"


class OmaiDeployRoleTrustTest(unittest.TestCase):
    def setUp(self):
        self.doc = json.loads((RENDERED / "omai_deploy_trust.json").read_text())

    def test_single_allow_exact_subject_and_audience_no_wildcard(self):
        self.assertEqual(len(self.doc["Statement"]), 1)
        st = self.doc["Statement"][0]
        self.assertEqual(st["Effect"], "Allow")
        self.assertEqual(st["Action"], "sts:AssumeRoleWithWebIdentity")
        self.assertEqual(st["Principal"], {"Federated": PROVIDER})
        self.assertEqual(sorted(st["Condition"]), ["StringEquals"])
        cond = st["Condition"]["StringEquals"]
        self.assertEqual(cond["token.actions.githubusercontent.com:aud"], "sts.amazonaws.com")
        self.assertEqual(cond["token.actions.githubusercontent.com:sub"], OMAI_SUB)
        self.assertNotIn("*", OMAI_SUB)


def omai_expected_statements():
    """Exact live statements (account masked), one entry per Sid. Compared as sets, so order does not matter."""
    fn = f"arn:aws:lambda:ap-northeast-2:{OMAI_ACCT}:function:{OMAI_FN}"
    log = f"arn:aws:logs:ap-northeast-2:{OMAI_ACCT}:log-group"
    bud = f"arn:aws:budgets::{OMAI_ACCT}:budget/{OMAI_FN}-ap-northeast-2"
    return {
        "LambdaPilotFunction": ({
            "lambda:CreateFunction", "lambda:GetFunctionConfiguration", "lambda:UpdateFunctionCode",
            "lambda:UpdateFunctionConfiguration", "lambda:PutFunctionConcurrency", "lambda:GetFunctionConcurrency",
            "lambda:CreateFunctionUrlConfig", "lambda:GetFunctionUrlConfig", "lambda:AddPermission",
            "lambda:ListTags", "lambda:TagResource"}, {fn}, None),
        "ExecRoleRead": ({"iam:GetRole", "iam:ListRoleTags"}, {OMAI_EXEC}, None),
        "PassExecRoleToLambdaOnly": ({"iam:PassRole"}, {OMAI_EXEC},
                                     {"StringEquals": {"iam:PassedToService": "lambda.amazonaws.com"}}),
        "LogGroupManage": ({"logs:CreateLogGroup", "logs:PutRetentionPolicy", "logs:TagResource",
                            "logs:ListTagsForResource"},
                           {f"{log}:/aws/lambda/{OMAI_FN}", f"{log}:/aws/lambda/{OMAI_FN}:*"}, None),
        "LogGroupDescribe": ({"logs:DescribeLogGroups"}, {f"{log}:*", f"{log}::log-stream:"}, None),
        "BudgetsRead": ({"budgets:ViewBudget"}, {f"{bud}-budget-low", f"{bud}-budget-high"}, None),
        "WhoAmI": ({"sts:GetCallerIdentity"}, {"*"}, None),
    }


def check_omai_policy(doc):
    """Return a list of differences between a policy document and the exact live statements. Empty means equal."""
    problems = []
    expected = omai_expected_statements()
    got = {}
    for st in doc["Statement"]:
        if st["Sid"] in got:
            problems.append("duplicate " + st["Sid"])
        got[st["Sid"]] = st
    if set(got) != set(expected):
        problems.append("sid set differs")
    for sid, (actions, resources, cond) in expected.items():
        st = got.get(sid)
        if st is None:
            continue
        if st["Effect"] != "Allow":
            problems.append(sid + " effect")
        if set(as_list(st["Action"])) != actions or len(as_list(st["Action"])) != len(actions):
            problems.append(sid + " action")
        if set(as_list(st["Resource"])) != resources or len(as_list(st["Resource"])) != len(resources):
            problems.append(sid + " resource")
        if st.get("Condition") != cond:
            problems.append(sid + " condition")
        if set(st) - {"Sid", "Effect", "Action", "Resource", "Condition"}:
            problems.append(sid + " extra keys")
    if doc.get("Version") != "2012-10-17":
        problems.append("version")
    return problems


class OmaiDeployRolePolicyTest(unittest.TestCase):
    def setUp(self):
        self.doc = json.loads((RENDERED / "omai_deploy_policy.json").read_text())

    def test_all_seven_statements_equal_the_live_policy_exactly(self):
        self.assertEqual(check_omai_policy(self.doc), [])
        self.assertEqual(len(self.doc["Statement"]), 7)

    def test_a_swapped_action_is_detected(self):
        mutated = json.loads(json.dumps(self.doc))
        st = next(s for s in mutated["Statement"] if s["Sid"] == "LambdaPilotFunction")
        st["Action"] = [a if a != "lambda:AddPermission" else "lambda:DeleteFunction" for a in st["Action"]]
        self.assertIn("LambdaPilotFunction action", check_omai_policy(mutated))

    def test_a_widened_resource_or_dropped_condition_is_detected(self):
        mutated = json.loads(json.dumps(self.doc))
        for st in mutated["Statement"]:
            if st["Sid"] == "BudgetsRead":
                st["Resource"] = "*"
            if st["Sid"] == "PassExecRoleToLambdaOnly":
                del st["Condition"]
        problems = check_omai_policy(mutated)
        self.assertIn("BudgetsRead resource", problems)
        self.assertIn("PassExecRoleToLambdaOnly condition", problems)


if __name__ == "__main__":
    unittest.main()
