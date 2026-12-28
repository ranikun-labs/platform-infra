"""RPL-541: 가져오기(import)와 제자리 변경이 같이 있는 plan을 변경 요약이 가리지 않는지 검사한다.

예전 구분 규칙은 importing이 있으면 무조건 "import"였다. 그래서 가져온 뒤 바뀌는 environment(update)가
요약 표에서 import 행으로만 보였다. 이 시험은 합성 plan JSON(값 없는 모양만)으로 구분 행을 확인한다.

Run: python3 -m unittest discover -s .github/scripts -p 'test_settings_plan_summary_import.py' -v
Needs bash and jq only. No Terraform, network, or real values.
"""

import json
import os
import subprocess
import tempfile
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent
SUMMARY = HERE / "settings_plan_summary.sh"

MANAGED = 'module.repo_settings.github_repository_environment.managed["oh-my-ai/ai-review"]'
POLICY = 'module.repo_settings.github_repository_environment_deployment_policy.this["oh-my-ai/ai-review/dev"]'


def plan_with(changes):
    return {"format_version": "1.2", "planned_values": {}, "resource_changes": changes}


def run_summary(plan):
    with tempfile.TemporaryDirectory() as tmp:
        path = Path(tmp) / "plan.json"
        path.write_text(json.dumps(plan))
        return subprocess.run(
            ["bash", str(SUMMARY), str(path)],
            env={"PATH": os.environ["PATH"]},
            capture_output=True,
            text=True,
            check=False,
        )


class ImportAndUpdateSummary(unittest.TestCase):
    def setUp(self):
        self.plan = plan_with([
            {
                "address": MANAGED,
                "type": "github_repository_environment",
                "change": {
                    "actions": ["update"],
                    "importing": {"id": "oh-my-ai:ai-review"},
                    "before": {"reviewers": [], "can_admins_bypass": True},
                    "after": {"reviewers": [{"users": [1]}], "can_admins_bypass": False},
                },
            },
            {
                "address": POLICY,
                "type": "github_repository_environment_deployment_policy",
                "change": {"actions": ["create"], "before": None, "after": {"branch_pattern": "dev"}},
            },
        ])

    def test_import_with_update_is_counted_as_import_update(self):
        result = run_summary(self.plan)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("| import+update | 1 |", result.stdout)
        self.assertIn("| import | 0 |", result.stdout)
        self.assertIn("| create | 1 |", result.stdout)
        self.assertIn(f"| `{MANAGED}` | import+update | update |", result.stdout)

    def test_import_only_stays_import(self):
        plan = plan_with([
            {
                "address": MANAGED,
                "type": "github_repository_environment",
                "change": {"actions": ["no-op"], "importing": {"id": "oh-my-ai:ai-review"}, "before": {}, "after": {}},
            }
        ])
        result = run_summary(plan)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("| import | 1 |", result.stdout)
        self.assertIn("| import+update | 0 |", result.stdout)

    def test_import_with_replace_is_counted_not_hidden(self):
        plan = plan_with([
            {
                "address": MANAGED,
                "type": "github_repository_environment",
                "change": {
                    "actions": ["delete", "create"],
                    "importing": {"id": "oh-my-ai:ai-review"},
                    "before": {}, "after": {},
                },
            }
        ])
        result = run_summary(plan)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("| import+delete+create | 1 |", result.stdout)
        self.assertIn("| replace | 0 |", result.stdout)
        self.assertIn(f"| `{MANAGED}` | import+delete+create | delete -> create |", result.stdout)

    def test_protected_attribute_names_still_listed_without_values(self):
        result = run_summary(self.plan)
        self.assertIn("can_admins_bypass (값 변경, 방향 판단 필요)", result.stdout)
        self.assertNotIn("133", result.stdout)
        self.assertNotIn('"branch_pattern": "dev"', result.stdout)


if __name__ == "__main__":
    unittest.main()
