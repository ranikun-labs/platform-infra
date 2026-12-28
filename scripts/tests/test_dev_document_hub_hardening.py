"""Static checks for the document hub hardening (RPL-633). No terraform binary and no AWS call.

Run: python3 -B -m unittest scripts/tests/test_dev_document_hub_hardening.py
The terraform test files under environments/dev/document-hub/tests/ carry the same assertions for a CI run with terraform.
"""

import re
import unittest
from pathlib import Path

REPO = Path(__file__).resolve().parents[2]
HUB = REPO / "environments" / "dev" / "document-hub"
DOC = REPO / "docs" / "dev-lambda-release.md"
HUB_ALARM_OPS = ["BatchGetItem", "GetItem", "PutItem", "Query", "TransactWriteItems", "UpdateItem"]


def _block(text, header):
    start = text.index(header)
    depth = 0
    for i in range(text.index("{", start), len(text)):
        if text[i] == "{":
            depth += 1
        elif text[i] == "}":
            depth -= 1
            if depth == 0:
                return text[start:i + 1]
    raise AssertionError(f"unterminated block: {header}")


class DocumentHubHardeningTest(unittest.TestCase):
    def test_table_pitr_sets_35_day_recovery_period(self):
        pitr = _block((HUB / "main.tf").read_text(encoding="utf-8"), "point_in_time_recovery {")
        self.assertRegex(pitr, r"recovery_period_in_days\s*=\s*35\b")

    def test_system_errors_total_fills_missing_operations_with_zero(self):
        text = (HUB / "alarms.tf").read_text(encoding="utf-8")
        self.assertIn('"FILL(m${i},0)"', text)
        self.assertNotIn('"m${i}"', text)

    def test_system_errors_total_has_no_bare_sum_in_tests(self):
        tests = (HUB / "tests" / "extra_alarms.tftest.hcl").read_text(encoding="utf-8")
        self.assertNotIn('"m0+m1+m2+m3+m4+m5"', tests)
        expected = "+".join(f"FILL(m{i},0)" for i in range(len(HUB_ALARM_OPS)))
        self.assertIn(expected, tests)

    def test_release_doc_past_tense_for_old_ownership(self):
        text = DOC.read_text(encoding="utf-8")
        self.assertRegex(text, r"Terraform이 두 별칭\(`web`, `mcp`\)의 버전을 .*관리했고")
        self.assertRegex(text, r"되돌리려 했다")
        self.assertNotRegex(text, r"되돌리려 한다\.")


if __name__ == "__main__":
    unittest.main()
