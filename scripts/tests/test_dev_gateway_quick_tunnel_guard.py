"""Regression tests for the gateway Quick Tunnel guard in .github/workflows/dev-ecs-release.yml.

The filter is extracted from the workflow itself, so the tested text is the shipped text. Fixtures under
fixtures/gateway-td are placeholder-only task definitions (no real ARNs, env values or account data).
Run: python3 -m unittest scripts/tests/test_dev_gateway_quick_tunnel_guard.py
"""

import re
import shutil
import subprocess
import unittest
from pathlib import Path

REPO = Path(__file__).resolve().parents[2]
WORKFLOW = REPO / ".github" / "workflows" / "dev-ecs-release.yml"
FIXTURES = Path(__file__).resolve().parent / "fixtures" / "gateway-td"


def shipped_filter() -> str:
    text = WORKFLOW.read_text(encoding="utf-8")
    match = re.search(r"quick_tunnel_filter='([^']*)'", text)
    if not match:
        raise AssertionError("quick_tunnel_filter not found in the release workflow")
    return match.group(1)


@unittest.skipIf(shutil.which("jq") is None, "jq is required")
class GatewayQuickTunnelGuardTest(unittest.TestCase):
    def passes(self, fixture: str) -> bool:
        result = subprocess.run(
            ["jq", "-e", "--arg", "app", "ranikun-platform-dev-gateway", shipped_filter(), str(FIXTURES / fixture)],
            capture_output=True,
            text=True,
        )
        self.assertIn(result.returncode, (0, 1), result.stderr)
        return result.returncode == 0

    def test_quick_free_baseline_with_cors_json_passes(self):
        # Regression: SPRING_APPLICATION_JSON carries the key add-to-simple-url-handler-mapping (contains "-url").
        self.assertTrue(self.passes("quickfree_cors.json"))

    def test_quick_free_named_tunnel_passes(self):
        self.assertTrue(self.passes("quickfree_named_only.json"))

    def test_bare_candidate_definition_passes(self):
        self.assertTrue(self.passes("quickfree_candidate_bare.json"))

    def test_quick_tunnel_container_name_is_rejected(self):
        self.assertFalse(self.passes("quick_name_cloudflared_quick.json"))

    def test_quick_tunnel_url_flag_is_rejected(self):
        self.assertFalse(self.passes("quick_command_url.json"))

    def test_tunnel_url_environment_is_rejected(self):
        self.assertFalse(self.passes("quick_tunnel_url_env.json"))

    def test_entrypoint_url_equals_form_is_rejected(self):
        self.assertFalse(self.passes("quick_entrypoint_url_equals.json"))

    def test_hello_world_flag_is_rejected(self):
        self.assertFalse(self.passes("quick_hello_world.json"))

    def test_trycloudflare_value_is_rejected(self):
        self.assertFalse(self.passes("quick_trycloudflare_value.json"))


if __name__ == "__main__":
    unittest.main()
