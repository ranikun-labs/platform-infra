"""Contract tests for the rendered DEV CI role trust document.

Input: environments/dev/github-terraform-apply/tests/rendered/ci_trust.json, rendered by Terraform from main.tf
(see render_bootstrap_policies.py). Checked in so CI can verify the trust without AWS credentials.
Re-render after changing main.tf.

Run: python3 -m unittest discover -s .github/scripts -p 'test_bootstrap_policies.py' -v
"""

import json
import unittest
from pathlib import Path

RENDERED = Path(__file__).resolve().parents[2] / "environments" / "dev" / "github-terraform-apply" / "tests" / "rendered"
PROVIDER = "arn:aws:iam::124495093425:oidc-provider/token.actions.githubusercontent.com"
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
SETTINGS_BUCKET_ARN = "arn:aws:s3:::ranikun-dev-tfstate-124495093425"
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
        for st in self.doc["Statement"]:
            resources = st["Resource"] if isinstance(st["Resource"], list) else [st["Resource"]]
            for resource in resources:
                self.assertTrue(resource.startswith(SETTINGS_BUCKET_ARN), resource)
                self.assertNotIn("*", resource.replace(f"{SETTINGS_BUCKET_ARN}/dev/github-repo-settings/*", ""), resource)

    def test_no_kms_or_iam_or_other_service_is_granted(self):
        text = json.dumps(self.doc)
        for forbidden in ("kms:", "iam:", "sts:", "ec2:", "ecs:", "rds:", "s3:*", "s3:Delete*", "s3:Put*"):
            self.assertNotIn(forbidden, text)


if __name__ == "__main__":
    unittest.main()
