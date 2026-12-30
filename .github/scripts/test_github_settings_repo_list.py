"""RPL-499: 토큰 대상 저장소 목록과 root repositories 맵이 같은지, oh-my-ai 값이 live 조회값과 같은지 정적으로 검사한다.

네트워크·Terraform을 쓰지 않는다. variables.tf와 두 workflow 파일을 텍스트로 읽는다.
"""

import re
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
VARIABLES = ROOT / "environments/dev/github-repo-settings/variables.tf"
WORKFLOWS = [
    ROOT / ".github/workflows/dev-github-settings-plan.yml",
    ROOT / ".github/workflows/dev-github-settings-apply.yml",
]


def repositories_default_block(text):
    start = text.index('variable "repositories"')
    end = text.index("# 기존 배포 브랜치 정책 ID", start)
    return text[start:end]


def repo_keys_from_variables(text):
    block = repositories_default_block(text)
    return set(re.findall(r'^    "([a-z0-9-]+)"\s*= \{', block, flags=re.MULTILINE))


def oh_my_ai_block(text):
    block = repositories_default_block(text)
    start = block.index('    "oh-my-ai" = {')
    end = block.index("\n    }\n", start) + len("\n    }\n")
    return block[start:end]


def oh_my_ai_fe_block(text):
    block = repositories_default_block(text)
    start = block.index('    "oh-my-ai-fe" = {')
    end = block.index("\n    }\n", start) + len("\n    }\n")
    return block[start:end]


def token_allowlist(text):
    lines = text.splitlines()
    idx = next(i for i, line in enumerate(lines) if line.strip() == "repositories: |")
    repos = []
    for line in lines[idx + 1:]:
        match = re.fullmatch(r"\s+([a-z0-9-]+)", line)
        if not match:
            break
        repos.append(match.group(1))
    return repos


class GithubSettingsRepoListTest(unittest.TestCase):
    def setUp(self):
        self.variables = VARIABLES.read_text(encoding="utf-8")

    def test_workflow_allowlists_match_repositories_map(self):
        repo_keys = repo_keys_from_variables(self.variables)
        for workflow in WORKFLOWS:
            with self.subTest(workflow=workflow.name):
                allowlist = token_allowlist(workflow.read_text(encoding="utf-8"))
                self.assertEqual(len(allowlist), len(set(allowlist)), "중복 저장소가 있다")
                self.assertEqual(set(allowlist), repo_keys)

    def test_count_is_fourteen_and_platform_infra_excluded(self):
        self.assertEqual(len(repo_keys_from_variables(self.variables)), 14)
        for workflow in WORKFLOWS:
            with self.subTest(workflow=workflow.name):
                allowlist = token_allowlist(workflow.read_text(encoding="utf-8"))
                self.assertEqual(len(allowlist), 14)
                self.assertNotIn("platform-infra", allowlist)

    def test_oh_my_ai_fe_imports_existing_dev_branch_without_rulesets(self):
        # RPL-499 A안(#86): oh-my-ai-fe의 dev 브랜치는 미리 만들어져 있어 Terraform은 import만 하고 기본 브랜치를 dev로 바꾼다.
        # 브랜치를 새로 만들지 않는다. ruleset·보호 리소스는 0개다.
        block = oh_my_ai_fe_block(self.variables)
        self.assertIn('default_branch    = "dev"', block)
        self.assertIn("dev_branch_exists = true", block)
        self.assertIn("create_dev_branch = false", block)
        self.assertNotIn("dev_source_branch", block)
        self.assertIn("rulesets_enabled  = false", block)
        self.assertNotIn("dev_ruleset_enabled", block)
        self.assertNotIn("dev_ruleset_create", block)
        self.assertNotIn("extra_rulesets", block)
        self.assertNotIn("ruleset_id", block)

    def test_oh_my_ai_import_values_match_live_settings(self):
        block = oh_my_ai_block(self.variables)
        # 기본 브랜치 dev(RPL-499 3단계), dev 존재, dev ruleset 없음(새로 만들지 않는다).
        self.assertIn('default_branch         = "dev"', block)
        self.assertIn("dev_branch_exists      = true", block)
        self.assertIn("dev_ruleset_enabled    = false", block)
        # ruleset 28459557 본문: ~DEFAULT_BRANCH, deletion, non_fast_forward, PR 승인 0, rebase만, 필수 체크 2개, update 없음.
        self.assertIn("ruleset_id             = 28459557", block)
        self.assertIn('include                = ["~DEFAULT_BRANCH"]', block)
        self.assertIn("deletion               = true", block)
        self.assertIn("non_fast_forward       = true", block)
        self.assertIn("update                 = false", block)
        self.assertIn('pull_request           = { required_approving_review_count = 0, allowed_merge_methods = ["rebase"] }', block)
        self.assertIn('required_status_checks = ["All scripts/test-* on Node 22", "validate-source"]', block)
        # import되는 ruleset_id는 하나뿐이다(protect-master). 2단계 정의는 ruleset_id가 없고 enabled = false다.
        self.assertEqual(block.count("ruleset_id"), 1)
        self.assertIn('"protect-master" = {', block)

    def test_stage2_explicit_rulesets_defined_and_enabled(self):
        block = oh_my_ai_block(self.variables)
        # protect-main은 dev -> main 승격이라 merge commit만 허용한다(RPL-499 브랜치 계약). 나머지는 rebase.
        expected = {
            "protect-master-ref": ("refs/heads/master", "rebase"),
            "protect-dev": ("refs/heads/dev", "rebase"),
            "protect-main": ("refs/heads/main", "merge"),
        }
        for name, (ref, method) in expected.items():
            with self.subTest(ruleset=name):
                start = block.index(f'        "{name}" = {{')
                end = block.index("\n        }\n", start) + len("\n        }\n")
                entry = block[start:end]
                self.assertIn(f'include                = ["{ref}"]', entry)
                self.assertIn("enabled                = true", entry)
                self.assertNotIn("ruleset_id", entry)
                self.assertIn("deletion               = true", entry)
                self.assertIn("non_fast_forward       = true", entry)
                self.assertIn("update                 = false", entry)
                self.assertIn(f'pull_request           = {{ required_approving_review_count = 0, allowed_merge_methods = ["{method}"] }}', entry)
                self.assertIn('required_status_checks = ["All scripts/test-* on Node 22", "validate-source"]', entry)
        # 28459557 본문은 2단계에서도 그대로다.
        self.assertIn('include                = ["~DEFAULT_BRANCH"]', block)
        # 2단계 활성화(RPL-499): 명시 3개만 enabled = true다. protect-master는 enabled 줄이 없다(기본 true, 변경 없음).
        self.assertEqual(block.count("enabled                = true"), 3)
        self.assertNotIn("enabled                = false", block)


if __name__ == "__main__":
    unittest.main()
