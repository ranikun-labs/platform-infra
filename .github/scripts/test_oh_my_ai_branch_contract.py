"""RPL-499: oh-my-ai 브랜치 계약(Owner 확정)이 variables.tf의 ruleset 값과 맞는지 정적으로 검사한다.

계약:
- dev: 기본 브랜치 예정이자 AI 통합 브랜치. dev로 들어가는 PR은 Rebase merge만 쓴다(protect-dev = rebase).
- main: 안정 릴리스 브랜치. dev -> main PR은 Merge commit만 쓴다(protect-main = merge).
- master: 레거시. 보호가 빠지면 안 된다(protect-master-ref 존재, refs/heads/master 대상).

네트워크·Terraform을 쓰지 않는다. variables.tf를 텍스트로 읽는다.
"""

import re
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
VARIABLES = ROOT / "environments/dev/github-repo-settings/variables.tf"


def oh_my_ai_block(text):
    start = text.index('    "oh-my-ai" = {')
    end = text.index("\n    }\n", start) + len("\n    }\n")
    return text[start:end]


def ruleset_entry(block, name):
    """extra_rulesets 안의 "name" = { ... } 항목 본문을 돌려준다. 없으면 None."""
    marker = f'        "{name}" = {{'
    if marker not in block:
        return None
    start = block.index(marker)
    end = block.index("\n        }\n", start) + len("\n        }\n")
    return block[start:end]


def allowed_merge_methods(entry):
    match = re.search(r"allowed_merge_methods = \[([^\]]*)\]", entry)
    if match is None:
        return None
    return re.findall(r'"([a-z]+)"', match.group(1))


class OhMyAiBranchContractTest(unittest.TestCase):
    def setUp(self):
        self.block = oh_my_ai_block(VARIABLES.read_text(encoding="utf-8"))

    def test_protect_main_allows_only_merge_commit(self):
        entry = ruleset_entry(self.block, "protect-main")
        self.assertIsNotNone(entry, "protect-main ruleset 항목이 없다")
        self.assertEqual(allowed_merge_methods(entry), ["merge"])

    def test_protect_dev_allows_only_rebase(self):
        entry = ruleset_entry(self.block, "protect-dev")
        self.assertIsNotNone(entry, "protect-dev ruleset 항목이 없다")
        self.assertEqual(allowed_merge_methods(entry), ["rebase"])

    def test_protect_master_ref_exists_and_targets_master(self):
        entry = ruleset_entry(self.block, "protect-master-ref")
        self.assertIsNotNone(entry, "protect-master-ref ruleset 항목이 없다(기본 브랜치 전환 전 필수)")
        self.assertIn('include                = ["refs/heads/master"]', entry)


    def test_stage2_rulesets_enabled_for_activation(self):
        # RPL-499 2단계 활성화: 세 명시 ruleset이 켜져 있어야 module이 create 3을 만든다.
        for name in ("protect-master-ref", "protect-dev", "protect-main"):
            with self.subTest(ruleset=name):
                entry = ruleset_entry(self.block, name)
                self.assertIsNotNone(entry, f"{name} 항목이 없다")
                self.assertIn("enabled                = true", entry)
                self.assertNotIn("enabled                = false", entry)

    def test_protect_master_unchanged(self):
        # 28459557(protect-master)은 이 변경에서 바꾸지 않는다. enabled 줄이 없으면 module 기본값 true다.
        entry = ruleset_entry(self.block, "protect-master")
        self.assertIsNotNone(entry, "protect-master 항목이 없다")
        self.assertIn("ruleset_id             = 28459557", entry)
        self.assertIn('include                = ["~DEFAULT_BRANCH"]', entry)
        self.assertNotIn("enabled", entry)

    def test_zero_approvals_on_three_explicit_rulesets(self):
        # 계약: dev는 승인 0(AI 병합), main은 승인 0(거버넌스로 강제), master-ref는 승인 0.
        for name in ("protect-master-ref", "protect-dev", "protect-main"):
            with self.subTest(ruleset=name):
                entry = ruleset_entry(self.block, name)
                self.assertIn("required_approving_review_count = 0", entry)

    def test_required_checks_on_three_explicit_rulesets(self):
        for name in ("protect-master-ref", "protect-dev", "protect-main"):
            with self.subTest(ruleset=name):
                entry = ruleset_entry(self.block, name)
                self.assertIn('required_status_checks = ["All scripts/test-* on Node 22", "validate-source"]', entry)

    def test_module_creates_only_enabled_extra_rulesets(self):
        # module 정적 확인: extra 리소스는 enabled인 항목만 for_each로 만든다(off면 0개).
        module = (ROOT / "modules/github-repo-settings/main.tf").read_text(encoding="utf-8")
        self.assertIn("if cfg.rulesets_enabled && rs.enabled", module)
        self.assertIn('resource "github_repository_ruleset" "extra" {\n  for_each    = local.extra_rulesets', module)


if __name__ == "__main__":
    unittest.main()
