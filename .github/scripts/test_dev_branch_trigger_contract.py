"""RPL-499: DEV Terraform 실행 기준을 main에서 dev로 옮긴 계약을 정적으로 확인한다.

- DEV plan·apply 워크플로는 dev push에서만 돈다(main push는 DEV apply를 하지 않는다).
- 다른 저장소 설정 워크플로는 environment 배포 브랜치 정책(main 전용)과 맞추기 위해 main에 남긴다.
- main 대상 PR은 같은 저장소의 dev 브랜치에서만 온다는 guard가 있고, PR 코드를 checkout하지 않는다.
"""
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
WF = ROOT / ".github" / "workflows"
DEV_WORKFLOWS = ["dev-platform-plan.yml", "dev-shared-plan.yml", "dev-terraform-apply.yml"]
SETTINGS_WORKFLOWS = ["dev-github-settings-plan.yml", "dev-github-settings-apply.yml"]


def read(name):
    return (WF / name).read_text(encoding="utf-8")


class DevTriggerTest(unittest.TestCase):
    def test_dev_workflows_trigger_only_on_dev_push(self):
        for name in DEV_WORKFLOWS:
            text = read(name)
            self.assertNotIn("refs/heads/main", text, name)
            self.assertNotIn("branches: [main]", text, name)
        self.assertIn("branches: [dev]", read("dev-platform-plan.yml"))
        self.assertIn("branches: [dev]", read("dev-shared-plan.yml"))

    def test_dev_apply_gate_requires_dev_ref(self):
        self.assertIn("github.ref == 'refs/heads/dev'", read("dev-terraform-apply.yml"))

    def test_concurrency_group_is_unchanged(self):
        self.assertIn("group: dev-terraform-platform", read("dev-platform-plan.yml"))

    def test_settings_workflows_stay_on_main_until_environment_policy_changes(self):
        # dev-github-settings 배포 브랜치 정책은 main 전용이다(check_dev_github_settings_environment.sh).
        # 여기만 dev로 바꾸면 environment 게이트에서 거부된다. 정책을 먼저 바꾸는 별도 변경에서 옮긴다.
        for name in SETTINGS_WORKFLOWS:
            self.assertIn("refs/heads/main", read(name), name)


class MainSourceGuardTest(unittest.TestCase):
    def setUp(self):
        self.text = read("main-source-guard.yml")

    def test_uses_pull_request_target_on_main_only(self):
        self.assertIn("pull_request_target:", self.text)
        self.assertIn("branches: [main]", self.text)
        for event in ["opened", "synchronize", "reopened", "edited"]:
            self.assertIn(event, self.text)

    def test_does_not_checkout_pr_code_and_has_no_permissions(self):
        self.assertNotIn("actions/checkout", self.text)
        self.assertIn("permissions: {}", self.text)
        self.assertNotIn("pull_request.head.sha", self.text)

    def test_job_name_is_fixed_for_required_check(self):
        self.assertIn("  main-source:\n    name: main-source\n", self.text)

    def test_allows_only_same_repo_dev_head(self):
        self.assertIn('"$HEAD_REPO" = "$BASE_REPO"', self.text)
        self.assertIn('"$HEAD_REF" = "dev"', self.text)


if __name__ == "__main__":
    unittest.main()
