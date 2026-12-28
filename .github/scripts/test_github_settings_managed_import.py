"""RPL-541: 보호 관리 environment(ai-review) 가져오기 계약을 정적으로 검사한다.

계약:
- 이미 GitHub에 있는 managed environment는 루트 imports.tf의 명시 목록으로만 가져온다.
  모든 managed를 무조건 import하면 없는 environment에서 실패하므로 for_each를 managed 전체로 두지 않는다.
- 명시 목록의 키는 variables.tf의 managed_environment_protection에도 있어야 한다(없으면 import 대상 주소가 코드에 없다).
- 일반 environment import(this)는 managed 대상을 빼야 같은 environment를 두 번 가져오지 않는다.

네트워크·Terraform을 쓰지 않는다. 파일을 텍스트로 읽는다.
"""

import re
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
IMPORTS = ROOT / "environments/dev/github-repo-settings/imports.tf"
VARIABLES = ROOT / "environments/dev/github-repo-settings/variables.tf"
MODULE_MAIN = ROOT / "modules/github-repo-settings/main.tf"

EXPECTED_KEY = "oh-my-ai/ai-review"
EXPECTED_ID = "oh-my-ai:ai-review"


def explicit_map(text):
    """existing_managed_environment_imports = { "k" = "v" ... } 안의 항목을 dict로 돌려준다."""
    match = re.search(r"existing_managed_environment_imports\s*=\s*\{(.*?)\n\s*\}", text, flags=re.S)
    if match is None:
        return None
    return dict(re.findall(r'"([^"]+)"\s*=\s*"([^"]+)"', match.group(1)))


def managed_import_block(text):
    """managed 주소를 가리키는 import 블록 본문을 돌려준다. 없으면 None."""
    for match in re.finditer(r"import\s*\{(.*?)\n\}", text, flags=re.S):
        if "github_repository_environment.managed" in match.group(1):
            return match.group(1)
    return None


def oh_my_ai_block(text):
    start = text.index('    "oh-my-ai" = {')
    end = text.index("\n    }\n", start) + len("\n    }\n")
    return text[start:end]


class ManagedEnvironmentImportContract(unittest.TestCase):
    def setUp(self):
        self.imports = IMPORTS.read_text()
        self.variables = VARIABLES.read_text()

    def test_explicit_list_contains_only_ai_review(self):
        mapping = explicit_map(self.imports)
        self.assertEqual(mapping, {EXPECTED_KEY: EXPECTED_ID})

    def test_managed_import_is_not_for_each_over_all_managed(self):
        block = managed_import_block(self.imports)
        self.assertIsNotNone(block, "managed import 블록이 없다")
        self.assertIn("for_each = local.existing_managed_environment_imports", block)
        self.assertNotIn("managed_environments", block)
        self.assertNotIn("managed_environment_protection", block)

    def test_managed_import_target_and_id_format(self):
        block = managed_import_block(self.imports)
        self.assertIn("to       = module.repo_settings.github_repository_environment.managed[each.key]", block)
        self.assertIn("id       = each.value", block)

    def test_explicit_key_is_declared_in_variables(self):
        oh = oh_my_ai_block(self.variables)
        self.assertIn('managed_environment_protection = {', oh)
        self.assertIn('"ai-review" = {', oh)
        self.assertIn("reviewer_user_ids = [133094660]", oh)
        self.assertIn("can_admins_bypass = false", oh)

    def test_general_environment_import_excludes_managed(self):
        self.assertIn(
            "if !contains(keys(var.repositories[v.repo].managed_environment_protection), v.env)",
            self.imports,
        )

    def test_module_comment_no_longer_says_environment_must_be_absent(self):
        module_text = MODULE_MAIN.read_text()
        self.assertNotIn("environment가 GitHub에 없음을 확인한다(없어야 정상)", module_text)
        self.assertNotIn("이 PR은 새 environment만 다룬다", module_text)


if __name__ == "__main__":
    unittest.main()
