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


if __name__ == "__main__":
    unittest.main()
