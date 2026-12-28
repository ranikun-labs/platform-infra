"""Behavior tests for the DEV Lambda release scripts (RPL-647): scripts/dev-lambda-release/*.sh.

A fake `aws` command runs first on PATH. It logs every call and returns scripted answers, so no AWS call is made.
Scripted answers are keyed by "<service> <operation>" plus the --qualifier, --query and --version-id values.
Answers are consumed in order; the last answer repeats.

Run: python3 -m unittest discover -s scripts/tests -p 'test_dev_lambda_release.py' -v
"""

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

SHA_A = "a" * 40
HEAD_SHA = __import__("subprocess").run(
    ["git", "-C", str(REPO), "rev-parse", "HEAD"], capture_output=True, text=True, check=True
).stdout.strip()
FN = "ranikun-finance-dev-lambda"
BUCKET = "example-dev-lambda-artifacts"
REGION = "ap-northeast-2"

FAKE_AWS = """#!{python}
import itertools, json, os, sys
args = sys.argv[1:]
with open(os.environ["FAKE_AWS_LOG"], "a") as f:
    f.write(" ".join(args) + "\\n")
with open(os.environ["FAKE_AWS_SCRIPT"]) as f:
    script = json.load(f)
base = args[0] + " " + args[1]
opts = {{}}
for flag, abbr in (("--qualifier", "q"), ("--query", "query"), ("--version-id", "vid")):
    if flag in args:
        opts[abbr] = args[args.index(flag) + 1]
parts = [f"{{k}}={{opts[k]}}" for k in ("q", "query", "vid") if k in opts]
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
if any("/compare/" in a for a in sys.argv[1:]):
    # Descendant check (RPL-647): answers with the scripted status, does not use the dev-tip sequence.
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


CURL_STUB = """#!{python}
import os, sys
a = sys.argv[1:]
with open(os.environ["FAKE_CURL_LOG"], "a") as f:
    f.write(" ".join(a) + "\\n")
if "-o" in a:
    open(a[a.index("-o") + 1], "w").write(os.environ.get("FAKE_CURL_BODY", ""))
if "-w" in a:
    sys.stdout.write(os.environ.get("FAKE_CURL_CODE", "000"))
sys.exit(0)
"""


def _resp(out="", rc=0, err=""):
    return {"out": out, "rc": rc, "err": err}


# Default configuration of every version in the fixtures (values are made up; the tests never print them).
CFG_JSON = json.dumps({
    "Environment": {"Variables": {"FEATURE_FLAG": "on"}},
    "MemorySize": 256, "Timeout": 10, "Runtime": "java21", "Handler": "app.Handler",
})


class ReleaseScriptTest(unittest.TestCase):
    def setUp(self):
        self.tmp = Path(tempfile.mkdtemp(prefix="rpl647-"))
        self.bin = self.tmp / "bin"
        self.bin.mkdir()
        aws = self.bin / "aws"
        aws.write_text(FAKE_AWS.format(python=sys.executable))
        aws.chmod(aws.stat().st_mode | stat.S_IXUSR | stat.S_IXGRP | stat.S_IXOTH)
        self.log = self.tmp / "aws.log"
        self.state = self.tmp / "aws-state.json"
        self.script_file = self.tmp / "aws-script.json"
        self.zip_path = self.tmp / "release.zip"
        with zipfile.ZipFile(self.zip_path, "w") as z:
            z.writestr("bootstrap", "handler-bytes" * 10)
        gh = self.bin / "gh"
        gh.write_text(GH_STUB.format(python=sys.executable))
        gh.chmod(gh.stat().st_mode | stat.S_IXUSR | stat.S_IXGRP | stat.S_IXOTH)
        # RPL-647: fake curl. Records the call, writes FAKE_CURL_BODY and prints FAKE_CURL_CODE. Never reaches the network.
        curl = self.bin / "curl"
        curl.write_text(CURL_STUB.format(python=sys.executable))
        curl.chmod(curl.stat().st_mode | stat.S_IXUSR | stat.S_IXGRP | stat.S_IXOTH)
        self.gh_seq = self.tmp / "gh-seq.json"
        self.gh_state = self.tmp / "gh-state"
        self.set_tips([SHA_A])
        self.sha = hashlib.sha256(self.zip_path.read_bytes()).hexdigest()
        self.b64 = self._b64(self.sha)

    def tearDown(self):
        shutil.rmtree(self.tmp, ignore_errors=True)

    @staticmethod
    def _b64(hex_digest):
        import base64

        return base64.b64encode(bytes.fromhex(hex_digest)).decode()

    def set_tips(self, tips):
        """dev tip answers for successive gh calls; a string value is an answer, a dict {"rc": n} is a read failure."""
        seq = [{"out": t + "\n"} if isinstance(t, str) else t for t in tips]
        self.gh_seq.write_text(json.dumps(seq))

    def env(self, **extra):
        env = {
            "PATH": f"{self.bin}{os.pathsep}{os.environ.get('PATH', '/usr/bin:/bin')}",
            "FAKE_AWS_LOG": str(self.log),
            "FAKE_AWS_SCRIPT": str(self.script_file),
            "FAKE_AWS_STATE": str(self.state),
            "LAMBDA_RELEASE_ENABLED": "true",
            "PRODUCT": "finance",
            "CALLER_REPOSITORY": "ranikun-labs/finance-harness-be",
            "TEST_SHA": SHA_A,
            "CALLER_SHA": SHA_A,
            "MODE": "release",
            "ZIP_PATH": str(self.zip_path),
            "EXPECTED_SHA256": self.sha,
            "ARTIFACT_BUCKET": BUCKET,
            "AWS_REGION": REGION,
            "CALLER_REF": "refs/heads/dev",
            "EVENT_NAME": "push",
            "WORKFLOW_SHA": HEAD_SHA,
            "FAKE_GH_SEQ": str(self.gh_seq),
            "FAKE_GH_STATE": str(self.gh_state),
            "WORKFLOW_REPOSITORY": "ranikun-labs/platform-infra",
            "HOME": str(self.tmp),
        }
        env.update(extra)
        return env

    def run_script(self, name, script, **env_extra):
        # RPL-647 fixture: the configuration read (fingerprint) answers with the same settings unless a test overrides it.
        script.setdefault("lambda get-function-configuration", [_resp(out=CFG_JSON)])
        self.script_file.write_text(json.dumps(script))
        self.state.unlink(missing_ok=True)
        self.gh_state.unlink(missing_ok=True)
        proc = subprocess.run(
            ["bash", str(SCRIPTS / name)],
            env=self.env(**env_extra),
            capture_output=True,
            text=True,
            timeout=60,
        )
        return proc

    def calls(self):
        if not self.log.exists():
            return []
        return [line for line in self.log.read_text().splitlines() if line.strip()]

    def calls_of(self, op):
        return [c for c in self.calls() if c.startswith(op + " ")]

    def happy_script(self, live_after="6\tREVB"):
        return {
            "s3api head-object query=Metadata.sha256": [
                _resp(rc=1, err="An error occurred (404) when calling the HeadObject operation: Not Found"),
                _resp(out=self.sha),
            ],
            "s3api head-object query=VersionId": [_resp(out="VER123")],
            "s3api head-object query=Metadata.sha256 vid=VER123": [_resp(out=self.sha)],
            "s3api put-object": [_resp(out="{}")],
            "lambda get-alias": [_resp(out="5\tREVA"), _resp(out="5\tREVA"), _resp(out=live_after)],
            "lambda get-function-configuration query=RevisionId": [_resp(out="REVF1")],
            "lambda update-function-code": [_resp(out="SECRET-BODY-DO-NOT-PRINT")],
            "lambda wait": [_resp()],
            "lambda get-function-configuration query=[LastUpdateStatus,CodeSha256,RevisionId]": [
                _resp(out=f"Successful\t{self.b64}\tREVF2")
            ],
            "lambda publish-version": [_resp(out="6")],
            "lambda get-function-configuration q=6 query=CodeSha256": [_resp(out=self.b64)],
            "lambda update-alias": [_resp(out="{}")],
            "lambda get-function-configuration q=live query=[State,CodeSha256]": [
                _resp(out=f"Active\t{self.b64}")
            ],
        }

    # ---- gate: default off and allowlist

    def test_off_by_default_makes_no_aws_call(self):
        env_off = {"LAMBDA_RELEASE_ENABLED": "false"}
        proc = self.run_script("release.sh", {}, **env_off)
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertIn("OFF", proc.stdout)
        self.assertEqual(self.calls(), [])

    def test_unset_switch_is_off(self):
        self.script_file.write_text("{}")
        env = self.env()
        del env["LAMBDA_RELEASE_ENABLED"]
        proc = subprocess.run(["bash", str(SCRIPTS / "release.sh")], env=env, capture_output=True, text=True)
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertEqual(self.calls(), [])

    def test_rollback_off_makes_no_aws_call(self):
        proc = self.run_script("rollback.sh", {}, LAMBDA_RELEASE_ENABLED="false", MODE="rollback", ROLLBACK_VERSION="5")
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertEqual(self.calls(), [])

    def test_gate_writes_enabled_false_without_aws(self):
        out_file = self.tmp / "gh_output"
        proc = self.run_script("gate.sh", {}, LAMBDA_RELEASE_ENABLED="false", GITHUB_OUTPUT=str(out_file))
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertEqual(out_file.read_text().strip(), "enabled=false")
        self.assertEqual(self.calls(), [])

    def test_unlisted_product_is_refused_before_aws(self):
        proc = self.run_script("release.sh", {}, PRODUCT="core")
        self.assertNotEqual(proc.returncode, 0)
        self.assertIn("allowlist", proc.stderr)
        self.assertEqual(self.calls(), [])

    def test_wrong_caller_repository_is_refused_before_aws(self):
        proc = self.run_script("release.sh", {}, CALLER_REPOSITORY="ranikun-labs/carelog-be")
        self.assertNotEqual(proc.returncode, 0)
        self.assertEqual(self.calls(), [])

    def test_test_sha_must_match_caller_sha(self):
        proc = self.run_script("release.sh", {}, CALLER_SHA="b" * 40)
        self.assertNotEqual(proc.returncode, 0)
        self.assertEqual(self.calls(), [])

    # ---- zip checks: no S3 or Lambda write on any failure here

    def test_digest_mismatch_stops_before_any_aws_call(self):
        proc = self.run_script("release.sh", self.happy_script(), EXPECTED_SHA256="0" * 64)
        self.assertNotEqual(proc.returncode, 0)
        self.assertIn("SHA-256 mismatch", proc.stderr)
        self.assertEqual(self.calls(), [])

    def test_uncompressed_size_over_limit_stops_before_aws(self):
        proc = self.run_script("release.sh", self.happy_script(), LAMBDA_RELEASE_MAX_UNZIPPED_BYTES="1")
        self.assertNotEqual(proc.returncode, 0)
        self.assertIn("250 MiB", proc.stderr)
        self.assertEqual(self.calls(), [])

    def test_existing_key_with_other_digest_is_not_overwritten(self):
        script = self.happy_script()
        script["s3api head-object query=Metadata.sha256"] = [_resp(out="f" * 64)]
        proc = self.run_script("release.sh", script)
        self.assertNotEqual(proc.returncode, 0)
        self.assertIn("different digest", proc.stderr)
        self.assertEqual(self.calls_of("s3api put-object"), [])
        self.assertEqual(self.calls_of("lambda update-function-code"), [])

    def test_existing_key_with_same_digest_is_reused(self):
        script = self.happy_script()
        script["s3api head-object query=Metadata.sha256"] = [_resp(out=self.sha)]
        proc = self.run_script("release.sh", script)
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertEqual(self.calls_of("s3api put-object"), [])
        self.assertIn("reused", proc.stdout)

    # ---- happy path and the order of writes

    def test_happy_path_publishes_then_moves_alias_with_revision(self):
        proc = self.run_script("release.sh", self.happy_script())
        self.assertEqual(proc.returncode, 0, proc.stdout + proc.stderr)
        self.assertIn("RELEASED: alias live -> 6 (previous 5)", proc.stdout)
        updates = self.calls_of("lambda update-alias")
        self.assertEqual(len(updates), 1)
        self.assertIn("--function-version 6", updates[0])
        self.assertIn("--revision-id REVA", updates[0])
        self.assertNotIn("$LATEST", " ".join(self.calls()))
        publish = self.calls_of("lambda publish-version")[0]
        self.assertIn(f"--code-sha256 {self.b64}", publish)
        self.assertIn("--revision-id REVF2", publish)
        code_update = self.calls_of("lambda update-function-code")[0]
        self.assertIn(f"--s3-key dev-lambda/finance/{SHA_A}/{self.sha}.zip", code_update)
        self.assertIn("--s3-object-version VER123", code_update)
        self.assertIn("--revision-id REVF1", code_update)
        self.assertIn("--checksum-sha256", " ".join(self.calls_of("s3api put-object")))

    def test_response_bodies_are_not_printed(self):
        proc = self.run_script("release.sh", self.happy_script())
        self.assertNotIn("SECRET-BODY-DO-NOT-PRINT", proc.stdout + proc.stderr)

    def test_code_sha_mismatch_after_update_publishes_nothing(self):
        script = self.happy_script()
        script["lambda get-function-configuration query=[LastUpdateStatus,CodeSha256,RevisionId]"] = [
            _resp(out="Successful\tOTHERB64\tREVF2")
        ]
        proc = self.run_script("release.sh", script)
        self.assertNotEqual(proc.returncode, 0)
        self.assertEqual(self.calls_of("lambda publish-version"), [])
        self.assertEqual(self.calls_of("lambda update-alias"), [])

    def test_published_version_digest_mismatch_leaves_alias_alone(self):
        script = self.happy_script()
        script["lambda get-function-configuration q=6 query=CodeSha256"] = [_resp(out="OTHER")]
        proc = self.run_script("release.sh", script)
        self.assertNotEqual(proc.returncode, 0)
        self.assertEqual(self.calls_of("lambda update-alias"), [])

    # ---- concurrency: RevisionId conflicts are refused, never retried

    def test_revision_conflict_on_switch_is_refused_and_not_retried(self):
        script = self.happy_script()
        script["lambda update-alias"] = [_resp(rc=1, err="PreconditionFailed: revision mismatch")]
        script["lambda get-alias"] = [_resp(out="5\tREVA"), _resp(out="5\tREVA"), _resp(out="5\tREVX")]
        proc = self.run_script("release.sh", script)
        self.assertNotEqual(proc.returncode, 0)
        self.assertIn("refused", proc.stderr)
        self.assertEqual(len(self.calls_of("lambda update-alias")), 1)

    def test_alias_moved_by_someone_else_during_switch_is_not_touched(self):
        script = self.happy_script()
        script["lambda update-alias"] = [_resp(rc=1, err="error")]
        script["lambda get-alias"] = [_resp(out="5\tREVA"), _resp(out="5\tREVA"), _resp(out="7\tREVZ")]
        proc = self.run_script("release.sh", script)
        self.assertNotEqual(proc.returncode, 0)
        self.assertEqual(len(self.calls_of("lambda update-alias")), 1)

    def test_alias_changed_before_switch_is_not_touched(self):
        script = self.happy_script()
        script["lambda get-alias"] = [_resp(out="5\tREVA"), _resp(out="4\tREVQ")]
        proc = self.run_script("release.sh", script)
        self.assertNotEqual(proc.returncode, 0)
        self.assertEqual(self.calls_of("lambda update-alias"), [])

    # ---- failure after the switch: revert to the recorded previous version

    def test_failed_status_check_reverts_to_previous_version(self):
        script = self.happy_script()
        script["lambda get-function-configuration q=live query=[State,CodeSha256]"] = [_resp(out="Active\tWRONG")]
        script["lambda get-alias"] = [
            _resp(out="5\tREVA"),
            _resp(out="5\tREVA"),
            _resp(out="6\tREVB"),
            _resp(out="6\tREVB"),
            _resp(out="5\tREVC"),
        ]
        script["lambda get-function-configuration q=live query=State"] = [_resp(out="Active")]
        proc = self.run_script("release.sh", script)
        self.assertNotEqual(proc.returncode, 0)
        self.assertIn("back at 5", proc.stderr)
        updates = self.calls_of("lambda update-alias")
        self.assertEqual(len(updates), 2)
        self.assertIn("--function-version 5", updates[1])
        self.assertIn("--revision-id REVB", updates[1])

    def test_failed_revert_is_reported_as_failure(self):
        script = self.happy_script()
        script["lambda get-function-configuration q=live query=[State,CodeSha256]"] = [_resp(out="Active\tWRONG")]
        script["lambda update-alias"] = [_resp(out="{}"), _resp(rc=1, err="throttled")]
        script["lambda get-alias"] = [
            _resp(out="5\tREVA"),
            _resp(out="5\tREVA"),
            _resp(out="6\tREVB"),
            _resp(out="6\tREVB"),
            _resp(out="6\tREVB"),
        ]
        proc = self.run_script("release.sh", script)
        self.assertEqual(proc.returncode, 2)
        self.assertIn("ROLLBACK FAILED", proc.stderr)
        self.assertEqual(len(self.calls_of("lambda update-alias")), 2)

    # ---- rollback-only run

    def rollback_script(self, alias_before="6\tREVB", alias_after="5\tREVC"):
        return {
            "lambda get-function-configuration q=5 query=State": [_resp(out="Active")],
            "lambda get-alias": [_resp(out=alias_before), _resp(out=alias_before), _resp(out=alias_after)],
            "lambda update-alias": [_resp(out="{}")],
            "lambda get-function-configuration q=live query=State": [_resp(out="Active")],
        }

    def test_rollback_moves_alias_to_published_version_only(self):
        proc = self.run_script("rollback.sh", self.rollback_script(), MODE="rollback", ROLLBACK_VERSION="5")
        self.assertEqual(proc.returncode, 0, proc.stderr)
        updates = self.calls_of("lambda update-alias")
        self.assertEqual(len(updates), 1)
        self.assertIn("--function-version 5", updates[0])
        self.assertIn("--revision-id REVB", updates[0])
        self.assertEqual(self.calls_of("lambda update-function-code"), [])
        self.assertEqual(self.calls_of("lambda publish-version"), [])

    def test_rollback_refuses_latest_before_aws(self):
        proc = self.run_script("rollback.sh", {}, MODE="rollback", ROLLBACK_VERSION="$LATEST")
        self.assertNotEqual(proc.returncode, 0)
        self.assertEqual(self.calls(), [])

    def test_rollback_refuses_non_numeric_before_aws(self):
        proc = self.run_script("rollback.sh", {}, MODE="rollback", ROLLBACK_VERSION="5;rm")
        self.assertNotEqual(proc.returncode, 0)
        self.assertEqual(self.calls(), [])

    def test_rollback_to_current_version_is_a_noop(self):
        proc = self.run_script(
            "rollback.sh", self.rollback_script(alias_before="5\tREVB"), MODE="rollback", ROLLBACK_VERSION="5"
        )
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertEqual(self.calls_of("lambda update-alias"), [])

    def test_rollback_failure_is_reported(self):
        script = self.rollback_script(alias_after="6\tREVB")
        script["lambda update-alias"] = [_resp(rc=1, err="PreconditionFailed")]
        proc = self.run_script("rollback.sh", script, MODE="rollback", ROLLBACK_VERSION="5")
        self.assertEqual(proc.returncode, 2)
        self.assertIn("ROLLBACK FAILED", proc.stderr)
        self.assertEqual(len(self.calls_of("lambda update-alias")), 1)

    # ---- review fixes (RPL-647 second round)

    def test_other_version_after_switch_is_not_reverted(self):
        # Reads: prev 5, pre-switch 5, after switch someone else set 7, rollback read 7. Only our switch may be written.
        script = self.happy_script()
        script["lambda get-function-configuration q=live query=[State,CodeSha256]"] = [_resp(out="Active\tWRONG")]
        script["lambda get-alias"] = [
            _resp(out="5\tREVA"), _resp(out="5\tREVA"), _resp(out="7\tREVZ"), _resp(out="7\tREVZ"),
        ]
        proc = self.run_script("release.sh", script)
        self.assertEqual(proc.returncode, 2, proc.stderr)
        self.assertIn("Manual check required", proc.stderr)
        self.assertEqual(len(self.calls_of("lambda update-alias")), 1)

    def test_rollback_write_error_then_reread_at_target_and_active_is_success(self):
        script = {
            "lambda get-alias": [_resp(out="6\tREVB"), _resp(out="6\tREVB"), _resp(out="5\tREVC")],
            "lambda get-function-configuration q=5 query=State": [_resp(out="Active")],
            "lambda get-function-configuration q=live query=State": [_resp(out="Active")],
            "lambda update-alias": [_resp(rc=1, err="throttled")],
        }
        proc = self.run_script("rollback.sh", script, MODE="rollback", ROLLBACK_VERSION="5")
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertEqual(len(self.calls_of("lambda update-alias")), 1)

    def test_zip_name_outside_the_allowed_pattern_is_refused_before_aws(self):
        bad = self.tmp / "bad name.zip"
        bad.write_bytes(self.zip_path.read_bytes())
        sha = hashlib.sha256(bad.read_bytes()).hexdigest()
        proc = self.run_script("release.sh", self.happy_script(), ZIP_PATH=str(bad), EXPECTED_SHA256=sha)
        self.assertNotEqual(proc.returncode, 0)
        self.assertEqual(self.calls(), [])

    def test_only_refs_heads_dev_and_push_pass_the_gate(self):
        for env in ({"CALLER_REF": "refs/heads/feature/x"}, {"EVENT_NAME": "workflow_dispatch"}):
            with self.subTest(env=env):
                proc = self.run_script("release.sh", self.happy_script(), **env)
                self.assertNotEqual(proc.returncode, 0)
                self.assertEqual(self.calls(), [])

    def test_workflow_repository_must_be_platform_infra_or_refuse(self):
        for value in ("", "ranikun-labs/other-repo"):
            with self.subTest(value=value):
                proc = self.run_script("release.sh", self.happy_script(), WORKFLOW_REPOSITORY=value)
                self.assertNotEqual(proc.returncode, 0)
                self.assertIn("workflow repository", proc.stderr)
                self.assertEqual(self.calls(), [])

    def test_checked_out_scripts_must_be_the_reusable_workflow_commit(self):
        proc = self.run_script("release.sh", self.happy_script(), WORKFLOW_SHA="0" * 40)
        self.assertNotEqual(proc.returncode, 0)
        self.assertIn("reusable workflow", proc.stderr)
        self.assertEqual(self.calls(), [])

    def test_workflow_structure_gate_has_no_environment_and_no_token_secret(self):
        import yaml

        text = (REPO / ".github" / "workflows" / "dev-lambda-release.yml").read_text()
        self.assertNotIn("platform_infra_read_token", text)
        self.assertNotIn("secrets.", text)
        self.assertNotIn("secrets[", text)
        wf = yaml.safe_load(text)
        jobs = wf["jobs"]
        self.assertNotIn("environment", jobs["gate"])
        for job in ("release", "rollback"):
            self.assertIn("environment", jobs[job])
            self.assertEqual(jobs[job]["needs"], "gate")
        # The reusable workflow's own commit comes from the job context. github.workflow_sha is the caller's context.
        self.assertNotIn("github.workflow_sha", text)
        self.assertIn("ref: ${{ job.workflow_sha }}", text)
        self.assertIn("WORKFLOW_SHA: ${{ job.workflow_sha }}", text)
        self.assertIn("WORKFLOW_REPOSITORY: ${{ job.workflow_repository }}", text)
        # The ZIP file name is checked before the path is written to GITHUB_ENV.
        check = text.index(r"^[A-Za-z0-9._-]+\.zip$")
        self.assertLess(check, text.index('>> "$GITHUB_ENV"'))
        self.assertNotIn("platform_infra_read_token", text)
        # Every job that runs gate.sh must pass the repository check input (per job, not a text match).
        for job_name, job in jobs.items():
            for step in job.get("steps", []):
                if "gate.sh" in str(step.get("run", "")):
                    self.assertIn("WORKFLOW_REPOSITORY", step.get("env", {}), job_name)

    # ---- RPL-647 guards: latest commit, DB migration gate, same-version rerun, rollback events

    def make_repo(self, files_by_commit):
        """Creates a git repo with one commit per entry (dict of path -> text). Returns the list of commit SHAs."""
        repo = self.tmp / "caller"
        repo.mkdir()
        subprocess.run(["git", "-C", str(repo), "init", "-q"], check=True)
        shas = []
        for files in files_by_commit:
            for path, text in files.items():
                target = repo / path
                target.parent.mkdir(parents=True, exist_ok=True)
                target.write_text(text)
            subprocess.run(["git", "-C", str(repo), "add", "-A"], check=True)
            subprocess.run(
                ["git", "-C", str(repo), "-c", "user.name=t", "-c", "user.email=t@example.invalid",
                 "commit", "-q", "-m", "c", "--allow-empty"],
                check=True,
            )
            shas.append(subprocess.run(["git", "-C", str(repo), "rev-parse", "HEAD"],
                                       capture_output=True, text=True, check=True).stdout.strip())
        return str(repo), shas

    def test_superseded_before_upload_writes_nothing_and_is_not_reported_deployed(self):
        self.set_tips([{"out": "b" * 40}])
        out = self.tmp / "gh_output"
        proc = self.run_script("release.sh", self.happy_script(), GITHUB_OUTPUT=str(out))
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertIn("SUPERSEDED", proc.stdout)
        self.assertEqual(out.read_text().strip(), "deploy_state=superseded")
        self.assertEqual(self.calls(), [])

    def test_tip_moves_during_publish_does_not_move_the_alias(self):
        self.set_tips([{"out": SHA_A}, {"out": "b" * 40}])
        out = self.tmp / "gh_output"
        proc = self.run_script("release.sh", self.happy_script(), GITHUB_OUTPUT=str(out))
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertIn("SUPERSEDED before the switch", proc.stdout)
        self.assertEqual(self.calls_of("lambda update-alias"), [])
        self.assertEqual(out.read_text().strip(), "deploy_state=superseded")

    def test_unreadable_dev_tip_fails_closed(self):
        self.set_tips([{"rc": 1, "err": "HTTP 500"}])
        proc = self.run_script("release.sh", self.happy_script())
        self.assertNotEqual(proc.returncode, 0)
        self.assertIn("nothing deployed", proc.stderr)
        self.assertEqual(self.calls(), [])

    def test_migration_change_since_applied_sha_blocks_before_any_write(self):
        repo, shas = self.make_repo([{"src/a.txt": "a"}, {"db/migration/V2.sql": "alter"}])
        applied, head = shas
        self.set_tips([{"out": head}])
        out = self.tmp / "gh_output"
        proc = self.run_script(
            "release.sh", self.happy_script(), TEST_SHA=head, CALLER_SHA=head, REPO_DIR=repo,
            MIGRATION_PATH_REGEX="^db/migration/", DB_APPLIED_SHA=applied, GITHUB_OUTPUT=str(out),
        )
        # RPL-647 (Owner 2026-12-27): a DB block is a failure now (was exit 0 + skipped_db_migration). Intended change.
        self.assertEqual(proc.returncode, 1, proc.stdout + proc.stderr)
        self.assertIn("blocked", proc.stdout + proc.stderr)
        self.assertEqual(out.read_text().strip(), "deploy_state=blocked_db_migration")
        self.assertEqual(self.calls(), [])

    def test_unknown_applied_sha_blocks_fail_closed(self):
        repo, shas = self.make_repo([{"src/a.txt": "a"}, {"src/b.txt": "b"}])
        head = shas[1]
        self.set_tips([{"out": head}])
        proc = self.run_script(
            "release.sh", self.happy_script(), TEST_SHA=head, CALLER_SHA=head, REPO_DIR=repo,
            MIGRATION_PATH_REGEX="^db/migration/", DB_APPLIED_SHA="",
        )
        # RPL-647 (Owner 2026-12-27): a block is a failure, not a success. Intended change, see the report table.
        self.assertEqual(proc.returncode, 1, proc.stdout + proc.stderr)
        self.assertIn("blocked", proc.stdout + proc.stderr)
        self.assertEqual(self.calls(), [])

    def test_no_migration_change_releases_normally(self):
        repo, shas = self.make_repo([{"src/a.txt": "a"}, {"src/b.txt": "b"}])
        applied, head = shas
        self.set_tips([{"out": head}])
        script = self.happy_script()
        script["s3api head-object query=Metadata.sha256"] = [_resp(out=self.sha)]
        proc = self.run_script(
            "release.sh", script, TEST_SHA=head, CALLER_SHA=head, REPO_DIR=repo,
            MIGRATION_PATH_REGEX="^db/migration/", DB_APPLIED_SHA=applied,
        )
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertIn("RELEASED", proc.stdout)

    def test_ssm_applied_sha_read_failure_blocks(self):
        repo, shas = self.make_repo([{"src/a.txt": "a"}, {"src/b.txt": "b"}])
        head = shas[1]
        self.set_tips([{"out": head}])
        script = self.happy_script()
        script["ssm get-parameter"] = [_resp(rc=255, err="AccessDenied")]
        proc = self.run_script(
            "release.sh", script, TEST_SHA=head, CALLER_SHA=head, REPO_DIR=repo,
            MIGRATION_PATH_REGEX="^db/migration/", DB_APPLIED_SHA_SSM_PARAMETER="/ranikun/dev/finance/db-applied-sha",
        )
        self.assertNotEqual(proc.returncode, 0)
        self.assertIn("fail closed", proc.stderr)
        self.assertEqual(self.calls_of("s3api put-object"), [])

    def test_same_version_rerun_is_already_deployed_and_moves_nothing(self):
        self.set_tips([{"out": SHA_A}])
        script = self.happy_script()
        script["lambda publish-version"] = [_resp(out="5")]
        script["lambda get-function-configuration q=5 query=CodeSha256"] = [_resp(out=self.b64)]
        script["lambda get-alias"] = [_resp(out="5\tREVA")]
        out = self.tmp / "gh_output"
        proc = self.run_script("release.sh", script, GITHUB_OUTPUT=str(out))
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertIn("ALREADY DEPLOYED", proc.stdout)
        self.assertEqual(self.calls_of("lambda update-alias"), [])
        self.assertEqual(out.read_text().strip(), "deploy_state=already_deployed")

    def test_release_is_refused_from_workflow_dispatch(self):
        proc = self.run_script("release.sh", {}, EVENT_NAME="workflow_dispatch")
        self.assertNotEqual(proc.returncode, 0)
        self.assertEqual(self.calls(), [])

    def test_rollback_may_come_from_workflow_dispatch(self):
        script = {
            "lambda get-function-configuration q=5 query=State": [_resp(out="Active")],
            "lambda get-alias": [_resp(out="6\tREVB"), _resp(out="6\tREVB"), _resp(out="5\tREVC")],
            "lambda update-alias": [_resp(out="{}")],
            "lambda get-function-configuration q=live query=State": [_resp(out="Active")],
        }
        proc = self.run_script("rollback.sh", script, MODE="rollback", ROLLBACK_VERSION="5", EVENT_NAME="workflow_dispatch")
        self.assertEqual(proc.returncode, 0, proc.stderr)

    # ---- RPL-647 review round 2: visible outcome, warnings, no ARN in errors, docs wording

    def test_workflow_exports_deploy_state_to_callers(self):
        import yaml
        doc = yaml.safe_load((REPO / ".github/workflows/dev-lambda-release.yml").read_text())
        outputs = doc[True]["workflow_call"].get("outputs", {})
        self.assertIn("deploy_state", outputs)
        value = outputs["deploy_state"]["value"]
        self.assertIn("jobs.release.outputs.deploy_state", value)
        self.assertIn("jobs.rollback.outputs.deploy_state", value)
        self.assertIn("deploy_state", doc["jobs"]["release"]["outputs"])
        self.assertIn("deploy_state", doc["jobs"]["rollback"]["outputs"])

    def test_skipped_run_prints_a_notice_and_writes_state(self):
        self.set_tips([{"out": "b" * 40}])
        out = self.tmp / "gh_output"
        proc = self.run_script("release.sh", self.happy_script(), GITHUB_OUTPUT=str(out))
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertIn("::notice", proc.stdout)
        self.assertIn("deploy_state=superseded", out.read_text())

    def test_empty_migration_regex_warns_that_db_gate_is_off(self):
        self.set_tips([{"out": SHA_A}])
        script = self.happy_script()
        script["s3api head-object query=Metadata.sha256"] = [_resp(out=self.sha)]
        proc = self.run_script("release.sh", script, MIGRATION_PATH_REGEX="")
        self.assertIn("::warning", proc.stdout + proc.stderr)

    def test_ssm_read_error_does_not_print_arn_or_account(self):
        repo, shas = self.make_repo([{"src/a.txt": "a"}, {"src/b.txt": "b"}])
        head = shas[1]
        self.set_tips([{"out": head}])
        leaked = "arn:aws:ssm:ap-northeast-2:123456789012:parameter/ranikun/dev/db"
        script = self.happy_script()
        script["ssm get-parameter"] = [_resp(rc=255, err=f"ParameterNotFound: {leaked}")]
        proc = self.run_script(
            "release.sh", script, TEST_SHA=head, CALLER_SHA=head, REPO_DIR=repo,
            MIGRATION_PATH_REGEX="^db/migration/", DB_APPLIED_SHA_SSM_PARAMETER="/ranikun/dev/db",
        )
        self.assertNotEqual(proc.returncode, 0)
        self.assertNotIn("123456789012", proc.stdout + proc.stderr)
        self.assertNotIn("parameter/ranikun", proc.stdout + proc.stderr)

    def test_rollback_already_at_target_records_state(self):
        out = self.tmp / "gh_output"
        script = {
            "lambda get-function-configuration q=5 query=State": [_resp(out="Active")],
            "lambda get-alias": [_resp(out="5\tREVC")],
        }
        proc = self.run_script("rollback.sh", script, MODE="rollback", ROLLBACK_VERSION="5",
                               EVENT_NAME="workflow_dispatch", GITHUB_OUTPUT=str(out))
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertIn("deploy_state=already_at_target", out.read_text() if out.exists() else "")

    def test_docs_wording_fixed(self):
        text = (REPO / "docs/dev-lambda-release.md").read_text()
        self.assertNotIn("마이그레이션과 무관하다", text)
        self.assertIn("DDL은 되돌리지 않는다", text)
        self.assertIn("qualifier", text)
        self.assertIn("deploy_state", text)
        self.assertIn("MIGRATION_PATH_REGEX", text)

    # ---- helpers and static checks

    def test_hex_to_b64_matches_raw_digest(self):
        cmd = f'source "{SCRIPTS}/lib.sh"; hex_to_b64 "{self.sha}"'
        proc = subprocess.run(["bash", "-c", cmd], capture_output=True, text=True)
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertEqual(proc.stdout.strip(), self.b64)

    # ---- RPL-647 (2026-12-28): products, configuration, route, public checks, DB hold. All AWS/curl calls are fakes.

    OAUTH_CALLER = "ranikun-labs/oh-my-ai"
    IDENTITY_CALLER = "ranikun-labs/platform-services"
    CFG_DIFF = json.dumps({"Environment": {"Variables": {"FEATURE_FLAG": "off"}}, "MemorySize": 512,
                           "Timeout": 10, "Runtime": "java21", "Handler": "app.Handler"})

    def product_env(self, product, caller, **extra):
        base = {
            "PRODUCT": product, "CALLER_REPOSITORY": caller,
            "ROUTE_API_ID": "abc123de", "ROUTE_INTEGRATION_ID": "def456gh",
        }
        base.update(extra)
        return base

    def route_script(self, function, alias="live"):
        return {"apigatewayv2 get-integration query=IntegrationUri": [
            _resp(out=f"arn:aws:apigateway:ap-northeast-2:lambda:path/2015-03-31/functions/"
                      f"arn:aws:lambda:ap-northeast-2:111122223333:function:{function}:{alias}/invocations")
        ]}

    def with_desc(self, script, new="6"):
        script["lambda get-function-configuration q=5 query=Description"] = [
            _resp(out=f"commit={SHA_A} package_sha256={self.sha}")]
        script[f"lambda get-function-configuration q={new} query=Description"] = [
            _resp(out=f"commit={SHA_A} package_sha256={self.sha}")]
        script["lambda get-function-configuration q=live query=State"] = [_resp(out="Active")]
        return script

    def test_oauth_without_alias_refuses_before_any_write(self):
        script = self.with_desc(self.happy_script())
        script["lambda get-alias"] = [_resp(rc=255, err="ResourceNotFoundException: alias not found")]
        proc = self.run_script("release.sh", script, **self.product_env("devai-oauth", self.OAUTH_CALLER))
        self.assertEqual(proc.returncode, 1, proc.stdout + proc.stderr)
        self.assertIn("alias live is missing", proc.stderr)
        self.assertEqual(self.calls_of("s3api put-object"), [])
        self.assertEqual(self.calls_of("lambda update-function-code"), [])

    def test_route_on_latest_refuses_before_code_update(self):
        script = self.with_desc(self.happy_script())
        script.update({"apigatewayv2 get-integration query=IntegrationUri": [_resp(
            out="arn:aws:apigateway:ap-northeast-2:lambda:path/2015-03-31/functions/"
                "arn:aws:lambda:ap-northeast-2:111122223333:function:dev-platform-mcp-resource/invocations")]})
        proc = self.run_script("release.sh", script, **self.product_env("devai-mcp", self.OAUTH_CALLER))
        self.assertEqual(proc.returncode, 1, proc.stdout + proc.stderr)
        self.assertIn("does not call alias live", proc.stderr)
        self.assertEqual(self.calls_of("lambda update-function-code"), [])
        self.assertEqual(self.calls_of("s3api put-object"), [])

    def test_route_inputs_missing_refuses_before_any_write(self):
        script = self.with_desc(self.happy_script())
        proc = self.run_script("release.sh", script, **self.product_env(
            "devai-oauth", self.OAUTH_CALLER, ROUTE_API_ID="", ROUTE_INTEGRATION_ID=""))
        self.assertEqual(proc.returncode, 1, proc.stdout + proc.stderr)
        self.assertIn("route check not configured", proc.stderr)
        self.assertEqual(self.calls_of("lambda update-function-code"), [])

    def test_identity_moves_only_alias_live(self):
        script = self.with_desc(self.happy_script())
        script.update(self.route_script("ranikun-platform-dev-identity"))
        proc = self.run_script("release.sh", script, **self.product_env("identity", self.IDENTITY_CALLER))
        self.assertEqual(proc.returncode, 0, proc.stdout + proc.stderr)
        updates = self.calls_of("lambda update-alias")
        self.assertEqual(len(updates), 1)
        self.assertIn("--name live", updates[0])
        self.assertNotIn("document-hub", " ".join(self.calls()))

    def test_latest_config_differs_from_live_refuses_before_write(self):
        script = self.with_desc(self.happy_script())
        script.update(self.route_script("dev-platform-mcp-resource"))
        script["lambda get-function-configuration q=5"] = [_resp(out=self.CFG_DIFF)]
        proc = self.run_script("release.sh", script, **self.product_env("devai-mcp", self.OAUTH_CALLER))
        self.assertEqual(proc.returncode, 1, proc.stdout + proc.stderr)
        self.assertIn("differs from live version 5", proc.stderr)
        self.assertEqual(self.calls_of("s3api put-object"), [])
        self.assertEqual(self.calls_of("lambda update-function-code"), [])

    def test_new_version_config_differs_does_not_switch_alias(self):
        script = self.with_desc(self.happy_script())
        script["lambda get-function-configuration q=6"] = [_resp(out=self.CFG_DIFF)]
        proc = self.run_script("release.sh", script)
        self.assertEqual(proc.returncode, 1, proc.stdout + proc.stderr)
        self.assertIn("alias not moved", proc.stderr)
        self.assertEqual(self.calls_of("lambda update-alias"), [])

    def test_publish_description_carries_commit_and_package_digest(self):
        proc = self.run_script("release.sh", self.with_desc(self.happy_script()))
        self.assertEqual(proc.returncode, 0, proc.stdout + proc.stderr)
        publish = self.calls_of("lambda publish-version")[0]
        self.assertIn(f"--description commit={SHA_A} package_sha256={self.sha}", publish)
        self.assertIn("live summary: live -> version 6", proc.stdout)
        self.assertIn(f"description: commit={SHA_A} package_sha256={self.sha}", proc.stdout)

    def test_public_check_failure_reverts_to_previous_version(self):
        script = self.with_desc(self.happy_script())
        script.update(self.route_script("dev-platform-mcp-resource"))
        script["lambda get-alias"] = [
            _resp(out="5\tREVA"), _resp(out="5\tREVA"), _resp(out="6\tREVB"), _resp(out="6\tREVB"),
            _resp(out="6\tREVB"), _resp(out="5\tREVC"), _resp(out="5\tREVC"),
        ]
        proc = self.run_script("release.sh", script, FAKE_CURL_CODE="200", FAKE_CURL_LOG=str(self.tmp / "curl.log"),
                               **self.product_env("devai-mcp", self.OAUTH_CALLER))
        self.assertEqual(proc.returncode, 1, proc.stdout + proc.stderr)
        self.assertIn("release reverted", proc.stderr)
        updates = self.calls_of("lambda update-alias")
        self.assertEqual(len(updates), 2)
        self.assertIn("--function-version 5", updates[1])
        curl_calls = (self.tmp / "curl.log").read_text()
        self.assertIn("https://mcp.devai.ranikunlabs.com/mcp", curl_calls)

    def test_public_check_passes_on_401(self):
        script = self.with_desc(self.happy_script())
        script.update(self.route_script("dev-platform-mcp-resource"))
        proc = self.run_script("release.sh", script, FAKE_CURL_CODE="401", FAKE_CURL_LOG=str(self.tmp / "curl.log"),
                               **self.product_env("devai-mcp", self.OAUTH_CALLER))
        self.assertEqual(proc.returncode, 0, proc.stdout + proc.stderr)
        self.assertIn("public check: passed", proc.stdout)

    def test_db_change_failure_is_not_reverted_automatically(self):
        script = self.with_desc(self.happy_script())
        script.update(self.route_script("dev-platform-mcp-resource"))
        script["lambda get-alias"] = [
            _resp(out="5\tREVA"), _resp(out="5\tREVA"), _resp(out="6\tREVB"), _resp(out="6\tREVB"),
        ]
        out = self.tmp / "gh_output"
        proc = self.run_script("release.sh", script, FAKE_CURL_CODE="200", FAKE_CURL_LOG=str(self.tmp / "curl.log"),
                               DB_OR_FORMAT_CHANGE="true", GITHUB_OUTPUT=str(out),
                               **self.product_env("devai-mcp", self.OAUTH_CALLER))
        self.assertEqual(proc.returncode, 2, proc.stdout + proc.stderr)
        self.assertIn("NO AUTOMATIC REVERT", proc.stderr)
        self.assertEqual(len(self.calls_of("lambda update-alias")), 1)
        self.assertEqual(out.read_text().strip(), "deploy_state=failed_manual_required")

    def test_config_difference_at_failure_blocks_automatic_revert(self):
        script = self.with_desc(self.happy_script())
        script["lambda get-function-configuration q=6"] = [_resp(out=CFG_JSON), _resp(out=self.CFG_DIFF)]
        script["lambda get-function-configuration q=live query=[State,CodeSha256]"] = [_resp(out=f"Active\tWRONG")]
        proc = self.run_script("release.sh", script)
        self.assertEqual(proc.returncode, 2, proc.stdout + proc.stderr)
        self.assertIn("NO AUTOMATIC REVERT", proc.stderr)
        self.assertEqual(len(self.calls_of("lambda update-alias")), 1)

    def test_manual_rollback_config_difference_needs_confirmation(self):
        script = {
            "lambda get-alias": [_resp(out="6\tREVB"), _resp(out="6\tREVB"), _resp(out="5\tREVC")],
            "lambda get-function-configuration q=5 query=State": [_resp(out="Active")],
            "lambda get-function-configuration q=5": [_resp(out=self.CFG_DIFF)],
            "lambda get-function-configuration q=live query=State": [_resp(out="Active")],
            "lambda update-alias": [_resp(out="{}")],
        }
        base = dict(MODE="rollback", ROLLBACK_VERSION="5", EVENT_NAME="workflow_dispatch")
        proc = self.run_script("rollback.sh", script, **base)
        self.assertEqual(proc.returncode, 1, proc.stdout + proc.stderr)
        self.assertIn("must confirm", proc.stderr)
        self.assertEqual(self.calls_of("lambda update-alias"), [])
        proc = self.run_script("rollback.sh", script, ROLLBACK_CONFIRM_CONFIG_DIFF="true", **base)
        self.assertEqual(proc.returncode, 0, proc.stdout + proc.stderr)
        self.assertEqual(len(self.calls_of("lambda update-alias")), 1)

    def test_secret_values_never_reach_output(self):
        secret = "SECRET-VALUE-DO-NOT-PRINT-7731"
        script = self.with_desc(self.happy_script())
        script["lambda get-function-configuration"] = [_resp(out=json.dumps({
            "Environment": {"Variables": {"API_KEY": secret}}, "MemorySize": 256, "Timeout": 10,
            "Runtime": "java21", "Handler": "app.Handler"}))]
        proc = self.run_script("release.sh", script)
        self.assertEqual(proc.returncode, 0, proc.stdout + proc.stderr)
        self.assertNotIn(secret, proc.stdout + proc.stderr)

    def test_non_descendant_newer_tip_is_a_failure_not_a_skip(self):
        self.set_tips([{"out": "b" * 40}])
        out = self.tmp / "gh_output"
        proc = self.run_script("release.sh", self.happy_script(), FAKE_GH_COMPARE="diverged",
                               GITHUB_OUTPUT=str(out))
        self.assertEqual(proc.returncode, 1, proc.stdout + proc.stderr)
        self.assertIn("does not descend", proc.stderr)
        self.assertEqual(self.calls(), [])

    def test_all_scripts_pass_bash_syntax_check(self):
        for path in sorted(SCRIPTS.glob("*.sh")):
            with self.subTest(script=path.name):
                proc = subprocess.run(["bash", "-n", str(path)], capture_output=True, text=True)
                self.assertEqual(proc.returncode, 0, proc.stderr)


if __name__ == "__main__":
    unittest.main()
