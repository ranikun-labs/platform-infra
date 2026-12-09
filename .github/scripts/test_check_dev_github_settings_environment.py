"""Edge-input tests for check_dev_github_settings_environment.sh (RPL-402 N3).

The script is fail-closed: every malformed, missing, or unexpected input must exit non-zero. A fake `gh` on PATH returns
the JSON from the test case and runs the script's own --jq filter with the real jq, so the filters are what is tested.

Run: python3 -I -m unittest discover -s .github/scripts -p 'test_check_dev_github_settings_environment.py' -v
"""

import json
import os
import subprocess
import tempfile
import unittest
from pathlib import Path

# Sentinel: "remove this key from the fixture" (distinct from None).
_DROP = object()

SCRIPT = Path(__file__).resolve().parent / "check_dev_github_settings_environment.sh"

FAKE_GH = """#!/usr/bin/env bash
# Test double for gh. Settings call: print the fixture. Branch-policy call: run the --jq filter on the fixture.
set -euo pipefail
if [[ "$*" == *deployment-branch-policies* ]]; then
  [[ -n "${FAKE_BRANCHES_FAIL:-}" ]] && exit 1
  filter=""
  prev=""
  for arg in "$@"; do
    if [[ "$prev" == "--jq" ]]; then filter="$arg"; fi
    prev="$arg"
  done
  jq -c "$filter" "$FAKE_BRANCHES_FILE"
else
  [[ -n "${FAKE_SETTINGS_FAIL:-}" ]] && exit 1
  cat "$FAKE_SETTINGS_FILE"
fi
"""

GOOD_RULES = [{"type": "required_reviewers", "prevent_self_review": True, "reviewers": [{"type": "User", "reviewer": {"login": "owner"}}]}]
GOOD_SETTINGS = {
    "protection_rules": GOOD_RULES,
    "deployment_branch_policy": {"protected_branches": False, "custom_branch_policies": True},
    "can_admins_bypass": False,
}
MAIN_BRANCH_ONLY = {"branch_policies": [{"name": "main", "type": "branch"}]}


class CheckEnvironmentProtectionTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls._tmp = tempfile.TemporaryDirectory()
        tmp = Path(cls._tmp.name)
        cls.fake_dir = tmp / "bin"
        cls.fake_dir.mkdir()
        gh = cls.fake_dir / "gh"
        gh.write_text(FAKE_GH)
        gh.chmod(0o755)
        cls.settings_file = tmp / "settings.json"
        cls.branches_file = tmp / "branches.json"

    @classmethod
    def tearDownClass(cls):
        cls._tmp.cleanup()

    def run_check(self, settings, branches, settings_fail=False, branches_fail=False):
        """Run the script with the given settings/branch fixtures (None = object not written). Returns (rc, stderr)."""
        self.settings_file.write_text(json.dumps(settings) if settings is not None else "{}")
        self.branches_file.write_text(json.dumps(branches) if branches is not None else "{}")
        env = dict(os.environ)
        env["PATH"] = f"{self.fake_dir}{os.pathsep}{env['PATH']}"
        env["GH_TOKEN"] = "test-token-not-real"
        env["REPO"] = "ranikun-labs/platform-infra"
        env["FAKE_SETTINGS_FILE"] = str(self.settings_file)
        env["FAKE_BRANCHES_FILE"] = str(self.branches_file)
        env.pop("FAKE_SETTINGS_FAIL", None)
        env.pop("FAKE_BRANCHES_FAIL", None)
        if settings_fail:
            env["FAKE_SETTINGS_FAIL"] = "1"
        if branches_fail:
            env["FAKE_BRANCHES_FAIL"] = "1"
        result = subprocess.run(["bash", str(SCRIPT)], env=env, capture_output=True, text=True, timeout=60)
        return result.returncode, result.stderr

    def assert_passes(self, settings, branches):
        rc, err = self.run_check(settings, branches)
        self.assertEqual(rc, 0, err)

    def assert_fails(self, settings, branches, **kwargs):
        rc, err = self.run_check(settings, branches, **kwargs)
        self.assertNotEqual(rc, 0, "the script must fail closed for this input")

    def with_settings(self, **changes):
        settings = json.loads(json.dumps(GOOD_SETTINGS))
        for key, value in changes.items():
            if value is _DROP:
                settings.pop(key, None)
            else:
                settings[key] = value
        return settings

    # ---- happy path -------------------------------------------------------------------------------------------------

    def test_valid_protection_passes(self):
        self.assert_passes(GOOD_SETTINGS, MAIN_BRANCH_ONLY)

    # ---- reviewer rule ----------------------------------------------------------------------------------------------

    # Solo-owner contract (RPL-402): the Owner is the only reviewer, so self-review must be allowed. prevent_self_review
    # is not checked, whatever its value.

    def test_prevent_self_review_false_with_reviewer_passes(self):
        rules = [dict(GOOD_RULES[0], prevent_self_review=False)]
        self.assert_passes(self.with_settings(protection_rules=rules), MAIN_BRANCH_ONLY)

    def test_prevent_self_review_missing_with_reviewer_passes(self):
        rule = {k: v for k, v in GOOD_RULES[0].items() if k != "prevent_self_review"}
        self.assert_passes(self.with_settings(protection_rules=[rule]), MAIN_BRANCH_ONLY)

    def test_reviewers_empty_fails(self):
        rules = [dict(GOOD_RULES[0], reviewers=[])]
        self.assert_fails(self.with_settings(protection_rules=rules), MAIN_BRANCH_ONLY)

    def test_reviewers_missing_fails(self):
        rule = {"type": "required_reviewers", "prevent_self_review": True}
        self.assert_fails(self.with_settings(protection_rules=[rule]), MAIN_BRANCH_ONLY)

    def test_protection_rules_empty_fails(self):
        self.assert_fails(self.with_settings(protection_rules=[]), MAIN_BRANCH_ONLY)

    def test_protection_rules_missing_fails(self):
        self.assert_fails(self.with_settings(protection_rules=_DROP), MAIN_BRANCH_ONLY)

    def test_wait_timer_rule_alone_does_not_count_as_reviewer(self):
        rules = [{"type": "wait_timer", "wait_timer": 5}]
        self.assert_fails(self.with_settings(protection_rules=rules), MAIN_BRANCH_ONLY)

    def test_other_rule_type_carrying_reviewers_does_not_satisfy_reviewer_check(self):
        # N2: only type "required_reviewers" counts. A different rule type that happens to carry a reviewers list must
        # not pass the check, with or without a real required_reviewers rule that has no reviewers.
        reviewers = [{"type": "User", "reviewer": {"login": "owner"}}]
        other_types = [
            {"type": "wait_timer", "wait_timer": 0, "reviewers": reviewers},
            {"type": "branch_policy", "reviewers": reviewers},
        ]
        for rule in other_types:
            with self.subTest(rule_type=rule["type"]):
                self.assert_fails(self.with_settings(protection_rules=[rule]), MAIN_BRANCH_ONLY)
                empty_reviewer_rule = {"type": "required_reviewers", "prevent_self_review": False, "reviewers": []}
                self.assert_fails(self.with_settings(protection_rules=[empty_reviewer_rule, rule]), MAIN_BRANCH_ONLY)

    def test_reviewer_rule_with_self_review_is_accepted_even_with_other_rules(self):
        rules = [{"type": "wait_timer", "wait_timer": 0}] + GOOD_RULES
        self.assert_passes(self.with_settings(protection_rules=rules), MAIN_BRANCH_ONLY)

    # ---- other settings ---------------------------------------------------------------------------------------------

    def test_admin_bypass_true_fails(self):
        self.assert_fails(self.with_settings(can_admins_bypass=True), MAIN_BRANCH_ONLY)

    def test_admin_bypass_missing_fails(self):
        self.assert_fails(self.with_settings(can_admins_bypass=_DROP), MAIN_BRANCH_ONLY)

    def test_custom_branch_policies_false_fails(self):
        dbp = {"protected_branches": True, "custom_branch_policies": False}
        self.assert_fails(self.with_settings(deployment_branch_policy=dbp), MAIN_BRANCH_ONLY)

    def test_deployment_branch_policy_missing_fails(self):
        self.assert_fails(self.with_settings(deployment_branch_policy=_DROP), MAIN_BRANCH_ONLY)

    def test_missing_environment_fails(self):
        # The settings call fails (404 when the environment does not exist). Fail closed, do not treat it as protected.
        self.assert_fails(GOOD_SETTINGS, MAIN_BRANCH_ONLY, settings_fail=True)

    # ---- branch policy ----------------------------------------------------------------------------------------------

    def test_branch_policies_empty_fails(self):
        self.assert_fails(GOOD_SETTINGS, {"branch_policies": []})

    def test_branch_policies_missing_key_fails(self):
        self.assert_fails(GOOD_SETTINGS, {})

    def test_tag_policy_named_main_fails(self):
        self.assert_fails(GOOD_SETTINGS, {"branch_policies": [{"name": "main", "type": "tag"}]})

    def test_policy_type_missing_fails(self):
        # Without type the entry cannot be proven to be a branch policy, so it fails closed.
        self.assert_fails(GOOD_SETTINGS, {"branch_policies": [{"name": "main"}]})

    def test_main_plus_extra_branch_fails(self):
        extra = {"branch_policies": [{"name": "main", "type": "branch"}, {"name": "dev", "type": "branch"}]}
        self.assert_fails(GOOD_SETTINGS, extra)

    def test_wrong_branch_name_fails(self):
        self.assert_fails(GOOD_SETTINGS, {"branch_policies": [{"name": "master", "type": "branch"}]})

    def test_branch_policies_api_error_fails(self):
        self.assert_fails(GOOD_SETTINGS, MAIN_BRANCH_ONLY, branches_fail=True)

    def test_empty_settings_body_fails(self):
        self.assert_fails({}, MAIN_BRANCH_ONLY)


if __name__ == "__main__":
    unittest.main()
