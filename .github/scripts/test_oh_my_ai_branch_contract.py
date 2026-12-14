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


if __name__ == "__main__":
    unittest.main()
