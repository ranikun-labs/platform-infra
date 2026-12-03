"""Behavior tests for scripts/dev-terraform with stubbed aws and terraform binaries.

Run: python3 -m unittest scripts/tests/test_dev_terraform.py
Covers the plan -> apply digest handshake, including uppercase digests (the script lowercases them) and the
BSD-compatible chmod call. No AWS or Terraform binary is needed.
"""

import hashlib
import os
import shutil
import stat
import subprocess
import tempfile
import unittest
from pathlib import Path

REPO = Path(__file__).resolve().parents[2]
SCRIPT = REPO / "scripts" / "dev-terraform"
ACCOUNT = "111122223333"
ROLE = "example-dev-plan-role"

AWS_STUB = """#!/bin/sh
printf '%s\\t%s\\n' '{account}' 'arn:aws:sts::{account}:assumed-role/{role}/session'
"""

TERRAFORM_STUB = """#!/bin/sh
# Records every invocation; on plan writes the -out file; on apply succeeds.
echo "$@" >> "$STUB_LOG"
case " $* " in
  *" plan "*)
    for a in "$@"; do case "$a" in -out=*) printf 'fake-plan-bytes' > "${a#-out=}" ;; esac; done ;;
esac
exit 0
"""


class DevTerraformScriptTest(unittest.TestCase):
    def setUp(self):
        self.tmp = Path(tempfile.mkdtemp(prefix="dev-terraform-test-"))
        self.bin = self.tmp / "bin"
        self.bin.mkdir()
        self.log = self.tmp / "stub.log"
        self.plans = self.tmp / "plans"
        self.plans.mkdir()
        (self.bin / "aws").write_text(AWS_STUB.format(account=ACCOUNT, role=ROLE))
        (self.bin / "terraform").write_text(TERRAFORM_STUB)
        for name in ("aws", "terraform"):
            (self.bin / name).chmod(0o755)
        self.env = {
            **{k: v for k, v in os.environ.items() if k not in ("TF_CLI_ARGS",)},
            "PATH": f"{self.bin}{os.pathsep}{os.environ['PATH']}",
            "DEV_AWS_ACCOUNT_ID": ACCOUNT,
            "DEV_AWS_ROLE_NAME": ROLE,
            "DEV_STATE_BUCKET": "example-state-bucket",
            "DEV_STATE_REGION": "ap-northeast-2",
            "STUB_LOG": str(self.log),
        }

    def test_plan_passes_committed_pinned_vars_last(self):
        # platform has a committed dev-pinned.tfvars; it must be the last -var-file on the plan command line.
        plan = self.plans / "platform.tfplan"
        self.assertEqual(self.run_script("plan", "platform", str(plan)).returncode, 0)
        plan_line = [line for line in self.log.read_text().splitlines() if " plan " in f" {line} "][-1]
        self.assertIn("dev-pinned.tfvars", plan_line)
        self.assertTrue(plan_line.rstrip().endswith("-out=" + str(plan)))
        self.assertRegex(plan_line, r"-var-file=\S*dev-pinned\.tfvars -out=")

    def run_script(self, *args):
        return subprocess.run(
            ["bash", str(SCRIPT), *args], env=self.env, capture_output=True, text=True
        )

    def test_plan_records_context_with_sha256_and_private_mode(self):
        plan = self.plans / "shared.tfplan"
        result = self.run_script("plan", "shared", str(plan))
        self.assertEqual(result.returncode, 0, result.stderr)
        expected = hashlib.sha256(b"fake-plan-bytes").hexdigest()
        self.assertIn(expected, result.stdout)
        context = (self.plans / "shared.tfplan.dev-context").read_text().splitlines()
        self.assertEqual(context[-1], expected)
        if os.name == "posix":
            self.assertEqual(stat.S_IMODE(plan.stat().st_mode), 0o600)

    def test_apply_accepts_uppercase_reviewed_digest(self):
        plan = self.plans / "shared.tfplan"
        self.assertEqual(self.run_script("plan", "shared", str(plan)).returncode, 0)
        digest = hashlib.sha256(b"fake-plan-bytes").hexdigest().upper()
        result = self.run_script("apply", "shared", str(plan), digest)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("apply", self.log.read_text())

    def test_apply_rejects_mismatched_digest(self):
        plan = self.plans / "shared.tfplan"
        self.assertEqual(self.run_script("plan", "shared", str(plan)).returncode, 0)
        wrong = "0" * 64
        result = self.run_script("apply", "shared", str(plan), wrong)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("Plan context does not match", result.stderr)


    def test_shasum_fallback_when_sha256sum_is_absent(self):
        # Force the macOS path: a PATH with shasum but no sha256sum. Only the tools the script needs are linked.
        shasum = shutil.which("shasum")
        if shasum is None:
            self.skipTest("shasum is not installed (Linux without perl shasum)")
        fallback = self.tmp / "fallback-bin"
        fallback.mkdir()
        for tool in ("bash", "dirname", "basename", "mktemp", "cat", "cp", "rm", "chmod", "tr", "mkdir"):
            found = shutil.which(tool)
            self.assertIsNotNone(found, tool)
            (fallback / tool).symlink_to(found)
        (fallback / "shasum").symlink_to(shasum)
        for name in ("aws", "terraform"):
            (fallback / name).write_text((self.bin / name).read_text())
            (fallback / name).chmod(0o755)
        self.assertIsNone(shutil.which("sha256sum", path=str(fallback)))
        env = {**self.env, "PATH": str(fallback)}
        plan = self.plans / "shared.tfplan"
        result = subprocess.run(["bash", str(SCRIPT), "plan", "shared", str(plan)], env=env, capture_output=True, text=True)
        self.assertEqual(result.returncode, 0, result.stderr)
        expected = hashlib.sha256(b"fake-plan-bytes").hexdigest()
        self.assertIn(expected, result.stdout)
        self.assertEqual((self.plans / "shared.tfplan.dev-context").read_text().splitlines()[-1], expected)


if __name__ == "__main__":
    unittest.main()
