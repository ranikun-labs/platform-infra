"""필수 GitHub 설정 이름 선언 검사(RPL-393) 테스트.

- 실제 파일: validate 통과, platform-infra scan 통과
- 실패 사례: 선언 없는 참조, 참조 없는 선언, kind 불일치, 없는 environment, 없는 uses, value 키,
  이름 오타, 검사 step에서 이름 하나 빠짐, 검사 step이 AWS 로그인 뒤로 이동
- 누락 검사 step의 셸을 워크플로에서 꺼내 실제 bash로 실행한다(값은 쓰지 않고 true/false만 넘긴다)
- 값이 새지 않음: 선언 파일에 계정 번호·ARN이 없고, 검사 step env는 불리언 비교뿐이다

Run: python3 -B -m unittest scripts.tests.test_required_settings
"""

import json
import os
import re
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path

import yaml

REPO = Path(__file__).resolve().parents[2]
SCRIPT = REPO / "scripts" / "required-settings"
CONFIG = REPO / "config" / "required-settings.json"
WORKFLOWS = REPO / ".github" / "workflows"
CHECK_STEP = "Check required settings are present"


def run_tool(args, config_path=None):
    cmd = ["python3", "-B", str(SCRIPT)]
    cmd += ["--config", str(config_path or CONFIG)]
    cmd += args
    proc = subprocess.run(cmd, capture_output=True, text=True, timeout=60)
    return proc.returncode, proc.stdout + proc.stderr


class TempRepo:
    """실제 워크플로와 TF 파일을 복사한 임시 루트, 그리고 변형한 선언 파일."""

    def __init__(self, test):
        self.dir = Path(tempfile.mkdtemp(prefix="rs393-"))
        test.addCleanup(shutil.rmtree, self.dir, True)
        (self.dir / ".github").mkdir()
        shutil.copytree(WORKFLOWS, self.dir / ".github" / "workflows")
        tf = self.dir / "environments" / "dev" / "github-repo-settings"
        tf.mkdir(parents=True)
        shutil.copy(REPO / "environments" / "dev" / "github-repo-settings" / "variables.tf", tf / "variables.tf")
        self.config = self.dir / "config.json"
        self.cfg = json.loads(CONFIG.read_text(encoding="utf-8"))

    def write_config(self):
        self.config.write_text(json.dumps(self.cfg, ensure_ascii=False, indent=2), encoding="utf-8")
        return self.config

    def workflow(self, name):
        return self.dir / ".github" / "workflows" / name


def pi_item(cfg, env_path):
    """environments 경로(예: ('dev', 'environments', 'dev-plan'))의 scope 객체."""
    node = cfg["repositories"]["platform-infra"]
    for key in env_path:
        node = node[key]
    return node


class RequiredSettingsRealFiles(unittest.TestCase):
    def test_validate_real_config_passes(self):
        code, out = run_tool(["validate", "--root", str(REPO)])
        self.assertEqual(code, 0, out)

    def test_scan_platform_infra_passes(self):
        code, out = run_tool(["scan", "--repo", "platform-infra", "--root", str(REPO)])
        self.assertEqual(code, 0, out)


class RequiredSettingsFailures(unittest.TestCase):
    def assert_scan_fails(self, repo_tmp, needle):
        code, out = run_tool(["scan", "--repo", "platform-infra", "--root", str(repo_tmp.dir)],
                             config_path=repo_tmp.write_config())
        self.assertEqual(code, 1, out)
        self.assertIn(needle, out)

    def assert_validate_fails(self, repo_tmp, needle):
        code, out = run_tool(["validate", "--root", str(repo_tmp.dir)], config_path=repo_tmp.write_config())
        self.assertEqual(code, 1, out)
        self.assertIn(needle, out)

    def test_undeclared_reference_fails(self):
        t = TempRepo(self)
        wf = t.workflow("dev-terraform-apply.yml")
        text = wf.read_text(encoding="utf-8")
        self.assertIn("vars.DEV_TERRAFORM_CI_ROLE_ARN", text)
        wf.write_text(text.replace("vars.DEV_TERRAFORM_CI_ROLE_ARN", "vars.DEV_UNDECLARED_NAME_XYZ", 1), encoding="utf-8")
        self.assert_scan_fails(t, "선언 없는 참조 DEV_UNDECLARED_NAME_XYZ")

    def test_unreferenced_declaration_fails(self):
        t = TempRepo(self)
        items = pi_item(t.cfg, ("dev", "environments", "dev-infra-apply"))["items"]
        items.append({"name": "DEV_NEVER_REFERENCED", "kind": "var", "required": False,
                      "purpose": "테스트용 선언", "workflows": ["dev-terraform-apply.yml"]})
        self.assert_scan_fails(t, "참조 없는 선언 DEV_NEVER_REFERENCED")

    def test_kind_mismatch_fails(self):
        t = TempRepo(self)
        items = pi_item(t.cfg, ("dev", "environments", "dev-plan"))["items"]
        for it in items:
            if it["name"] == "DEV_PLAN_ROLE_ARN":
                it["kind"] = "secret"
        self.assert_scan_fails(t, "kind 불일치 DEV_PLAN_ROLE_ARN")

    def test_environment_not_in_terraform_fails(self):
        t = TempRepo(self)
        t.cfg["repositories"]["oh-my-ai"]["dev"]["environments"]["dev-not-in-tf"] = {
            "items": [{"name": "DEV_LAMBDA_AUTO_DEPLOY_HOLD", "kind": "var", "required": False,
                       "purpose": "테스트", "workflows": ["dev-lambda-auto-deploy.yml"]}]}
        self.assert_validate_fails(t, "variables.tf 목록에 없는 environment다")

    def test_unknown_uses_fails(self):
        t = TempRepo(self)
        t.cfg["repositories"]["oh-my-ai"]["dev"]["environments"]["dev-lambda"]["items"].append(
            {"uses": "dev-lambda-release.yml#no-such-job"})
        self.assert_validate_fails(t, "존재하지 않는 uses 참조")

    def test_value_key_is_rejected(self):
        t = TempRepo(self)
        items = pi_item(t.cfg, ("dev", "environments", "dev-plan"))["items"]
        items[0]["value"] = "not-allowed"
        self.assert_validate_fails(t, "알 수 없는 키 value")

    def test_typo_name_is_rejected(self):
        t = TempRepo(self)
        items = pi_item(t.cfg, ("dev", "environments", "dev-plan"))["items"]
        items[0]["name"] = "dev_plan_role_arn"
        self.assert_validate_fails(t, "이름 형식이 잘못됐다")

    def test_github_token_is_rejected(self):
        t = TempRepo(self)
        t.cfg["repositories"]["oh-my-ai"]["dev"]["repository"]["items"].append(
            {"name": "GITHUB_TOKEN", "kind": "secret", "required": False,
             "purpose": "금지", "workflows": ["dev-lambda-auto-deploy.yml"]})
        self.assert_validate_fails(t, "GITHUB_ 접두사")

    def test_kind_conflict_across_scopes_is_rejected(self):
        t = TempRepo(self)
        items = pi_item(t.cfg, ("dev", "environments", "dev-infra-apply"))["items"]
        items.append({"name": "AWS_REGION", "kind": "secret", "required": False,
                      "purpose": "충돌 테스트", "workflows": ["dev-terraform-apply.yml"]})
        self.assert_validate_fails(t, "kind 충돌")

    def test_missing_check_step_name_fails(self):
        t = TempRepo(self)
        wf = t.workflow("dev-ecs-release.yml")
        text = wf.read_text(encoding="utf-8")
        text2 = re.sub(r"\n          REQUIRED_SETTING_DEV_ECR_REPOSITORY: .*", "", text, count=1)
        self.assertNotEqual(text, text2)
        wf.write_text(text2, encoding="utf-8")
        self.assert_scan_fails(t, "검사 step에 이름이 빠졌다 DEV_ECR_REPOSITORY")

    def test_check_step_after_aws_login_fails(self):
        t = TempRepo(self)
        wf = t.workflow("dev-ecs-release.yml")
        doc_text = wf.read_text(encoding="utf-8")
        # 배포 job의 검사 step을 AWS 로그인 step 뒤로 옮긴다
        start = doc_text.index("      - name: Check required settings are present", doc_text.index("\n  deploy:\n"))
        block_end = doc_text.index("\n      - ", start + 10)
        block = doc_text[start:block_end + 1]
        without = doc_text[:start] + doc_text[block_end + 1:]
        login = without.index("      - uses: aws-actions/configure-aws-credentials", without.index("\n  deploy:\n"))
        login_end = without.index("\n      - ", login + 10) + 1
        moved = without[:login_end] + block + without[login_end:]
        wf.write_text(moved, encoding="utf-8")
        self.assert_scan_fails(t, "검사 step이 AWS 로그인 뒤에 있다")


class RequiredSettingsScopeRules(unittest.TestCase):
    """job 단위 scope 규칙(RPL-393 2차). 규칙마다 실패 시험 1개."""

    def scan_platform_infra(self, t):
        return run_tool(["scan", "--repo", "platform-infra", "--root", str(t.dir)], config_path=t.write_config())

    def test_environment_scope_mismatch_fails(self):
        # dev-plan에 있던 DEV_PLAN_ROLE_ARN을 dev-infra-apply로 옮기면 plan job의 참조가 scope에 없다
        t = TempRepo(self)
        plan = pi_item(t.cfg, ("dev", "environments", "dev-plan"))["items"]
        infra = pi_item(t.cfg, ("dev", "environments", "dev-infra-apply"))["items"]
        moved = [it for it in plan if it["name"] == "DEV_PLAN_ROLE_ARN"][0]
        plan[:] = [it for it in plan if it is not moved]
        infra.append(moved)
        code, out = self.scan_platform_infra(t)
        self.assertEqual(code, 1, out)
        self.assertIn("DEV_PLAN_ROLE_ARN 선언 scope 불일치", out)

    def test_job_without_environment_cannot_use_environment_scope(self):
        # environment를 지운 job은 repository scope만 본다. dev-infra-apply 전용 이름은 통과하면 안 된다
        t = TempRepo(self)
        wf = t.workflow("dev-terraform-apply.yml")
        text = wf.read_text(encoding="utf-8")
        self.assertIn("    environment: dev-infra-apply\n", text)
        wf.write_text(text.replace("    environment: dev-infra-apply\n", "", 1), encoding="utf-8")
        code, out = self.scan_platform_infra(t)
        self.assertEqual(code, 1, out)
        self.assertIn("DEV_TERRAFORM_CI_ROLE_ARN", out)

    def test_dynamic_environment_passes_but_is_marked_unclear(self):
        t = TempRepo(self)
        wf = t.workflow("dev-terraform-apply.yml")
        text = wf.read_text(encoding="utf-8")
        wf.write_text(text.replace("    environment: dev-infra-apply\n", "    environment: ${{ inputs.env }}\n", 1), encoding="utf-8")
        code, out = self.scan_platform_infra(t)
        self.assertEqual(code, 0, out)
        self.assertIn("동적 environment", out)

    def test_check_step_with_if_fails(self):
        t = TempRepo(self)
        wf = t.workflow("dev-ecs-release.yml")
        text = wf.read_text(encoding="utf-8")
        old = "        run: |\n          set -euo pipefail\n          missing=0\n"
        self.assertGreaterEqual(text.count(old), 1)
        wf.write_text(text.replace(old, "        if: ${{ always() }}\n" + old, 1), encoding="utf-8")
        code, out = self.scan_platform_infra(t)
        self.assertEqual(code, 1, out)
        self.assertIn("허용되지 않은 키 if", out)

    def test_check_step_with_continue_on_error_fails(self):
        t = TempRepo(self)
        wf = t.workflow("dev-ecs-release.yml")
        text = wf.read_text(encoding="utf-8")
        old = "        run: |\n          set -euo pipefail\n          missing=0\n"
        wf.write_text(text.replace(old, "        continue-on-error: true\n" + old, 1), encoding="utf-8")
        code, out = self.scan_platform_infra(t)
        self.assertEqual(code, 1, out)
        self.assertIn("continue-on-error", out)

    def test_check_step_body_change_fails(self):
        t = TempRepo(self)
        wf = t.workflow("dev-lambda-release.yml")
        text = wf.read_text(encoding="utf-8")
        self.assertEqual(text.count('[[ "$missing" == "0" ]]'), 2)
        wf.write_text(text.replace('[[ "$missing" == "0" ]]', "true", 1), encoding="utf-8")
        code, out = self.scan_platform_infra(t)
        self.assertEqual(code, 1, out)
        self.assertIn("표준 본문과 다르다", out)

    def test_multiline_expression_fails_in_platform_infra(self):
        t = TempRepo(self)
        wf = t.workflow("dev-terraform-apply.yml")
        text = wf.read_text(encoding="utf-8")
        wf.write_text(text + "\n# 마커\n", encoding="utf-8")
        text2 = text.replace("    environment: dev-infra-apply\n",
                             "    environment: dev-infra-apply\n    env:\n      X: ${{\n        vars.DEV_TERRAFORM_CI_ROLE_ARN }}\n", 1)
        wf.write_text(text2, encoding="utf-8")
        code, out = self.scan_platform_infra(t)
        self.assertEqual(code, 1, out)
        self.assertIn("여러 줄 표현식", out)

    def test_reusable_job_name_list_must_match_check_step(self):
        # 재사용 gate에 없는 검사 step 이름이 생기면(선언 밖 이름) 실패
        t = TempRepo(self)
        wf = t.workflow("dev-ecs-release.yml")
        text = wf.read_text(encoding="utf-8")
        wf.write_text(text.replace("          REQUIRED_SETTING_DEV_ECR_REPOSITORY: ${{ vars.DEV_ECR_REPOSITORY != '' }}\n",
                                   "          REQUIRED_SETTING_DEV_ECR_REPOSITORY: ${{ vars.DEV_ECR_REPOSITORY != '' }}\n"
                                   "          REQUIRED_SETTING_DEV_NOT_DECLARED: ${{ vars.DEV_NOT_DECLARED != '' }}\n", 1), encoding="utf-8")
        code, out = self.scan_platform_infra(t)
        self.assertEqual(code, 1, out)
        self.assertIn("DEV_NOT_DECLARED", out)


class RequiredSettingsStepShell(unittest.TestCase):
    def _run_step(self, workflow, job, env_names, values):
        doc = yaml.safe_load((WORKFLOWS / workflow).read_text(encoding="utf-8"))
        steps = doc["jobs"][job]["steps"]
        step = next(s for s in steps if s.get("name", "").startswith(CHECK_STEP))
        env = {"PATH": os.environ.get("PATH", "/usr/bin:/bin")}
        env.update({f"REQUIRED_SETTING_{n}": ("true" if values[n] else "false") for n in env_names})
        proc = subprocess.run(["bash", "-c", step["run"]], env=env, capture_output=True, text=True, timeout=30)
        # GitHub 주석(::error::)은 표준 출력으로 나가므로 두 스트림을 함께 본다
        proc.output = proc.stdout + proc.stderr
        return proc

    def test_all_present_exits_zero(self):
        names = ["DEV_PUBLISHER_ROLE_ARN", "AWS_REGION", "DEV_AWS_ACCOUNT_ID", "DEV_ECR_REPOSITORY"]
        proc = self._run_step("dev-ecs-release.yml", "publish", names, {n: True for n in names})
        self.assertEqual(proc.returncode, 0, proc.stderr)

    def test_one_missing_exits_one_and_prints_name_only(self):
        names = ["DEV_PUBLISHER_ROLE_ARN", "AWS_REGION", "DEV_AWS_ACCOUNT_ID", "DEV_ECR_REPOSITORY"]
        values = {n: True for n in names}
        values["AWS_REGION"] = False
        proc = self._run_step("dev-ecs-release.yml", "publish", names, values)
        self.assertEqual(proc.returncode, 1)
        self.assertIn("AWS_REGION", proc.output)
        self.assertNotIn("true", proc.output)
        self.assertNotIn("false", proc.output)

    def test_lambda_release_missing_artifact_bucket(self):
        names = ["DEV_AWS_ACCOUNT_ID", "AWS_REGION", "DEV_LAMBDA_ARTIFACT_BUCKET"]
        values = {n: True for n in names}
        values["DEV_LAMBDA_ARTIFACT_BUCKET"] = False
        proc = self._run_step("dev-lambda-release.yml", "release", names, values)
        self.assertEqual(proc.returncode, 1)
        self.assertIn("DEV_LAMBDA_ARTIFACT_BUCKET", proc.output)


class RequiredSettingsNoValueLeak(unittest.TestCase):
    def test_declaration_has_no_account_number_or_arn(self):
        text = CONFIG.read_text(encoding="utf-8")
        self.assertIsNone(re.search(r"\d{12}", text))
        self.assertNotIn("arn:", text)
        self.assertNotIn("ghp_", text)

    def test_check_steps_only_compare_to_empty_string(self):
        pat = re.compile(r"^REQUIRED_SETTING_[A-Z0-9_]+: \$\{\{ vars\.[A-Z0-9_]+ != '' \}\}$")
        for wf in ("dev-ecs-release.yml", "dev-lambda-release.yml"):
            doc = yaml.safe_load((WORKFLOWS / wf).read_text(encoding="utf-8"))
            for job_name, job in doc["jobs"].items():
                for step in job.get("steps", []):
                    if not str(step.get("name", "")).startswith(CHECK_STEP):
                        continue
                    for key, value in step.get("env", {}).items():
                        self.assertTrue(key.startswith("REQUIRED_SETTING_"), f"{wf}:{job_name} {key}")
                        self.assertRegex(f"{key}: {value}", pat)


if __name__ == "__main__":
    unittest.main()
