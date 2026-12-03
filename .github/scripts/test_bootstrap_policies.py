"""Contract tests for the rendered bootstrap IAM policies and trust documents.

Inputs: environments/dev/github-terraform-apply/tests/rendered/*.json. These are the JSON documents rendered by
Terraform for the three DEV roles (a saved read-only plan of a backend-free copy of the root; see README). They are
checked in so CI can verify the rendered contract without AWS credentials. Re-render after changing main.tf.

Run: python3 -m unittest discover -s .github/scripts -p 'test_bootstrap_policies.py' -v
"""

import json
import unittest
from pathlib import Path

RENDERED = Path(__file__).resolve().parents[2] / "environments" / "dev" / "github-terraform-apply" / "tests" / "rendered"
BUCKET = "arn:aws:s3:::ranikun-dev-tfstate-124495093425"
STATE_FILES = [f"{BUCKET}/dev/shared/terraform.tfstate", f"{BUCKET}/dev/platform/terraform.tfstate"]
LOCK_FILES = [f"{BUCKET}/dev/shared/terraform.tfstate.tflock", f"{BUCKET}/dev/platform/terraform.tfstate.tflock"]


def load(name):
    return json.loads((RENDERED / f"{name}.json").read_text())


def as_list(value):
    if value is None:
        return []
    return [value] if isinstance(value, str) else list(value)


def allows(doc, actions):
    """Return (statement, resources) for every Allow statement that grants any of the given actions."""
    found = []
    for st in doc["Statement"]:
        if st["Effect"] != "Allow":
            continue
        granted = as_list(st.get("Action"))
        if any(a in granted for a in actions):
            found.append((st, as_list(st.get("Resource"))))
    return found


def denies(doc, action, condition_key=None):
    out = []
    for st in doc["Statement"]:
        if st["Effect"] != "Deny":
            continue
        if action in as_list(st.get("Action")) or "s3:*" in as_list(st.get("Action")):
            out.append(st)
    if condition_key:
        out = [st for st in out if condition_key in json.dumps(st.get("Condition", {}))]
    return out


class RenderedPolicyShapeTest(unittest.TestCase):
    def test_every_statement_has_exactly_one_of_action_or_notaction(self):
        for name in ("pr_plan_inline", "push_plan_inline"):
            for st in load(name)["Statement"]:
                has_action, has_not_action = "Action" in st, "NotAction" in st
                self.assertNotEqual(has_action, has_not_action, f"{name} {st.get('Sid')}: needs exactly one of Action/NotAction")

    def test_every_statement_has_a_sid_and_an_effect(self):
        for name in ("pr_plan_inline", "push_plan_inline"):
            for st in load(name)["Statement"]:
                self.assertIn("Effect", st)
                self.assertIn("Sid", st)


class PrPlanRoleTest(unittest.TestCase):
    def setUp(self):
        self.doc = load("pr_plan_inline")

    def test_secret_values_are_denied(self):
        denied = denies(self.doc, "secretsmanager:GetSecretValue")
        self.assertTrue(any(st.get("Resource") == "*" for st in denied))

    def test_no_write_or_delete_on_any_s3_object(self):
        for st, _ in allows(self.doc, ["s3:PutObject", "s3:DeleteObject"]):
            self.fail(f"PR plan role must not write or delete S3 objects: {st}")

    def test_state_read_is_limited_to_the_two_root_state_files_and_their_locks(self):
        reads = []
        for _, resources in allows(self.doc, ["s3:GetObject"]):
            reads.extend(resources)
        self.assertEqual(sorted(reads), sorted(STATE_FILES + LOCK_FILES))

    # Exact s3:prefix values: "env:/" is the S3 backend's workspace-discovery listing (observed with -lock=false,
    # no other listing). The four keys are the two state files and their lock objects.
    LIST_PREFIXES = sorted([
        "env:/",
        "dev/shared/terraform.tfstate", "dev/shared/terraform.tfstate.tflock",
        "dev/platform/terraform.tfstate", "dev/platform/terraform.tfstate.tflock",
    ])

    def test_listing_is_allowed_only_for_the_exact_prefixes(self):
        allow = [st for st in self.doc["Statement"] if st.get("Sid") == "StateListReadOnly"]
        self.assertEqual(len(allow), 1)
        self.assertEqual(allow[0]["Effect"], "Allow")
        self.assertEqual(allow[0]["Action"], "s3:ListBucket")
        self.assertEqual(sorted(allow[0]["Condition"]["StringEquals"]["s3:prefix"]), self.LIST_PREFIXES)

    def test_listing_is_denied_for_every_other_prefix_including_unprefixed(self):
        # StringNotLike also matches an absent s3:prefix (unprefixed listing), so plans/ keys cannot be enumerated.
        deny = [st for st in self.doc["Statement"] if st.get("Sid") == "DenyListOutsideRootPrefixes"]
        self.assertEqual(len(deny), 1, "PR role needs one listing deny outside the exact prefixes")
        self.assertEqual(deny[0]["Effect"], "Deny")
        self.assertEqual(sorted(deny[0]["Action"]), ["s3:ListBucket", "s3:ListBucketVersions"])
        self.assertEqual(sorted(deny[0]["Condition"]["StringNotLike"]["s3:prefix"]), self.LIST_PREFIXES)

    def test_no_wildcard_in_any_pr_listing_condition(self):
        for st in self.doc["Statement"]:
            if "s3:prefix" in json.dumps(st.get("Condition", {})):
                self.assertNotIn("*", json.dumps(st["Condition"]), st.get("Sid"))

    def test_plans_objects_are_outside_every_allow_and_denied_by_scope(self):
        self.assertFalse(any(
            any("plans/" in r for r in resources) for _, resources in allows(self.doc, ["s3:GetObject", "s3:ListBucket"])
        ))
        scope = [st for st in self.doc["Statement"] if st.get("Sid") == "DenyS3OutsideRootStateObjects"]
        self.assertEqual(len(scope), 1)
        self.assertEqual(sorted(scope[0]["NotResource"]), sorted([BUCKET] + STATE_FILES + LOCK_FILES))


class PushPlanRoleTest(unittest.TestCase):
    def setUp(self):
        self.doc = load("push_plan_inline")

    def test_state_files_are_never_written_or_deleted(self):
        for f in STATE_FILES:
            for st, resources in allows(self.doc, ["s3:PutObject", "s3:DeleteObject"]):
                self.assertNotIn(f, resources, f"state file must not be writable: {f}")
        deny = [st for st in self.doc["Statement"] if st.get("Sid") == "DenyStateFileWrites"]
        self.assertEqual(len(deny), 1)
        self.assertEqual(sorted(deny[0]["Resource"]), sorted(STATE_FILES))
        self.assertEqual(deny[0]["Effect"], "Deny")
        self.assertEqual(sorted(deny[0]["Action"]), ["s3:DeleteObject", "s3:PutObject"])

    def test_writes_and_deletes_are_limited_to_lock_objects(self):
        writes = []
        for _, resources in allows(self.doc, ["s3:PutObject", "s3:DeleteObject"]):
            writes.extend(resources)
        self.assertEqual(sorted(writes), sorted(LOCK_FILES + [f"{BUCKET}/plans/*"]))

    def test_plans_prefix_is_write_only(self):
        for st, resources in allows(self.doc, ["s3:GetObject"]):
            self.assertFalse(any("plans/" in r for r in resources), st)

    def test_state_is_read_only_for_the_push_role(self):
        reads = []
        for _, resources in allows(self.doc, ["s3:GetObject"]):
            reads.extend(resources)
        self.assertIn(f"{BUCKET}/dev/*", reads)

    def test_secret_values_are_denied(self):
        self.assertTrue(any(st.get("Resource") == "*" for st in denies(self.doc, "secretsmanager:GetSecretValue")))

    def test_s3_objects_outside_state_and_plans_are_denied_in_every_bucket(self):
        # ReadOnlyAccess (attached to the push role, see main.tf) reads all buckets. This deny is what closes that.
        deny = [st for st in self.doc["Statement"] if st.get("Sid") == "DenyS3OutsideStateAndPlanObjects"]
        self.assertEqual(len(deny), 1)
        self.assertEqual(deny[0]["Effect"], "Deny")
        self.assertEqual(deny[0]["Action"], "s3:*")
        self.assertIn(f"{BUCKET}/dev/*", deny[0]["NotResource"])
        self.assertIn(f"{BUCKET}/plans/*", deny[0]["NotResource"])
        self.assertIn(BUCKET, deny[0]["NotResource"])


class TrustTest(unittest.TestCase):
    EXPECTED = {
        "apply_trust": "repo:ranikun-labs@211108135/platform-infra@1416285118:environment:dev-infra-apply",
        "pr_plan_trust": "repo:ranikun-labs@211108135/platform-infra@1416285118:environment:dev-plan-pr",
        "push_plan_trust": "repo:ranikun-labs@211108135/platform-infra@1416285118:environment:dev-plan",
    }

    def test_each_role_trusts_exactly_its_environment_sub_and_sts_audience(self):
        for name, sub in self.EXPECTED.items():
            st = load(name)["Statement"][0]
            cond = st["Condition"]["StringEquals"]
            self.assertEqual(cond["token.actions.githubusercontent.com:sub"], sub, name)
            self.assertEqual(cond["token.actions.githubusercontent.com:aud"], "sts.amazonaws.com", name)
            self.assertNotIn("*", sub)

    def test_no_trust_uses_a_ref_condition(self):
        for name in self.EXPECTED:
            self.assertNotIn("token.actions.githubusercontent.com:ref", json.dumps(load(name)), name)

    def test_pr_and_push_plan_trust_different_environments(self):
        self.assertNotEqual(self.EXPECTED["pr_plan_trust"], self.EXPECTED["push_plan_trust"])


if __name__ == "__main__":
    unittest.main()
