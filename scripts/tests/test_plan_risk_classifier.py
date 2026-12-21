"""Tests for the Terraform plan risk classifier (RPL-473, scripts/plan-risk/classify_plan.py).

이 분류기는 어떤 workflow에서도 호출되지 않는 독립 도구다. 테스트는 CLI를 하위 프로세스로 실행해
종료 코드(0 low, 10 high, 2 입력 오류)와 JSON 출력을 고정한다.
Run: python3 -m unittest discover -s scripts/tests -p 'test_plan_risk_classifier.py' -v
"""

import json
import os
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

REPO = Path(__file__).resolve().parents[2]
CLI = REPO / "scripts" / "plan-risk" / "classify_plan.py"
ALLOWLIST = REPO / "config" / "auto-apply-allowlist.json"
FIXTURES = Path(__file__).resolve().parent / "fixtures" / "plan-risk"

EXIT_LOW = 0
EXIT_HIGH = 10
EXIT_ERROR = 2


def run_cli(args, stdin=None, cwd=REPO):
    proc = subprocess.run(
        [sys.executable, "-I", str(CLI), *args],
        input=stdin,
        capture_output=True,
        text=True,
        cwd=cwd,
        check=False,
    )
    out = proc.stdout
    parsed = json.loads(out) if out.strip() else None
    return proc.returncode, parsed, proc.stderr


CLEAN = ["--changed-paths", str(FIXTURES / "changed_env_only.txt")]


def fixture(name):
    return str(FIXTURES / name)


class PlanRiskClassifierTest(unittest.TestCase):
    def assertTier(self, args, expected_exit, expected_tier, stdin=None):
        code, result, err = run_cli(args, stdin=stdin)
        self.assertEqual(code, expected_exit, msg=f"stderr={err!r} result={result!r}")
        self.assertIsNotNone(result)
        self.assertEqual(result["tier"], expected_tier)
        self.assertEqual(set(result), {"tier", "reasons", "resources"})
        return result

    def test_low_update_of_allowlisted_type_is_low(self):
        result = self.assertTier([fixture("low_update_log_group.json"), *CLEAN], EXIT_LOW, "low")
        self.assertEqual(result["reasons"], [])
        self.assertEqual(result["resources"][0]["tier"], "low")
        self.assertEqual(result["resources"][0]["actions"], ["update"])

    def test_create_allowlisted_is_low(self):
        self.assertTier([fixture("create_allowlisted.json"), *CLEAN], EXIT_LOW, "low")

    def test_noop_of_allowlisted_type_is_low(self):
        self.assertTier([fixture("noop_log_group.json"), *CLEAN], EXIT_LOW, "low")

    def test_delete_is_high(self):
        result = self.assertTier([fixture("delete_log_group.json")], EXIT_HIGH, "high")
        self.assertIn("삭제", result["resources"][0]["reason"])

    def test_replace_is_high(self):
        result = self.assertTier([fixture("replace_log_group.json")], EXIT_HIGH, "high")
        self.assertIn("교체", result["resources"][0]["reason"])
        self.assertEqual(result["resources"][0]["actions"], ["delete", "create"])

    def test_iam_is_high(self):
        result = self.assertTier([fixture("iam_role_update.json")], EXIT_HIGH, "high")
        self.assertIn("aws_iam_role", result["resources"][0]["reason"])

    def test_github_resource_is_high(self):
        self.assertTier([fixture("github_repo_update.json")], EXIT_HIGH, "high")

    def test_unknown_type_is_high(self):
        result = self.assertTier([fixture("unknown_type_update.json")], EXIT_HIGH, "high")
        self.assertIn("허용 목록에 없는 타입", result["resources"][0]["reason"])

    def test_ssm_securestring_is_high(self):
        result = self.assertTier([fixture("ssm_securestring_update.json")], EXIT_HIGH, "high")
        self.assertIn("SecureString", result["resources"][0]["reason"])

    def test_forget_action_is_high(self):
        self.assertTier([fixture("forget_entry.json")], EXIT_HIGH, "high")

    def test_sensitive_output_is_high(self):
        result = self.assertTier([fixture("sensitive_output.json")], EXIT_HIGH, "high")
        self.assertTrue(any("sensitive output" in r for r in result["reasons"]))

    def test_errored_plan_is_high(self):
        result = self.assertTier([fixture("errored_plan.json")], EXIT_HIGH, "high")
        self.assertIn("errored=true", result["reasons"][0])

    def test_changed_github_path_is_high(self):
        result = self.assertTier(
            [fixture("create_allowlisted.json"), "--changed-paths", fixture("changed_github.txt")],
            EXIT_HIGH,
            "high",
        )
        self.assertTrue(any(".github/" in r for r in result["reasons"]))

    def test_changed_classifier_path_is_high(self):
        self.assertTier(
            [fixture("low_update_log_group.json"), "--changed-paths", fixture("changed_classifier.txt")],
            EXIT_HIGH,
            "high",
        )

    def test_allowlist_edit_path_is_high(self):
        self.assertTier(
            [fixture("low_update_log_group.json"), "--changed-paths", fixture("changed_allowlist.txt")],
            EXIT_HIGH,
            "high",
        )

    def test_allowlist_edit_path_is_high_when_passed_explicitly(self):
        self.assertTier(
            [
                fixture("low_update_log_group.json"),
                "--allowlist", "config/auto-apply-allowlist.json",
                "--changed-paths", fixture("changed_allowlist.txt"),
            ],
            EXIT_HIGH,
            "high",
        )

    def test_unrelated_changed_path_keeps_low(self):
        self.assertTier(
            [fixture("low_update_log_group.json"), "--changed-paths", fixture("changed_env_only.txt")],
            EXIT_LOW,
            "low",
        )

    def test_malformed_json_is_input_error(self):
        code, result, err = run_cli([fixture("malformed_truncated.json")])
        self.assertEqual(code, EXIT_ERROR)
        self.assertEqual(result["tier"], "high")
        self.assertIn("파싱 실패", err)

    def test_missing_resource_changes_is_input_error(self):
        code, result, _ = run_cli([fixture("missing_resource_changes.json")])
        self.assertEqual(code, EXIT_ERROR)
        self.assertEqual(result["tier"], "high")

    def test_missing_changed_paths_file_is_input_error(self):
        code, result, _ = run_cli(
            [fixture("low_update_log_group.json"), "--changed-paths", "/nonexistent/changed.txt"]
        )
        self.assertEqual(code, EXIT_ERROR)
        self.assertEqual(result["tier"], "high")

    def test_invalid_allowlist_is_input_error(self):
        with tempfile.TemporaryDirectory() as tmp:
            bad = Path(tmp) / "allow.json"
            bad.write_text(json.dumps({"allowed_types": "aws_cloudwatch_log_group"}), encoding="utf-8")
            code, result, _ = run_cli([fixture("low_update_log_group.json"), "--allowlist", str(bad)])
        self.assertEqual(code, EXIT_ERROR)
        self.assertEqual(result["tier"], "high")

    def test_read_from_stdin(self):
        plan_text = Path(fixture("low_update_log_group.json")).read_text(encoding="utf-8")
        self.assertTier(["-", *CLEAN], EXIT_LOW, "low", stdin=plan_text)

    def test_unknown_option_is_input_error(self):
        code, result, _ = run_cli([fixture("low_update_log_group.json"), "--bogus"])
        self.assertEqual(code, EXIT_ERROR)
        self.assertEqual(result["tier"], "high")

    # --- 검수 R1 반례 (fail closed 방향) ---

    def test_missing_changed_paths_is_high(self):
        result = self.assertTier([fixture("low_update_log_group.json")], EXIT_HIGH, "high")
        self.assertTrue(any("changed-paths 미제공" in r for r in result["reasons"]))

    def test_quoted_changed_path_line_is_input_error(self):
        code, result, _ = run_cli(
            [fixture("low_update_log_group.json"), "--changed-paths", fixture("changed_quoted.txt")]
        )
        self.assertEqual(code, EXIT_ERROR)
        self.assertEqual(result["tier"], "high")

    def test_tab_prefixed_protected_path_is_input_error(self):
        code, result, _ = run_cli(
            [fixture("low_update_log_group.json"), "--changed-paths", fixture("changed_tab.txt")]
        )
        self.assertEqual(code, EXIT_ERROR)
        self.assertEqual(result["tier"], "high")

    def test_bare_github_directory_name_is_high(self):
        self.assertTier(
            [fixture("low_update_log_group.json"), "--changed-paths", fixture("changed_github_bare.txt")],
            EXIT_HIGH,
            "high",
        )

    def test_bare_scripts_directory_name_is_high(self):
        self.assertTier(
            [fixture("low_update_log_group.json"), "--changed-paths", fixture("changed_scripts_bare.txt")],
            EXIT_HIGH,
            "high",
        )

    def test_incomplete_plan_is_high(self):
        result = self.assertTier([fixture("incomplete_plan.json"), *CLEAN], EXIT_HIGH, "high")
        self.assertTrue(any("complete" in r for r in result["reasons"]))
        self.assertTrue(any("applyable" in r for r in result["reasons"]))
        self.assertTrue(any("deferred_changes" in r for r in result["reasons"]))

    def test_sensitive_resource_attribute_is_high(self):
        result = self.assertTier([fixture("sensitive_resource_attr.json"), *CLEAN], EXIT_HIGH, "high")
        self.assertEqual(result["resources"][0]["tier"], "high")

    def test_output_changes_wrong_type_is_input_error(self):
        code, result, _ = run_cli([fixture("output_changes_list.json"), *CLEAN])
        self.assertEqual(code, EXIT_ERROR)
        self.assertEqual(result["tier"], "high")

    def test_s3_bucket_policy_create_is_high(self):
        result = self.assertTier([fixture("s3_bucket_policy_create.json"), *CLEAN], EXIT_HIGH, "high")
        self.assertIn("aws_s3_bucket_policy", result["resources"][0]["reason"])

    # --- 실물 terraform 1.10.5 출력 fixture (scripts/tests/fixtures/plan-risk/real/) ---

    def test_real_noop_plan_is_low_with_applyable_false(self):
        result = self.assertTier([fixture("real/real_noop_log_group.json"), *CLEAN], EXIT_LOW, "low")
        self.assertTrue(any("무변경 plan" in r for r in result["reasons"]))

    def test_real_create_log_group_is_low(self):
        plan = json.loads(Path(fixture("real/real_create_log_group.json")).read_text(encoding="utf-8"))
        # 실물에서 arn 등은 apply 뒤에 정해진다. 분류기는 after_unknown을 보지 않으므로 low가 맞아야 한다.
        self.assertTrue(plan["resource_changes"][0]["change"]["after_unknown"].get("arn"))
        self.assertTier([fixture("real/real_create_log_group.json"), *CLEAN], EXIT_LOW, "low")

    def test_real_update_log_group_is_low(self):
        self.assertTier([fixture("real/real_update_log_group.json"), *CLEAN], EXIT_LOW, "low")

    def test_real_delete_log_group_is_high(self):
        self.assertTier([fixture("real/real_delete_log_group.json"), *CLEAN], EXIT_HIGH, "high")

    def test_real_replace_log_group_is_high(self):
        self.assertTier([fixture("real/real_replace_log_group.json"), *CLEAN], EXIT_HIGH, "high")

    def test_real_iam_role_create_is_high(self):
        self.assertTier([fixture("real/real_iam_role_create.json"), *CLEAN], EXIT_HIGH, "high")

    # --- 무변경 예외의 반례: applyable=false여도 아래 중 하나라도 어기면 high ---

    def _run_mutated(self, base, mutate, extra=CLEAN):
        plan = json.loads(Path(fixture(base)).read_text(encoding="utf-8"))
        mutate(plan)
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "plan.json"
            path.write_text(json.dumps(plan), encoding="utf-8")
            return run_cli([str(path), *extra])

    def test_applyable_false_with_create_is_high(self):
        def mutate(plan):
            plan["resource_changes"][0]["change"]["actions"] = ["create"]
        code, result, _ = self._run_mutated("real/real_noop_log_group.json", mutate)
        self.assertEqual(code, EXIT_HIGH)
        self.assertEqual(result["tier"], "high")

    def test_applyable_false_noop_but_errored_is_high(self):
        code, result, _ = self._run_mutated("real/real_noop_log_group.json", lambda p: p.update(errored=True))
        self.assertEqual(code, EXIT_HIGH)
        self.assertEqual(result["tier"], "high")

    def test_applyable_false_noop_but_incomplete_is_high(self):
        code, result, _ = self._run_mutated("real/real_noop_log_group.json", lambda p: p.update(complete=False))
        self.assertEqual(code, EXIT_HIGH)
        self.assertEqual(result["tier"], "high")

    def test_applyable_false_noop_with_deferred_changes_is_high(self):
        code, result, _ = self._run_mutated(
            "real/real_noop_log_group.json", lambda p: p.update(deferred_changes=[{"address": "x"}])
        )
        self.assertEqual(code, EXIT_HIGH)

    def test_applyable_false_noop_with_output_update_is_high(self):
        def mutate(plan):
            plan["output_changes"] = {"x": {"actions": ["update"], "before_sensitive": False, "after_sensitive": False}}
        code, result, _ = self._run_mutated("real/real_noop_log_group.json", mutate)
        self.assertEqual(code, EXIT_HIGH)

    def test_applyable_false_noop_with_protected_path_is_high(self):
        code, result, _ = self._run_mutated(
            "real/real_noop_log_group.json",
            lambda p: None,
            extra=["--changed-paths", fixture("changed_github.txt")],
        )
        self.assertEqual(code, EXIT_HIGH)
        self.assertTrue(any(".github/" in r for r in result["reasons"]))

    def test_default_allowlist_is_small_and_noted(self):
        data = json.loads(ALLOWLIST.read_text(encoding="utf-8"))
        self.assertIn("_note", data)
        self.assertIn("Owner 확인", data["_note"])
        self.assertEqual(data["allowed_types"], ["aws_cloudwatch_log_group"])

    def test_no_workflow_calls_the_classifier(self):
        # 0003 단계 3 전까지 실행 연결이 없어야 한다 (RPL-473 범위 고정).
        workflows = REPO / ".github"
        for path in workflows.rglob("*"):
            if path.is_file() and path.suffix in {".yml", ".yaml"}:
                self.assertNotIn("classify_plan", path.read_text(encoding="utf-8"), msg=str(path))


if __name__ == "__main__":
    unittest.main()
