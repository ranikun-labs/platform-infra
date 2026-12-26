"""Behavior tests for the document-hub release (RPL-633): two aliases, web then mcp, on scripts/dev-lambda-release/*.sh.

The hub moves the aliases `web` and `mcp` to one published version. The fake `aws` below keys answers by the alias name
(`n=<alias>`) as well as the qualifier, query and version-id. Answers are consumed in order; the last answer repeats.
No AWS call is made. The finance and carelog flow is covered by test_dev_lambda_release.py, which is not changed.

Run: python3 -m unittest discover -s scripts/tests -p 'test_dev_lambda_release_hub.py' -v
"""

import base64
import hashlib
import json
import os
import shutil
import stat
import subprocess
import sys
import tempfile
import unittest
import zipfile
from pathlib import Path

REPO = Path(__file__).resolve().parents[2]
SCRIPTS = REPO / "scripts" / "dev-lambda-release"
HEAD_SHA = subprocess.run(
    ["git", "-C", str(REPO), "rev-parse", "HEAD"], capture_output=True, text=True, check=True
).stdout.strip()
SHA_A = "a" * 40
FN = "dev-platform-document-hub"
BUCKET = "example-dev-lambda-artifacts"
REGION = "ap-northeast-2"
REPO_NAME = "ranikun-labs/platform-services"

FAKE_AWS = """#!{python}
import itertools, json, os, sys
args = sys.argv[1:]
with open(os.environ["FAKE_AWS_LOG"], "a") as f:
    f.write(" ".join(args) + "\\n")
with open(os.environ["FAKE_AWS_SCRIPT"]) as f:
    script = json.load(f)
base = args[0] + " " + args[1]
opts = {{}}
for flag, abbr in (("--name", "n"), ("--qualifier", "q"), ("--query", "query"), ("--version-id", "vid")):
    if flag in args:
        opts[abbr] = args[args.index(flag) + 1]
parts = [f"{{k}}={{opts[k]}}" for k in ("n", "q", "query", "vid") if k in opts]
candidates = []
for n in range(len(parts), -1, -1):
    for combo in itertools.combinations(parts, n):
        candidates.append(" ".join([base] + list(combo)))
queue = None
for key in candidates:
    if key in script:
        queue = script[key]
        break
if queue is None:
    sys.stderr.write("UNMOCKED " + base + "\\n")
    sys.exit(99)
state_path = os.environ["FAKE_AWS_STATE"]
try:
    with open(state_path) as f:
        counts = json.load(f)
except FileNotFoundError:
    counts = {{}}
idx = counts.get(key, 0)
counts[key] = idx + 1
with open(state_path, "w") as f:
    json.dump(counts, f)
resp = queue[min(idx, len(queue) - 1)]
sys.stdout.write(resp.get("out", ""))
sys.stderr.write(resp.get("err", ""))
sys.exit(resp.get("rc", 0))
"""

GH_STUB = """#!{python}
import json, os, sys
with open(os.environ["FAKE_GH_SEQ"]) as f:
    seq = json.load(f)
state = os.environ["FAKE_GH_STATE"]
n = int(open(state).read()) if os.path.exists(state) else 0
with open(state, "w") as f:
    f.write(str(n + 1))
r = seq[min(n, len(seq) - 1)]
sys.stdout.write(r.get("out", ""))
sys.stderr.write(r.get("err", ""))
sys.exit(r.get("rc", 0))
"""


def _resp(out="", rc=0, err=""):
    return {"out": out, "rc": rc, "err": err}


def _exec(path):
    path.chmod(path.stat().st_mode | stat.S_IXUSR | stat.S_IXGRP | stat.S_IXOTH)


class HubReleaseTest(unittest.TestCase):
    def setUp(self):
        self.tmp = Path(tempfile.mkdtemp(prefix="rpl633-"))
        self.bin = self.tmp / "bin"
        self.bin.mkdir()
        (self.bin / "aws").write_text(FAKE_AWS.format(python=sys.executable))
        _exec(self.bin / "aws")
        (self.bin / "gh").write_text(GH_STUB.format(python=sys.executable))
        _exec(self.bin / "gh")
        self.log = self.tmp / "aws.log"
        self.state = self.tmp / "aws-state.json"
        self.script_file = self.tmp / "aws-script.json"
        self.gh_seq = self.tmp / "gh-seq.json"
        self.gh_state = self.tmp / "gh-state"
        self.zip_path = self.tmp / "hub.zip"
        with zipfile.ZipFile(self.zip_path, "w") as z:
            z.writestr("bootstrap", "hub-handler" * 10)
        self.sha = hashlib.sha256(self.zip_path.read_bytes()).hexdigest()
        self.b64 = base64.b64encode(bytes.fromhex(self.sha)).decode()
        self.set_tips([SHA_A])

    def tearDown(self):
        shutil.rmtree(self.tmp, ignore_errors=True)

    def set_tips(self, tips):
        seq = [{"out": t + "\n"} if isinstance(t, str) else t for t in tips]
        self.gh_seq.write_text(json.dumps(seq))

    def env(self, **extra):
        env = {
            "PATH": f"{self.bin}{os.pathsep}{os.environ.get('PATH', '/usr/bin:/bin')}",
            "FAKE_AWS_LOG": str(self.log),
            "FAKE_AWS_SCRIPT": str(self.script_file),
            "FAKE_AWS_STATE": str(self.state),
            "FAKE_GH_SEQ": str(self.gh_seq),
            "FAKE_GH_STATE": str(self.gh_state),
            "LAMBDA_RELEASE_ENABLED": "true",
            "PRODUCT": "document-hub",
            "CALLER_REPOSITORY": REPO_NAME,
            "CALLER_REF": "refs/heads/dev",
            "EVENT_NAME": "push",
            "TEST_SHA": SHA_A,
            "CALLER_SHA": SHA_A,
            "MODE": "release",
            "ZIP_PATH": str(self.zip_path),
            "EXPECTED_SHA256": self.sha,
            "ARTIFACT_BUCKET": BUCKET,
            "AWS_REGION": REGION,
            "WORKFLOW_SHA": HEAD_SHA,
            "WORKFLOW_REPOSITORY": "ranikun-labs/platform-infra",
            "HOME": str(self.tmp),
        }
        env.update(extra)
        return env

    def run_script(self, name, script, **env_extra):
        self.script_file.write_text(json.dumps(script))
        self.state.unlink(missing_ok=True)
        self.gh_state.unlink(missing_ok=True)
        return subprocess.run(
            ["bash", str(SCRIPTS / name)], env=self.env(**env_extra), capture_output=True, text=True, timeout=60
        )

    def calls(self):
        if not self.log.exists():
            return []
        return [line for line in self.log.read_text().splitlines() if line.strip()]

    def calls_of(self, op):
        return [c for c in self.calls() if c.startswith(op + " ")]

    def happy_script(self):
        return {
            "s3api head-object query=Metadata.sha256": [
                _resp(rc=1, err="An error occurred (404) when calling the HeadObject operation: Not Found"),
                _resp(out=self.sha),
            ],
            "s3api head-object query=VersionId": [_resp(out="VER123")],
            "s3api head-object query=Metadata.sha256 vid=VER123": [_resp(out=self.sha)],
            "s3api put-object": [_resp(out="{}")],
            # Reads per alias: before any change, before the switch, after the switch.
            "lambda get-alias n=web query=[FunctionVersion,RevisionId]": [
                _resp(out="5\tREVW"), _resp(out="5\tREVW"), _resp(out="6\tREVW2")],
            "lambda get-alias n=mcp query=[FunctionVersion,RevisionId]": [
                _resp(out="5\tREVM"), _resp(out="5\tREVM"), _resp(out="6\tREVM2")],
            "lambda get-function-configuration query=RevisionId": [_resp(out="REVF1")],
            "lambda update-function-code": [_resp(out="SECRET-BODY-DO-NOT-PRINT")],
            "lambda wait": [_resp()],
            "lambda get-function-configuration query=[LastUpdateStatus,CodeSha256,RevisionId]": [
                _resp(out=f"Successful\t{self.b64}\tREVF2")],
            "lambda publish-version": [_resp(out="6")],
            "lambda get-function-configuration q=6 query=CodeSha256": [_resp(out=self.b64)],
            "lambda update-alias n=web": [_resp(out="{}")],
            "lambda update-alias n=mcp": [_resp(out="{}")],
            "lambda get-function-configuration q=web query=[State,CodeSha256]": [_resp(out=f"Active\t{self.b64}")],
            "lambda get-function-configuration q=mcp query=[State,CodeSha256]": [_resp(out=f"Active\t{self.b64}")],
        }

    # ---- gate: allowlist, repository, product

    def test_gate_accepts_document_hub_only_from_platform_services(self):
        out = self.tmp / "gh_output"
        proc = self.run_script("gate.sh", {}, GITHUB_OUTPUT=str(out))
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertEqual(out.read_text().strip(), "enabled=true")

    def test_hub_refused_from_another_repository_before_aws(self):
        for repo in ("ranikun-labs/finance-harness-be", "ranikun-labs/carelog-be"):
            with self.subTest(repo=repo):
                proc = self.run_script("release.sh", self.happy_script(), CALLER_REPOSITORY=repo)
                self.assertNotEqual(proc.returncode, 0)
                self.assertIn("caller repository is not allowed", proc.stderr)
                self.assertEqual(self.calls(), [])

    def test_unlisted_function_or_product_is_refused_before_aws(self):
        for product in ("core", "dev-platform-document-hub", "document-hub-x"):
            with self.subTest(product=product):
                proc = self.run_script("release.sh", self.happy_script(), PRODUCT=product)
                self.assertNotEqual(proc.returncode, 0)
                self.assertIn("allowlist", proc.stderr)
                self.assertEqual(self.calls(), [])

    def test_finance_repository_cannot_release_the_hub(self):
        proc = self.run_script("release.sh", self.happy_script(), PRODUCT="finance",
                               CALLER_REPOSITORY=REPO_NAME)
        self.assertNotEqual(proc.returncode, 0)
        self.assertEqual(self.calls(), [])

    # ---- DB gate: the hub has no database; the rule is declared, not decided by an empty input

    def test_migration_inputs_for_the_hub_are_refused(self):
        for extra in ({"MIGRATION_PATH_REGEX": "^db/"}, {"DB_APPLIED_SHA": "b" * 40},
                      {"DB_APPLIED_SHA_SSM_PARAMETER": "/ranikun/dev/hub/db"}):
            with self.subTest(extra=extra):
                proc = self.run_script("release.sh", self.happy_script(), **extra)
                self.assertNotEqual(proc.returncode, 0)
                self.assertIn("has no database", proc.stderr)
                self.assertEqual(self.calls_of("s3api put-object"), [])

    def test_empty_migration_inputs_are_declared_not_applicable_without_warning(self):
        proc = self.run_script("release.sh", self.happy_script(), MIGRATION_PATH_REGEX="")
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertIn("not applicable, document-hub has no database", proc.stdout)
        self.assertNotIn("::warning", proc.stdout + proc.stderr)

    # ---- release: both aliases move, then both are checked

    def test_happy_path_moves_web_then_mcp_and_verifies_both(self):
        out = self.tmp / "gh_output"
        proc = self.run_script("release.sh", self.happy_script(), GITHUB_OUTPUT=str(out))
        self.assertEqual(proc.returncode, 0, proc.stdout + proc.stderr)
        self.assertIn("RELEASED: aliases web, mcp -> 6 (previous 5)", proc.stdout)
        updates = self.calls_of("lambda update-alias")
        self.assertEqual(len(updates), 2)
        self.assertIn("--name web", updates[0])
        self.assertIn("--revision-id REVW", updates[0])
        self.assertIn("--name mcp", updates[1])
        self.assertIn("--revision-id REVM", updates[1])
        self.assertTrue(all("--function-version 6" in u for u in updates))
        self.assertNotIn("$LATEST", " ".join(self.calls()))
        self.assertEqual(out.read_text().strip(), "deploy_state=deployed")
        self.assertNotIn("SECRET-BODY-DO-NOT-PRINT", proc.stdout + proc.stderr)

    def test_second_alias_failure_reverts_the_first_and_is_a_failure(self):
        script = self.happy_script()
        script["lambda update-alias n=mcp"] = [_resp(rc=1, err="PreconditionFailed: revision mismatch")]
        script["lambda get-alias n=mcp query=[FunctionVersion,RevisionId]"] = [
            _resp(out="5\tREVM"), _resp(out="5\tREVM"), _resp(out="5\tREVM")]
        script["lambda get-alias n=web query=[FunctionVersion,RevisionId]"] = [
            _resp(out="5\tREVW"), _resp(out="5\tREVW"), _resp(out="6\tREVW2"), _resp(out="5\tREVW3")]
        script["lambda get-function-configuration q=web query=State"] = [_resp(out="Active")]
        out = self.tmp / "gh_output"
        proc = self.run_script("release.sh", script, GITHUB_OUTPUT=str(out))
        self.assertEqual(proc.returncode, 1, proc.stderr)
        self.assertIn("refused", proc.stderr)
        self.assertIn("release reverted; aliases web, mcp are back at 5", proc.stderr)
        self.assertEqual(out.read_text().strip(), "deploy_state=reverted")
        web = [c for c in self.calls_of("lambda update-alias") if "--name web" in c]
        self.assertEqual(len(web), 2)
        self.assertIn("--function-version 5", web[1])
        self.assertNotIn("deploy_state=deployed", out.read_text())

    def test_revert_failure_names_the_version_of_each_alias(self):
        script = self.happy_script()
        script["lambda update-alias n=mcp"] = [_resp(rc=1, err="PreconditionFailed")]
        script["lambda update-alias n=web"] = [_resp(out="{}"), _resp(rc=1, err="throttled")]
        script["lambda get-alias n=mcp query=[FunctionVersion,RevisionId]"] = [
            _resp(out="5\tREVM"), _resp(out="5\tREVM"), _resp(out="5\tREVM")]
        script["lambda get-alias n=web query=[FunctionVersion,RevisionId]"] = [
            _resp(out="5\tREVW"), _resp(out="5\tREVW"), _resp(out="6\tREVW2"), _resp(out="6\tREVW2"),
            _resp(out="6\tREVW2")]
        proc = self.run_script("release.sh", script)
        self.assertEqual(proc.returncode, 2, proc.stderr)
        self.assertIn("ROLLBACK FAILED", proc.stderr)
        self.assertIn("alias web is at 6", proc.stderr)
        self.assertIn("alias mcp is at 5", proc.stderr)
        self.assertNotIn("RELEASED", proc.stdout)

    def test_alias_moved_by_someone_else_before_the_switch_is_not_touched(self):
        script = self.happy_script()
        script["lambda get-alias n=mcp query=[FunctionVersion,RevisionId]"] = [
            _resp(out="5\tREVM"), _resp(out="7\tREVZ")]
        proc = self.run_script("release.sh", script)
        self.assertNotEqual(proc.returncode, 0)
        self.assertIn("alias mcp changed by someone else", proc.stderr)
        self.assertEqual(self.calls_of("lambda update-alias"), [])

    def test_aliases_starting_at_different_versions_stop_before_any_write(self):
        script = self.happy_script()
        script["lambda get-alias n=mcp query=[FunctionVersion,RevisionId]"] = [_resp(out="6\tREVM")]
        proc = self.run_script("release.sh", script)
        self.assertNotEqual(proc.returncode, 0)
        self.assertIn("do not start at the same version", proc.stderr)
        self.assertIn("web=5", proc.stderr)
        self.assertIn("mcp=6", proc.stderr)
        # The immutable S3 object is written before the alias read (same order as finance and carelog). No Lambda write happens.
        self.assertEqual(self.calls_of("lambda update-function-code"), [])
        self.assertEqual(self.calls_of("lambda publish-version"), [])
        self.assertEqual(self.calls_of("lambda update-alias"), [])

    def test_superseded_run_moves_no_alias(self):
        self.set_tips(["b" * 40])
        out = self.tmp / "gh_output"
        proc = self.run_script("release.sh", self.happy_script(), GITHUB_OUTPUT=str(out))
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertIn("SUPERSEDED", proc.stdout)
        self.assertEqual(self.calls(), [])
        self.assertEqual(out.read_text().strip(), "deploy_state=superseded")

    # ---- rollback: both aliases to one published version, same starting version required

    def rollback_script(self):
        return {
            "lambda get-function-configuration q=5 query=State": [_resp(out="Active")],
            "lambda get-alias n=web query=[FunctionVersion,RevisionId]": [
                _resp(out="6\tREVW"), _resp(out="6\tREVW"), _resp(out="5\tREVW2")],
            "lambda get-alias n=mcp query=[FunctionVersion,RevisionId]": [
                _resp(out="6\tREVM"), _resp(out="6\tREVM"), _resp(out="5\tREVM2")],
            "lambda update-alias n=web": [_resp(out="{}")],
            "lambda update-alias n=mcp": [_resp(out="{}")],
            "lambda get-function-configuration q=web query=State": [_resp(out="Active")],
            "lambda get-function-configuration q=mcp query=State": [_resp(out="Active")],
        }

    def test_rollback_moves_both_aliases_to_the_same_published_version(self):
        out = self.tmp / "gh_output"
        proc = self.run_script("rollback.sh", self.rollback_script(), MODE="rollback", ROLLBACK_VERSION="5",
                               EVENT_NAME="workflow_dispatch", GITHUB_OUTPUT=str(out))
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertIn("ROLLED BACK: aliases web, mcp -> 5 (was 6)", proc.stdout)
        updates = self.calls_of("lambda update-alias")
        self.assertEqual(len(updates), 2)
        self.assertTrue(all("--function-version 5" in u for u in updates))
        self.assertIn("--revision-id REVW", updates[0])
        self.assertIn("--revision-id REVM", updates[1])
        self.assertEqual(self.calls_of("lambda update-function-code"), [])
        self.assertEqual(self.calls_of("lambda publish-version"), [])
        self.assertEqual(out.read_text().strip(), "deploy_state=rolled_back")

    def test_rollback_refuses_aliases_at_different_versions_before_any_write(self):
        script = self.rollback_script()
        script["lambda get-alias n=mcp query=[FunctionVersion,RevisionId]"] = [_resp(out="7\tREVM")]
        proc = self.run_script("rollback.sh", script, MODE="rollback", ROLLBACK_VERSION="5",
                               EVENT_NAME="workflow_dispatch")
        self.assertNotEqual(proc.returncode, 0)
        self.assertIn("do not point at the same version", proc.stderr)
        self.assertEqual(self.calls_of("lambda update-alias"), [])

    def test_rollback_second_alias_failure_puts_the_first_back(self):
        script = self.rollback_script()
        script["lambda update-alias n=mcp"] = [_resp(rc=1, err="throttled")]
        script["lambda get-alias n=web query=[FunctionVersion,RevisionId]"] = [
            _resp(out="6\tREVW"), _resp(out="6\tREVW"), _resp(out="5\tREVW2"), _resp(out="5\tREVW2"),
            _resp(out="6\tREVW3"), _resp(out="6\tREVW3")]
        script["lambda get-alias n=mcp query=[FunctionVersion,RevisionId]"] = [
            _resp(out="6\tREVM"), _resp(out="6\tREVM"), _resp(out="6\tREVM")]
        proc = self.run_script("rollback.sh", script, MODE="rollback", ROLLBACK_VERSION="5",
                               EVENT_NAME="workflow_dispatch")
        self.assertEqual(proc.returncode, 2, proc.stderr)
        self.assertIn("did not complete", proc.stderr)
        web = [c for c in self.calls_of("lambda update-alias") if "--name web" in c]
        self.assertEqual(len(web), 2)
        self.assertIn("--function-version 6", web[1])

    def test_rollback_refuses_latest_and_non_numeric_before_aws(self):
        for target in ("$LATEST", "5;rm"):
            with self.subTest(target=target):
                proc = self.run_script("rollback.sh", {}, MODE="rollback", ROLLBACK_VERSION=target,
                                       EVENT_NAME="workflow_dispatch")
                self.assertNotEqual(proc.returncode, 0)
                self.assertEqual(self.calls(), [])

    def test_rollback_already_at_target_moves_nothing(self):
        script = self.rollback_script()
        script["lambda get-alias n=web query=[FunctionVersion,RevisionId]"] = [_resp(out="5\tREVW")]
        script["lambda get-alias n=mcp query=[FunctionVersion,RevisionId]"] = [_resp(out="5\tREVM")]
        out = self.tmp / "gh_output"
        proc = self.run_script("rollback.sh", script, MODE="rollback", ROLLBACK_VERSION="5",
                               EVENT_NAME="workflow_dispatch", GITHUB_OUTPUT=str(out))
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertEqual(self.calls_of("lambda update-alias"), [])
        self.assertEqual(out.read_text().strip(), "deploy_state=already_at_target")

    # ---- the workflow and the allowlist stay in step

    def test_workflow_description_lists_the_hub_and_keeps_the_gates(self):
        text = (REPO / ".github" / "workflows" / "dev-lambda-release.yml").read_text()
        self.assertIn("finance, carelog or document-hub", text)
        self.assertNotIn("platform_infra_read_token", text)
        self.assertNotIn("secrets.", text)

    def test_hub_is_not_a_lambda_release_alias_for_finance_or_carelog(self):
        # The hub's two aliases are not a single `live` alias: finance and carelog keep exactly one.
        text = (SCRIPTS / "lib.sh").read_text()
        self.assertIn('RELEASE_ALIASES="live"', text)
        self.assertIn('RELEASE_ALIASES="web mcp"', text)


if __name__ == "__main__":
    unittest.main()
