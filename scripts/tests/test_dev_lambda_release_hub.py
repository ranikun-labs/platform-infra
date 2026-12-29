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
import re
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
if args[:2] == ["lambda", "invoke"]:  # RPL-647 M1/m3: record the request payload and the SDK retry setting
    with open(os.environ["FAKE_AWS_LOG"], "a") as f:
        f.write("ENV AWS_MAX_ATTEMPTS=" + os.environ.get("AWS_MAX_ATTEMPTS", "") + "\\n")
    if "--payload" in args:
        src = args[args.index("--payload") + 1]
        with open(src[len("fileb://"):]) as pf, open(os.environ["FAKE_AWS_PAYLOAD"], "a") as of:
            of.write(pf.read() + "\\n")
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
if "body" in resp:  # lambda invoke writes the answer body to its last argument (RPL-647)
    with open(args[-1], "w") as bf:
        bf.write(resp["body"])
sys.stdout.write(resp.get("out", ""))
sys.stderr.write(resp.get("err", ""))
sys.exit(resp.get("rc", 0))
"""

GH_STUB = """#!{python}
import json, os, sys
if any("/compare/" in a for a in sys.argv[1:]):
    # Descendant check (RPL-647): scripted status, not the dev-tip sequence.
    sys.stdout.write(os.environ.get("FAKE_GH_COMPARE", "ahead") + "\\n")
    sys.exit(0)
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
            "FAKE_AWS_PAYLOAD": str(self.tmp / "payloads.jsonl"),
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
            "DEV_AWS_ACCOUNT_ID": "111122223333",  # AWS documentation example account, 12 digits
            "CALLER_WORKFLOW_REF": "ranikun-labs/platform-services/.github/workflows/dev-document-hub-release.yml@refs/heads/dev",
            "WORKFLOW_REPOSITORY": "ranikun-labs/platform-infra",
            "HOME": str(self.tmp),
        }
        env.update(extra)
        return env

    def run_script(self, name, script, scripts_dir=None, **env_extra):
        # RPL-647 fixture: the configuration read (fingerprint) answers with the same settings unless a test overrides it.
        cfg = json.dumps({"Environment": {"Variables": {"FEATURE_FLAG": "on"}}, "MemorySize": 256,
                          "Timeout": 10, "Runtime": "java21", "Handler": "app.Handler"})
        script.setdefault("lambda get-function-configuration", [{"out": cfg, "rc": 0, "err": ""}])
        self.script_file.write_text(json.dumps(script))
        self.state.unlink(missing_ok=True)
        self.gh_state.unlink(missing_ok=True)
        return subprocess.run(
            ["bash", str((scripts_dir or SCRIPTS) / name)], env=self.env(**env_extra), capture_output=True, text=True, timeout=60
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
            "lambda get-function-configuration q=6 query=[State,SnapStart.ApplyOn,SnapStart.OptimizationStatus]": [_resp(out="Active\tNone\tNone")],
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
        self.assertEqual(proc.returncode, 1, proc.stderr)  # moved, but no public check exists (RPL-647 review M2)
        self.assertIn("NOT VERIFIED: aliases web, mcp -> 6", proc.stderr)
        self.assertIn("not applicable, document-hub has no database", proc.stdout)
        self.assertNotIn("::warning", proc.stdout + proc.stderr)

    # ---- release: both aliases move, then both are checked

    def test_happy_path_moves_web_then_mcp_and_verifies_both(self):
        out = self.tmp / "gh_output"
        proc = self.run_script("release.sh", self.happy_script(), GITHUB_OUTPUT=str(out))
        # RPL-647 review M2: both aliases move, but without a public check the run is not a success.
        self.assertEqual(proc.returncode, 1, proc.stdout + proc.stderr)
        self.assertIn("NOT VERIFIED: aliases web, mcp -> 6 (previous 5)", proc.stderr)
        updates = self.calls_of("lambda update-alias")
        self.assertEqual(len(updates), 2)
        self.assertIn("--name web", updates[0])
        self.assertIn("--revision-id REVW", updates[0])
        self.assertIn("--name mcp", updates[1])
        self.assertIn("--revision-id REVM", updates[1])
        self.assertTrue(all("--function-version 6" in u for u in updates))
        self.assertNotIn("$LATEST", " ".join(self.calls()))
        self.assertEqual(out.read_text().strip(), "deploy_state=deployed_unverified")
        self.assertNotIn("SECRET-BODY-DO-NOT-PRINT", proc.stdout + proc.stderr)

    def test_rate_limit_keeps_both_aliases_and_a_real_error_reverts_both(self):
        # The hub has no public check yet, so 429 cannot occur today. A copy of the scripts gets one made-up check, to prove
        # that the shared rule holds for two aliases before an address is added. curl is a stub: no request is sent.
        copy = self.tmp / "scripts"
        shutil.copytree(SCRIPTS, copy)
        lib = (copy / "lib.sh").read_text()
        self.assertEqual(lib.count("\npublic_checks() {\n"), 1)
        lib = lib.replace(
            "\npublic_checks() {\n", "\npublic_checks() {\n  PUBLIC_CHECKS=('GET|https://hub.example.invalid/|200|||')\n")
        # RPL-647: the hub's own web-alias check would return first. The copy switches it off so this HTTP-rule test still runs.
        self.assertEqual(lib.count('if [[ "$PRODUCT" == "document-hub" ]]; then'), 1)
        lib = lib.replace('if [[ "$PRODUCT" == "document-hub" ]]; then', "if false; then")
        # The copy is outside the repository: point its commit check (covered by the gate tests) at this checkout.
        lib, n = re.subn(r"(?m)^LAMBDA_ROOT=.*$", f"LAMBDA_ROOT='{REPO}'", lib)
        self.assertEqual(n, 1)
        (copy / "lib.sh").write_text(lib)
        codes = self.tmp / "codes"
        (self.bin / "curl").write_text(
            f"#!/usr/bin/env bash\nhead -n1 '{codes}'\nsed -i 1d '{codes}'\n")
        _exec(self.bin / "curl")
        out = self.tmp / "gh_output"
        for answers, state, updates in (("429 429 429", "deployed_unverified", 2), ("503 429 429", "reverted", 4),
                                        ("429 500", "reverted", 4), ("429 200", "deployed", 2)):
            with self.subTest(answers=answers):
                for path in (out, self.log):
                    path.unlink(missing_ok=True)
                codes.write_text(answers.replace(" ", "\n") + "\n")
                script = self.happy_script()
                for name, at_new in (("web", 3), ("mcp", 2)):  # reads at version 6 before the revert
                    if state == "reverted":
                        script[f"lambda get-alias n={name} query=[FunctionVersion,RevisionId]"] = (
                            [_resp(out="5\tREV1")] * 2 + [_resp(out="6\tREV2")] * at_new + [_resp(out="5\tREV3")])
                    script[f"lambda get-function-configuration q={name} query=State"] = [_resp(out="Active")]
                script["lambda get-function-configuration q=6 query=Description"] = [_resp(out="commit=x")]
                cfg = [_resp(out=json.dumps({"Environment": {"Variables": {"A": "b"}}, "MemorySize": 256}))]
                script["lambda get-function-configuration"] = cfg
                self.script_file.write_text(json.dumps(script))
                self.state.unlink(missing_ok=True)
                self.gh_state.unlink(missing_ok=True)
                proc = subprocess.run(["bash", str(copy / "release.sh")], capture_output=True, text=True, timeout=60,
                                      env=self.env(GITHUB_OUTPUT=str(out), PUBLIC_CHECK_RETRY_DELAY="0"))
                self.assertTrue(out.exists(), proc.stdout + proc.stderr)
                self.assertEqual(out.read_text().strip(), f"deploy_state={state}", proc.stdout + proc.stderr)
                self.assertEqual(proc.returncode, 0 if state == "deployed" else 1)
                moved = self.calls_of("lambda update-alias")
                self.assertEqual(len(moved), updates)
                for name in ("web", "mcp"):
                    versions = [c for c in moved if f"--name {name} " in c]
                    self.assertIn("--function-version 5" if state == "reverted" else "--function-version 6", versions[-1])

    def test_second_alias_failure_reverts_the_first_and_is_a_failure(self):
        script = self.happy_script()
        script["lambda update-alias n=mcp"] = [_resp(rc=1, err="PreconditionFailed: revision mismatch")]
        script["lambda get-alias n=mcp query=[FunctionVersion,RevisionId]"] = [
            _resp(out="5\tREVM"), _resp(out="5\tREVM"), _resp(out="5\tREVM")]
        script["lambda get-alias n=web query=[FunctionVersion,RevisionId]"] = [
            _resp(out="5\tREVW"), _resp(out="5\tREVW"), _resp(out="6\tREVW2"), _resp(out="5\tREVW3")]
        script["lambda get-function-configuration q=web query=State"] = [_resp(out="Active")]
        script["lambda get-function-configuration q=mcp query=State"] = [_resp(out="Active")]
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

    FAST_WAIT = {"LAMBDA_RELEASE_POLL_SECONDS": "0", "LAMBDA_RELEASE_ACTIVE_TIMEOUT_SECONDS": "2",
                 "LAMBDA_RELEASE_MAX_POLLS": "3"}

    def test_pending_new_version_moves_neither_alias(self):
        script = self.happy_script()
        script["lambda get-function-configuration q=6 query=[State,SnapStart.ApplyOn,SnapStart.OptimizationStatus]"] = [_resp(out="Pending\tNone\tNone")]
        proc = self.run_script("release.sh", script, **self.FAST_WAIT)
        self.assertNotEqual(proc.returncode, 0)
        self.assertEqual(self.calls_of("lambda update-alias"), [])

    def test_failed_new_version_moves_neither_alias(self):
        script = self.happy_script()
        script["lambda get-function-configuration q=6 query=[State,SnapStart.ApplyOn,SnapStart.OptimizationStatus]"] = [_resp(out="Failed\tNone\tNone")]
        proc = self.run_script("release.sh", script, **self.FAST_WAIT)
        self.assertNotEqual(proc.returncode, 0)
        self.assertEqual(self.calls_of("lambda update-alias"), [])

    # ---- rollback: both aliases to one published version, same starting version required

    def rollback_script(self):
        return {
            "lambda get-function-configuration q=5 query=[State,SnapStart.ApplyOn,SnapStart.OptimizationStatus]": [_resp(out="Active\tNone\tNone")],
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

    # ---- review round (PR 161): an alias whose write result is unknown is reverted only if it is at this run's version,
    # and the outcome is reported as reverted only when every alias is read back at the previous version.

    def test_m1_a_unknown_write_on_second_alias_is_reverted_and_reported_truthfully(self):
        # mcp was really moved to 6, but the update answered with an error and the next read failed once.
        script = self.happy_script()
        script["lambda update-alias n=mcp"] = [_resp(rc=1, err="throttled"), _resp(out="{}")]
        script["lambda get-alias n=mcp query=[FunctionVersion,RevisionId]"] = [
            _resp(out="5\tREVM"), _resp(out="5\tREVM"), _resp(rc=1, err="throttled"),
            _resp(out="6\tREVM2"), _resp(out="5\tREVM3"), _resp(out="5\tREVM3")]
        script["lambda get-function-configuration q=mcp query=State"] = [_resp(out="Active")]
        script["lambda get-alias n=web query=[FunctionVersion,RevisionId]"] = [
            _resp(out="5\tREVW"), _resp(out="5\tREVW"), _resp(out="6\tREVW2"), _resp(out="5\tREVW3"),
            _resp(out="5\tREVW3")]
        script["lambda get-function-configuration q=web query=State"] = [_resp(out="Active")]
        script["lambda get-function-configuration q=mcp query=State"] = [_resp(out="Active")]
        out = self.tmp / "gh_output"
        proc = self.run_script("release.sh", script, GITHUB_OUTPUT=str(out))
        mcp = [c for c in self.calls_of("lambda update-alias") if "--name mcp" in c]
        self.assertEqual(len(mcp), 2, "the moved mcp alias must be reverted, not left at 6")
        self.assertIn("--function-version 5", mcp[1])
        self.assertEqual(proc.returncode, 1, proc.stderr)
        self.assertIn("aliases web, mcp are back at 5", proc.stderr)

    def test_m1_a_unreadable_second_alias_is_never_reported_as_reverted(self):
        script = self.happy_script()
        script["lambda update-alias n=mcp"] = [_resp(rc=1, err="throttled")]
        script["lambda get-alias n=mcp query=[FunctionVersion,RevisionId]"] = [
            _resp(out="5\tREVM"), _resp(out="5\tREVM"), _resp(rc=1, err="throttled"), _resp(rc=1, err="throttled")]
        script["lambda get-alias n=web query=[FunctionVersion,RevisionId]"] = [
            _resp(out="5\tREVW"), _resp(out="5\tREVW"), _resp(out="6\tREVW2"), _resp(out="5\tREVW3")]
        script["lambda get-function-configuration q=web query=State"] = [_resp(out="Active")]
        out = self.tmp / "gh_output"
        proc = self.run_script("release.sh", script, GITHUB_OUTPUT=str(out))
        self.assertEqual(proc.returncode, 2, proc.stderr)
        self.assertIn("alias mcp: version unknown", proc.stderr)
        self.assertNotIn("back at 5", proc.stderr)
        self.assertNotIn("deploy_state=reverted", out.read_text() if out.exists() else "")

    def test_m1_b_alias_moved_by_another_run_is_not_touched_and_not_reported_as_reverted(self):
        script = self.happy_script()
        script["lambda update-alias n=mcp"] = [_resp(rc=1, err="PreconditionFailed")]
        script["lambda get-alias n=mcp query=[FunctionVersion,RevisionId]"] = [
            _resp(out="5\tREVM"), _resp(out="5\tREVM"), _resp(out="7\tREVZ"), _resp(out="7\tREVZ")]
        script["lambda get-alias n=web query=[FunctionVersion,RevisionId]"] = [
            _resp(out="5\tREVW"), _resp(out="5\tREVW"), _resp(out="6\tREVW2"), _resp(out="5\tREVW3")]
        script["lambda get-function-configuration q=web query=State"] = [_resp(out="Active")]
        out = self.tmp / "gh_output"
        proc = self.run_script("release.sh", script, GITHUB_OUTPUT=str(out))
        self.assertEqual(proc.returncode, 2, proc.stderr)
        self.assertIn("alias mcp is at 7", proc.stderr)
        self.assertIn("alias web is at 5", proc.stderr)
        self.assertNotIn("release reverted", proc.stderr)
        mcp = [c for c in self.calls_of("lambda update-alias") if "--name mcp" in c]
        self.assertEqual(len(mcp), 1, "the alias another run moved must not be written")

    def test_m1_c_rollback_reverts_an_alias_whose_state_check_failed(self):
        script = self.rollback_script()
        script["lambda get-function-configuration q=mcp query=State"] = [
            _resp(out="Pending"), _resp(out="Active")]
        script["lambda get-alias n=web query=[FunctionVersion,RevisionId]"] = [
            _resp(out="6\tREVW"), _resp(out="6\tREVW"), _resp(out="5\tREVW2"), _resp(out="5\tREVW2"),
            _resp(out="6\tREVW3"), _resp(out="6\tREVW3")]
        script["lambda get-alias n=mcp query=[FunctionVersion,RevisionId]"] = [
            _resp(out="6\tREVM"), _resp(out="6\tREVM"), _resp(out="5\tREVM2"), _resp(out="5\tREVM2"),
            _resp(out="6\tREVM3"), _resp(out="6\tREVM3")]
        proc = self.run_script("rollback.sh", script, MODE="rollback", ROLLBACK_VERSION="5",
                               EVENT_NAME="workflow_dispatch")
        self.assertEqual(proc.returncode, 2, proc.stderr)
        mcp = [c for c in self.calls_of("lambda update-alias") if "--name mcp" in c]
        self.assertEqual(len(mcp), 2, "the moved mcp alias must be put back, not left at 5")
        self.assertIn("--function-version 6", mcp[1])
        self.assertIn("aliases web, mcp are back at 6", proc.stderr)

    def test_m1_c_rollback_state_check_failure_right_after_web_move_is_put_back(self):
        script = self.rollback_script()
        script["lambda get-function-configuration q=web query=State"] = [
            _resp(out="Pending"), _resp(out="Active")]
        script["lambda get-alias n=web query=[FunctionVersion,RevisionId]"] = [
            _resp(out="6\tREVW"), _resp(out="6\tREVW"), _resp(out="5\tREVW2"), _resp(out="5\tREVW2"),
            _resp(out="6\tREVW3"), _resp(out="6\tREVW3")]
        script["lambda get-alias n=mcp query=[FunctionVersion,RevisionId]"] = [
            _resp(out="6\tREVM"), _resp(out="6\tREVM"), _resp(out="6\tREVM")]
        proc = self.run_script("rollback.sh", script, MODE="rollback", ROLLBACK_VERSION="5",
                               EVENT_NAME="workflow_dispatch")
        self.assertEqual(proc.returncode, 2, proc.stderr)
        web = [c for c in self.calls_of("lambda update-alias") if "--name web" in c]
        self.assertEqual(len(web), 2)
        self.assertIn("--function-version 6", web[1])
        self.assertEqual(len([c for c in self.calls_of("lambda update-alias") if "--name mcp" in c]), 0)
        self.assertIn("aliases web, mcp are back at 6", proc.stderr)

    # ---- review round (PR 161) M2: update-function-code failure names the aliases (no unset variable)

    def test_m2_update_function_code_failure_finance_message_is_unchanged(self):
        script = {
            "s3api head-object query=Metadata.sha256": [
                _resp(rc=1, err="An error occurred (404) when calling the HeadObject operation: Not Found"),
                _resp(out=self.sha)],
            "s3api head-object query=VersionId": [_resp(out="VER123")],
            "s3api head-object query=Metadata.sha256 vid=VER123": [_resp(out=self.sha)],
            "s3api put-object": [_resp(out="{}")],
            "lambda get-alias n=live query=[FunctionVersion,RevisionId]": [_resp(out="5\tREVA")],
            "lambda get-function-configuration query=RevisionId": [_resp(out="REVF1")],
            "lambda update-function-code": [_resp(rc=1, err="ResourceConflictException")],
        }
        # RPL-647 test-only: finance has no caller file in lib.sh (refused). A copy gets one line replaced to reach the
        # update-function-code failure path that this message belongs to. The repository lib.sh is not changed.
        # RPL-647 A: a copy repo (git, HEAD = the workflow SHA) with its own product list; finance gets a test caller file.
        copy_root = self.tmp / "repo"
        copy = copy_root / "scripts" / "dev-lambda-release"
        shutil.copytree(SCRIPTS, copy)
        shutil.copytree(REPO / "config", copy_root / "config")
        config_path = copy_root / "config" / "dev-lambda-products.json"
        config = json.loads(config_path.read_text())
        self.assertEqual(config["products"]["finance"]["caller_workflows"]["release"], [])
        config["products"]["finance"]["caller_workflows"]["release"] = ["ranikun-labs/finance-harness-be/.github/workflows/test-caller.yml"]
        config_path.write_text(json.dumps(config))
        git_id = ["-c", "user.name=test", "-c", "user.email=test@example.invalid"]
        subprocess.run(["git", "-C", str(copy_root), "init", "-q"], check=True)
        subprocess.run(["git", "-C", str(copy_root), "add", "-A"], check=True)
        subprocess.run(["git", "-C", str(copy_root), *git_id, "commit", "-q", "-m", "test copy"], check=True)
        copy_sha = subprocess.run(["git", "-C", str(copy_root), "rev-parse", "HEAD"], capture_output=True, text=True,
                                  check=True).stdout.strip()
        proc = self.run_script("release.sh", script, scripts_dir=copy, WORKFLOW_SHA=copy_sha, PRODUCT="finance",
                               CALLER_REPOSITORY="ranikun-labs/finance-harness-be",
                               CALLER_WORKFLOW_REF="ranikun-labs/finance-harness-be/.github/workflows/test-caller.yml@refs/heads/dev")
        self.assertEqual(proc.returncode, 1, proc.stderr)
        self.assertIn("FAIL: update-function-code failed; alias live unchanged (not retried)", proc.stderr)
        self.assertNotIn("unbound", proc.stderr)
        self.assertEqual(self.calls_of("lambda publish-version"), [])
        self.assertEqual(self.calls_of("lambda update-alias"), [])

    def test_m2_update_function_code_failure_hub_names_both_aliases(self):
        script = self.happy_script()
        script["lambda update-function-code"] = [_resp(rc=1, err="ResourceConflictException")]
        proc = self.run_script("release.sh", script)
        self.assertEqual(proc.returncode, 1, proc.stderr)
        self.assertIn("FAIL: update-function-code failed; aliases web, mcp unchanged (not retried)", proc.stderr)
        self.assertNotIn("unbound", proc.stderr)
        self.assertEqual(self.calls_of("lambda publish-version"), [])
        self.assertEqual(self.calls_of("lambda update-alias"), [])

    # ---- the workflow and the allowlist stay in step

    def test_workflow_description_lists_the_hub_and_keeps_the_gates(self):
        text = (REPO / ".github" / "workflows" / "dev-lambda-release.yml").read_text()
        self.assertIn("finance, carelog, document-hub, identity, devai-oauth or devai-mcp", text)
        self.assertNotIn("platform_infra_read_token", text)
        self.assertNotIn("secrets.", text)

    def test_hub_is_not_a_lambda_release_alias_for_finance_or_carelog(self):
        # The hub's two aliases are not a single `live` alias: finance and carelog keep exactly one.
        products = json.loads((REPO / "config" / "dev-lambda-products.json").read_text())["products"]
        self.assertEqual(products["finance"]["aliases"], ["live"])
        self.assertEqual(products["carelog"]["aliases"], ["live"])
        self.assertEqual(products["document-hub"]["aliases"], ["web", "mcp"])

    # ---- RPL-647: post-switch unauthenticated check on the web alias (fake aws only, no AWS call)
    MARKER = "HUB-BODY-MARKER-DO-NOT-PRINT"

    def web_check_script(self, meta=None, body=None, invoke=None):
        script = self.happy_script()
        if invoke is None:
            meta = meta if meta is not None else {"StatusCode": 200, "ExecutedVersion": "6"}
            inner = body if body is not None else {"statusCode": 401, "body": json.dumps({"error": "UNAUTHENTICATED"})}
            invoke = [{"out": json.dumps(meta), "rc": 0, "body": json.dumps(
                {"statusCode": inner["statusCode"], "body": inner["body"], "marker": self.MARKER})}]
        script["lambda invoke"] = invoke
        return script

    def run_web_check(self, script):
        # A fresh output file per run; the last recorded state is the run's result.
        self.web_runs = getattr(self, "web_runs", 0) + 1
        out = self.tmp / f"gh_output_{self.web_runs}"
        self.log.unlink(missing_ok=True)  # call counts are per run
        (self.tmp / "payloads.jsonl").unlink(missing_ok=True)
        proc = self.run_script("release.sh", script, GITHUB_OUTPUT=str(out), HUB_VERSION_RETRY_DELAY="0")
        lines = [x for x in (out.read_text().splitlines() if out.exists() else []) if x.strip()]
        state = lines[-1] if lines else ""
        self.assertNotIn(self.MARKER, proc.stdout + proc.stderr)
        return proc, state

    def test_web_check_passes_only_with_401_unauthenticated_on_the_new_version(self):
        proc, state = self.run_web_check(self.web_check_script())
        self.assertEqual(state, "deploy_state=deployed", proc.stdout + proc.stderr)
        self.assertEqual(proc.returncode, 0, proc.stderr)
        inv = self.calls_of("lambda invoke")
        self.assertEqual(len(inv), 1)
        self.assertIn("--function-name dev-platform-document-hub:web", inv[0])
        self.assertIn("--invocation-type RequestResponse", inv[0])
        self.assertNotIn("$LATEST", inv[0])
        self.assertNotIn("--qualifier", inv[0])
        # Only the web alias is invoked. The mcp alias is not covered by this check.
        self.assertFalse(any("dev-platform-document-hub:mcp" in c for c in self.calls_of("lambda invoke")))

    def test_web_check_other_version_is_a_failed_check_not_a_pass(self):
        proc, state = self.run_web_check(self.web_check_script(meta={"StatusCode": 200, "ExecutedVersion": "5"}))
        self.assertNotEqual(proc.returncode, 0)
        self.assertNotEqual(state, "deploy_state=deployed")
        self.assertIn(state, ("deploy_state=reverted", "deploy_state=failed_manual_required"))
        self.assertIn("other_version", proc.stdout + proc.stderr)

    def test_web_check_other_answer_is_a_failed_check(self):
        for inner in ({"statusCode": 403, "body": json.dumps({"error": "DEV_AI_NOT_GRANTED"})},
                      {"statusCode": 401, "body": json.dumps({"error": "SOMETHING_ELSE"})},
                      {"statusCode": 500, "body": "not json"}):
            with self.subTest(inner=inner["statusCode"]):
                proc, state = self.run_web_check(self.web_check_script(body=inner))
                self.assertNotEqual(proc.returncode, 0)
                self.assertNotEqual(state, "deploy_state=deployed")
                self.assertIn(state, ("deploy_state=reverted", "deploy_state=failed_manual_required"))

    def test_web_check_function_error_is_a_failed_check(self):
        meta = {"StatusCode": 200, "ExecutedVersion": "6", "FunctionError": "Unhandled"}
        proc, state = self.run_web_check(self.web_check_script(meta=meta))
        self.assertNotEqual(proc.returncode, 0)
        self.assertNotEqual(state, "deploy_state=deployed")
        self.assertIn("function_error", proc.stdout + proc.stderr)

    def test_web_check_throttled_or_denied_stays_not_confirmed_and_reverts_nothing(self):
        for err in ("An error occurred (TooManyRequestsException) when calling the Invoke operation: rate",
                    "An error occurred (AccessDeniedException) when calling the Invoke operation: denied"):
            with self.subTest(err=err[:40]):
                script = self.web_check_script(invoke=[{"out": "", "rc": 254, "err": err}])
                proc, state = self.run_web_check(script)
                self.assertEqual(proc.returncode, 1, proc.stderr)
                self.assertEqual(state, "deploy_state=deployed_unverified")
                # Both aliases were moved, nothing was reverted: no second update of web to the previous version.
                updates = self.calls_of("lambda update-alias")
                self.assertEqual(len(updates), 2)

    def test_web_check_request_carries_the_identity_the_real_handler_needs(self):
        # RPL-647 M1: without requestContext.identity the handler fails with 502, not the 401 this check expects.
        self.run_web_check(self.web_check_script())
        payloads = [json.loads(x) for x in (self.tmp / "payloads.jsonl").read_text().splitlines() if x.strip()]
        self.assertEqual(len(payloads), 1)
        ctx = payloads[0]["requestContext"]
        self.assertEqual(ctx["identity"]["sourceIp"], "127.0.0.1")
        self.assertEqual(ctx["resourcePath"], "/api/v1/document-hub/documents")

    def test_web_check_invoke_is_one_sdk_attempt_with_json_output(self):
        # m3: the retry count is controlled by the script only (version retries below), not by the SDK.
        self.run_web_check(self.web_check_script())
        self.assertIn("ENV AWS_MAX_ATTEMPTS=1", self.log.read_text().splitlines())
        self.assertIn("--output json", self.calls_of("lambda invoke")[0])

    def test_web_check_old_version_is_retried_twice_then_passes(self):
        # m2: a stale ExecutedVersion right after the move gets two more reads; the third read on the new version passes.
        old = {"out": json.dumps({"StatusCode": 200, "ExecutedVersion": "5"}), "rc": 0}
        new = {"out": json.dumps({"StatusCode": 200, "ExecutedVersion": "6"}), "rc": 0,
               "body": json.dumps({"statusCode": 401, "body": json.dumps({"error": "UNAUTHENTICATED"})})}
        proc, state = self.run_web_check(self.web_check_script(invoke=[old, old, new]))
        self.assertEqual(state, "deploy_state=deployed", proc.stdout + proc.stderr)
        self.assertEqual(len(self.calls_of("lambda invoke")), 3)

    def test_web_check_old_version_three_times_is_a_failed_check(self):
        old = {"out": json.dumps({"StatusCode": 200, "ExecutedVersion": "5"}), "rc": 0}
        proc, state = self.run_web_check(self.web_check_script(invoke=[old, old, old]))
        self.assertNotEqual(proc.returncode, 0)
        self.assertNotEqual(state, "deploy_state=deployed")
        self.assertEqual(len(self.calls_of("lambda invoke")), 3)
        self.assertIn("other_version", proc.stdout + proc.stderr)

    def test_web_check_failure_prints_only_the_error_code_name(self):
        # m1: the raw invoke message (which can carry principal details) is never printed.
        err = ("An error occurred (AccessDeniedException) when calling the Invoke operation: "
               "the caller is not authorized to perform this action")
        proc, state = self.run_web_check(self.web_check_script(invoke=[{"out": "", "rc": 254, "err": err}]))
        text = proc.stdout + proc.stderr
        self.assertIn("AccessDeniedException", text)
        self.assertNotIn("not authorized", text)
        self.assertNotIn("when calling", text)
        self.assertIn("no answer, rate limited or invoke refused", text)

    def test_web_check_never_runs_for_other_products(self):
        # Other products keep their own checks (none for finance and carelog, HTTP checks for the OAuth and MCP lists).
        text = (SCRIPTS / "lib.sh").read_text()
        self.assertIn('if [[ "$PRODUCT" == "document-hub" ]]; then', text)
        proc = subprocess.run(
            ["bash", "-c", f'source "{SCRIPTS}/lib.sh"; PRODUCT=finance; WORK="{self.tmp}"; PUBLIC_CHECKS=(); public_checks'],
            env=self.env(), capture_output=True, text=True, timeout=60)
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertFalse(self.calls_of("lambda invoke"))


if __name__ == "__main__":
    unittest.main()
