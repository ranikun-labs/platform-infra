"""Equivalence of the Quick Tunnel verdict in the release jq guard and the Terraform rules.

Both sides read the same fixture: scripts/tests/fixtures/quick-tunnel/cases.json (placeholder values only).
- This test runs the jq filter shipped in .github/workflows/dev-ecs-release.yml on every case.
- tests/matrix.tftest.hcl in modules/gateway-quick-tunnel-rules runs the Terraform rules on the same cases.
If either side drifts from the expectation, its test fails; the expectation itself lives only in cases.json.

Run: python3 -m unittest scripts/tests/test_quick_tunnel_equivalence.py
"""

import json
import re
import shutil
import subprocess
import unittest
from pathlib import Path

REPO = Path(__file__).resolve().parents[2]
WORKFLOW = REPO / ".github" / "workflows" / "dev-ecs-release.yml"
CASES = Path(__file__).resolve().parent / "fixtures" / "quick-tunnel" / "cases.json"


def shipped_filter() -> str:
    match = re.search(r"quick_tunnel_filter='([^']*)'", WORKFLOW.read_text(encoding="utf-8"))
    if not match:
        raise AssertionError("quick_tunnel_filter not found in the release workflow")
    return match.group(1)


def load_cases():
    return json.loads(CASES.read_text(encoding="utf-8"))["cases"]


APP = "ranikun-platform-dev-gateway"


def jq_allows(definition) -> bool:
    result = subprocess.run(
        ["jq", "-e", "--arg", "app", APP, shipped_filter()],
        input=json.dumps(definition),
        capture_output=True,
        text=True,
    )
    if result.returncode not in (0, 1):
        raise AssertionError(result.stderr)
    return result.returncode == 0


@unittest.skipIf(shutil.which("jq") is None, "jq is required")
class QuickTunnelEquivalenceTest(unittest.TestCase):
    def test_every_case_has_the_expected_jq_verdict_as_a_task_definition(self):
        mismatches = []
        for case in load_cases():
            wrapper = {"taskDefinition": {"family": "example-gateway", "containerDefinitions": [case["container"]]}}
            verdict = jq_allows(wrapper)
            if verdict != (case["expect"] == "allow"):
                mismatches.append(case["id"])
        self.assertEqual(mismatches, [], "jq verdict differs from the shared expectation")

    def test_bare_definition_form_gives_the_same_verdicts(self):
        for case in load_cases():
            bare = {"family": "example-gateway", "containerDefinitions": [case["container"]]}
            self.assertEqual(jq_allows(bare), case["expect"] == "allow", case["id"])

    def test_fixture_has_both_allowed_and_denied_cases(self):
        expects = {case["expect"] for case in load_cases()}
        self.assertEqual(expects, {"allow", "deny"})


if __name__ == "__main__":
    unittest.main()
