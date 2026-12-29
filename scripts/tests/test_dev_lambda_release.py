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
# RPL-647 test-only caller file (used only in the temp copy of lib.sh made by setUp).
TEST_CALLER_FILE = "ranikun-labs/finance-harness-be/.github/workflows/test-caller.yml"
REAL_PRODUCTS = json.loads((REPO / "config" / "dev-lambda-products.json").read_text())["products"]
# Each product's test caller file sits under that product's own repository (review 234 rule).
def caller_file_for(repository):
    return f"{repository}/.github/workflows/test-caller.yml"

SHA_A = "a" * 40
HEAD_SHA = __import__("subprocess").run(
    ["git", "-C", str(REPO), "rev-parse", "HEAD"], capture_output=True, text=True, check=True
).stdout.strip()
FN = "ranikun-finance-dev-lambda"
ACCOUNT = "111122223333"  # AWS documentation example, not a real account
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
for flag, abbr in (("--qualifier", "q"), ("--query", "query"), ("--version-id", "vid"),
                   ("--api-id", "api"), ("--integration-id", "iid"), ("--next-token", "tok")):
    if flag in args:
        opts[abbr] = args[args.index(flag) + 1]
parts = [f"{{k}}={{opts[k]}}" for k in ("q", "query", "vid", "api", "iid", "tok") if k in opts]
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
if resp.get("term"):
    os.kill(os.getppid(), 15)  # a cancelled job: the script gets SIGTERM while this call runs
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
import json, os, sys
a = sys.argv[1:]
with open(os.environ["FAKE_CURL_LOG"], "a") as f:
    f.write(" ".join(a) + "\\n")
# One answer for every call (FAKE_CURL_CODE, FAKE_CURL_BODY) or a list for successive calls (FAKE_CURL_SEQ; the last repeats).
seq = json.loads(os.environ.get("FAKE_CURL_SEQ", "null")) or [
    {{"code": os.environ.get("FAKE_CURL_CODE", "000"), "body": os.environ.get("FAKE_CURL_BODY", "")}}]
state = os.environ["FAKE_CURL_STATE"]
n = int(open(state).read()) if os.path.exists(state) else 0
with open(state, "w") as f:
    f.write(str(n + 1))
r = seq[min(n, len(seq) - 1)]
if "-o" in a:
    open(a[a.index("-o") + 1], "w").write(r.get("body", ""))
if "-w" in a:
    sys.stdout.write(r["code"])
sys.exit(r.get("rc", 0))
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
        # RPL-647 test-only setup: run the scripts from a temp copy whose lib.sh caller line is replaced by a test caller file.
        # The repository lib.sh stays unchanged (finance, carelog, identity have no caller file = refused; see test_dev_lambda_gate_caller.py).
        # LAMBDA_ROOT is derived from the lib.sh location, so the copy is a small git repo whose HEAD is the WORKFLOW_SHA.
        copy_root = self.tmp / "repo"
        self.scripts = copy_root / "scripts" / "dev-lambda-release"
        shutil.copytree(SCRIPTS, self.scripts)
        # RPL-647 A: lib.sh reads the product list from the commit root (LAMBDA_ROOT), so the copy needs the config too.
        shutil.copytree(REPO / "config", copy_root / "config")
        # RPL-647 A: the caller files now come from the product list. The copy gives a test caller file to the three
        # products that have none in the real list (finance, carelog, identity). Any other set = setup fails.
        config_path = copy_root / "config" / "dev-lambda-products.json"
        config = json.loads(config_path.read_text())
        no_caller = sorted(n for n, p in config["products"].items() if not p["caller_workflows"]["release"])
        if no_caller != ["carelog", "finance", "identity"]:
            raise RuntimeError(f"test setup: products without a caller file changed: {no_caller}")
        for name in no_caller:
            repo = config["products"][name]["repository"]
            config["products"][name]["caller_workflows"]["release"] = [caller_file_for(repo)]
        config_path.write_text(json.dumps(config))
        git_id = ["-c", "user.name=test", "-c", "user.email=test@example.invalid"]
        subprocess.run(["git", "-C", str(copy_root), "init", "-q"], check=True)
        subprocess.run(["git", "-C", str(copy_root), "add", "-A"], check=True)
        subprocess.run(["git", "-C", str(copy_root), *git_id, "commit", "-q", "-m", "test copy"], check=True)
        self.workflow_sha = subprocess.run(
            ["git", "-C", str(copy_root), "rev-parse", "HEAD"], capture_output=True, text=True, check=True
        ).stdout.strip()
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
            "WORKFLOW_SHA": self.workflow_sha,
            "FAKE_GH_SEQ": str(self.gh_seq),
            "FAKE_GH_STATE": str(self.gh_state),
            "WORKFLOW_REPOSITORY": "ranikun-labs/platform-infra",
            "HOME": str(self.tmp),
            "DEV_AWS_ACCOUNT_ID": ACCOUNT,
            "FAKE_CURL_LOG": str(self.tmp / "curl.log"),
            "FAKE_CURL_STATE": str(self.tmp / "curl-state"),
            "PUBLIC_CHECK_RETRY_DELAY": "0",
        }
        env.update(extra)
        # The caller ref must name the test file of the product being run (its own repository), unless a test sets it.
        if "CALLER_WORKFLOW_REF" not in extra:
            repo = REAL_PRODUCTS.get(env["PRODUCT"], {}).get("repository")
            if repo:
                env["CALLER_WORKFLOW_REF"] = caller_file_for(repo) + "@refs/heads/dev"
        return env

    def run_script(self, name, script, **env_extra):
        # RPL-647 fixture: the configuration read (fingerprint) answers with the same settings unless a test overrides it.
        script.setdefault("lambda get-function-configuration", [_resp(out=CFG_JSON)])
        self.script_file.write_text(json.dumps(script))
        self.state.unlink(missing_ok=True)
        self.gh_state.unlink(missing_ok=True)
        proc = subprocess.run(
            ["bash", str(self.scripts / name)],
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
            "lambda get-function-configuration q=6 query=[State,SnapStart.ApplyOn,SnapStart.OptimizationStatus]": [_resp(out="Active\tNone\tNone")],
            "lambda update-alias": [_resp(out="{}")],
            "lambda get-function-configuration q=live query=[State,CodeSha256]": [
                _resp(out=f"Active\t{self.b64}")
            ],
        }

    # ---- RPL-647: wait for the published version to be Active before any alias moves.
    # The poll interval is 0 and the budget small, so no test sleeps. Each poll costs at least one budget unit.
    WAIT_QUERY = "[State,SnapStart.ApplyOn,SnapStart.OptimizationStatus]"
    FAST_WAIT = {"LAMBDA_RELEASE_POLL_SECONDS": "0", "LAMBDA_RELEASE_ACTIVE_TIMEOUT_SECONDS": "2",
                 "LAMBDA_RELEASE_MAX_POLLS": "3"}

    def _is_wait_call(self, line, version):
        """A fake-aws log line of the readiness poll (the log holds the raw argument list)."""
        return line.startswith("lambda get-function-configuration ") and f"--qualifier {version} " in line \
            and "SnapStart.ApplyOn" in line

    def _wait_key(self, version):
        return f"lambda get-function-configuration q={version} query={self.WAIT_QUERY}"

    def test_pending_version_is_waited_for_before_the_alias_moves(self):
        script = self.happy_script()
        script[self._wait_key(6)] = [
            _resp(out="Pending\tNone\tNone"),
            _resp(out="Pending\tNone\tNone"),
            _resp(out="Active\tNone\tNone"),
        ]
        proc = self.run_script("release.sh", script, **self.FAST_WAIT)
        self.assert_moved_not_verified(proc)
        calls = self.calls()
        last_wait = max(i for i, c in enumerate(calls) if self._is_wait_call(c, 6))
        first_update = next(i for i, c in enumerate(calls) if c.startswith("lambda update-alias"))
        self.assertLess(last_wait, first_update, "the alias must move only after the version is Active")
        self.assertEqual(len([c for c in calls if self._is_wait_call(c, 6)]), 3)

    def test_failed_version_moves_no_alias(self):
        script = self.happy_script()
        script[self._wait_key(6)] = [_resp(out="Failed\tNone\tNone")]
        proc = self.run_script("release.sh", script, **self.FAST_WAIT)
        self.assertNotEqual(proc.returncode, 0)
        self.assertIn("not ready", proc.stderr)
        self.assertEqual(self.calls_of("lambda update-alias"), [])

    def test_timeout_while_pending_moves_no_alias(self):
        script = self.happy_script()
        script[self._wait_key(6)] = [_resp(out="Pending\tNone\tNone")]
        proc = self.run_script("release.sh", script, **self.FAST_WAIT)
        self.assertNotEqual(proc.returncode, 0)
        self.assertIn("timeout", proc.stderr)
        self.assertEqual(self.calls_of("lambda update-alias"), [])

    def test_read_error_while_waiting_moves_no_alias(self):
        script = self.happy_script()
        script[self._wait_key(6)] = [_resp(rc=1, err="ServiceException")]
        proc = self.run_script("release.sh", script, **self.FAST_WAIT)
        self.assertNotEqual(proc.returncode, 0)
        self.assertEqual(self.calls_of("lambda update-alias"), [])

    def test_snapstart_waits_for_optimization_to_be_on(self):
        script = self.happy_script()
        script[self._wait_key(6)] = [
            _resp(out="Active\tPublishedVersions\tOff"),
            _resp(out="Active\tPublishedVersions\tOn"),
        ]
        proc = self.run_script("release.sh", script, **self.FAST_WAIT)
        self.assert_moved_not_verified(proc)
        self.assertEqual(len(self.calls_of("lambda update-alias")), 1)
        self.assertEqual(len([c for c in self.calls() if self._is_wait_call(c, 6)]), 2)

    def test_snapstart_never_optimized_moves_no_alias(self):
        script = self.happy_script()
        script[self._wait_key(6)] = [_resp(out="Active\tPublishedVersions\tOff")]
        proc = self.run_script("release.sh", script, **self.FAST_WAIT)
        self.assertNotEqual(proc.returncode, 0)
        self.assertEqual(self.calls_of("lambda update-alias"), [])

    def test_inactive_version_moves_no_alias(self):
        script = self.happy_script()
        script[self._wait_key(6)] = [_resp(out="Inactive\tNone\tNone")]
        proc = self.run_script("release.sh", script, **self.FAST_WAIT)
        self.assertNotEqual(proc.returncode, 0)
        self.assertIn("Inactive", proc.stderr)
        self.assertEqual(self.calls_of("lambda update-alias"), [])

    def test_unknown_state_moves_no_alias(self):
        script = self.happy_script()
        script[self._wait_key(6)] = [_resp(out="Weird\tNone\tNone")]
        proc = self.run_script("release.sh", script, **self.FAST_WAIT)
        self.assertNotEqual(proc.returncode, 0)
        self.assertIn("unknown state", proc.stderr)
        self.assertEqual(self.calls_of("lambda update-alias"), [])

    def test_empty_readiness_answer_moves_no_alias(self):
        script = self.happy_script()
        script[self._wait_key(6)] = [_resp(out="")]
        proc = self.run_script("release.sh", script, **self.FAST_WAIT)
        self.assertNotEqual(proc.returncode, 0)
        self.assertEqual(self.calls_of("lambda update-alias"), [])

    def test_rollback_snapstart_off_keeps_alias(self):
        script = self.rollback_script()
        script[self._wait_key(5)] = [_resp(out="Active\tPublishedVersions\tOff")]
        proc = self.run_script("rollback.sh", script, MODE="rollback", ROLLBACK_VERSION="5", **self.FAST_WAIT)
        self.assertNotEqual(proc.returncode, 0)
        self.assertEqual(self.calls_of("lambda update-alias"), [])

    def test_rollback_target_that_is_not_active_moves_nothing(self):
        script = self.rollback_script()
        script[self._wait_key(5)] = [_resp(out="Pending\tNone\tNone")]
        proc = self.run_script("rollback.sh", script, MODE="rollback", ROLLBACK_VERSION="5", **self.FAST_WAIT)
        self.assertNotEqual(proc.returncode, 0)
        self.assertEqual(self.calls_of("lambda update-alias"), [])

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
        proc = subprocess.run(["bash", str(self.scripts / "release.sh")], env=env, capture_output=True, text=True)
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
        self.assert_moved_not_verified(proc)
        self.assertEqual(self.calls_of("s3api put-object"), [])
        self.assertIn("reused", proc.stdout)

    # ---- happy path and the order of writes

    def test_happy_path_publishes_then_moves_alias_with_revision(self):
        proc = self.run_script("release.sh", self.happy_script())
        self.assert_moved_not_verified(proc)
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
        proc = self.run_script("release.sh", script, **self.revertible(script))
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
        proc = self.run_script("release.sh", script, **self.revertible(script))
        self.assertEqual(proc.returncode, 2)
        self.assertIn("ROLLBACK FAILED", proc.stderr)
        self.assertEqual(len(self.calls_of("lambda update-alias")), 2)

    # ---- rollback-only run

    def rollback_script(self, alias_before="6\tREVB", alias_after="5\tREVC"):
        return {
            "lambda get-function-configuration q=5 query=[State,SnapStart.ApplyOn,SnapStart.OptimizationStatus]": [_resp(out="Active")],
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
        proc = self.run_script("release.sh", script, **self.revertible(script))
        self.assertEqual(proc.returncode, 2, proc.stderr)
        self.assertIn("Manual check required", proc.stderr)
        self.assertEqual(len(self.calls_of("lambda update-alias")), 1)

    def test_rollback_write_error_then_reread_at_target_and_active_is_success(self):
        script = {
            "lambda get-alias": [_resp(out="6\tREVB"), _resp(out="6\tREVB"), _resp(out="5\tREVC")],
            "lambda get-function-configuration q=5 query=[State,SnapStart.ApplyOn,SnapStart.OptimizationStatus]": [_resp(out="Active")],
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
        self.assert_moved_not_verified(proc)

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
        # finance has no public check, so a re-run is not a success either (review M2). With a check: next M2 tests.
        self.set_tips([{"out": SHA_A}])
        script = self.happy_script()
        script["lambda publish-version"] = [_resp(out="5")]
        script["lambda get-function-configuration q=5 query=CodeSha256"] = [_resp(out=self.b64)]
        script["lambda get-alias"] = [_resp(out="5\tREVA")]
        script[self._wait_key(5)] = [_resp(out="Active\tNone\tNone")]
        out = self.tmp / "gh_output"
        proc = self.run_script("release.sh", script, GITHUB_OUTPUT=str(out))
        self.assertEqual(proc.returncode, 1, proc.stderr)
        self.assertIn("ALREADY DEPLOYED", proc.stdout)
        self.assertEqual(self.calls_of("lambda update-alias"), [])
        self.assertEqual(out.read_text().strip(), "deploy_state=deployed_unverified")

    def test_release_is_refused_from_workflow_dispatch(self):
        proc = self.run_script("release.sh", {}, EVENT_NAME="workflow_dispatch")
        self.assertNotEqual(proc.returncode, 0)
        self.assertEqual(self.calls(), [])

    def test_rollback_may_come_from_workflow_dispatch(self):
        script = {
            "lambda get-function-configuration q=5 query=[State,SnapStart.ApplyOn,SnapStart.OptimizationStatus]": [_resp(out="Active")],
            "lambda get-alias": [_resp(out="6\tREVB"), _resp(out="6\tREVB"), _resp(out="5\tREVC")],
            "lambda update-alias": [_resp(out="{}")],
            "lambda get-function-configuration q=live query=State": [_resp(out="Active")],
        }
        proc = self.run_script("rollback.sh", script, MODE="rollback", ROLLBACK_VERSION="5", EVENT_NAME="workflow_dispatch")
        self.assertEqual(proc.returncode, 0, proc.stderr)

    # ---- RPL-647 review round 2: visible outcome, warnings, no ARN in errors, docs wording

    def test_release_and_rollback_use_one_shared_environment_and_a_per_product_role(self):
        # RPL-647 C안: one environment per repository (dev-lambda), role = dev-lambda-release-<product> from the account
        # variable. A per-function environment or a per-function role variable must not come back.
        import yaml
        text = (REPO / ".github/workflows/dev-lambda-release.yml").read_text()
        jobs = yaml.safe_load(text)["jobs"]
        for job in ("release", "rollback"):
            self.assertEqual(jobs[job]["environment"], "dev-lambda", job)
            role_steps = [st for st in jobs[job]["steps"] if "role-to-assume" in st.get("with", {})]
            self.assertEqual(len(role_steps), 1, job)
            self.assertEqual(
                role_steps[0]["with"]["role-to-assume"],
                "arn:aws:iam::${{ vars.DEV_AWS_ACCOUNT_ID }}:role/dev-lambda-release-${{ inputs.product }}",
                job,
            )
        self.assertNotIn("DEV_LAMBDA_RELEASER_ROLE_ARN", text)
        self.assertNotIn("dev-lambda-${{ inputs.product }}", text)

    def test_role_address_is_built_only_after_the_product_gate(self):
        # The product name reaches the role address only through the gate job (allowlist), never from a raw input elsewhere.
        import yaml
        jobs = yaml.safe_load((REPO / ".github/workflows/dev-lambda-release.yml").read_text())["jobs"]
        for job in ("release", "rollback"):
            steps = jobs[job]["steps"]
            gate_index = [i for i, st in enumerate(steps) if "gate.sh" in str(st.get("run", ""))]
            role_index = [i for i, st in enumerate(steps) if "role-to-assume" in st.get("with", {})]
            self.assertTrue(gate_index and role_index and max(gate_index) < role_index[0], job)
            self.assertEqual(jobs[job]["needs"], "gate", job)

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
            "lambda get-function-configuration q=5 query=[State,SnapStart.ApplyOn,SnapStart.OptimizationStatus]": [_resp(out="Active")],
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

    API = "abc123de"

    def no_db_change_env(self):
        """Caller repository where nothing under db/migration/ changed since the applied SHA. The live version is that SHA."""
        if not hasattr(self, "_no_db"):
            repo, shas = self.make_repo([{"src/a.txt": "a"}, {"src/b.txt": "b"}])
            self._no_db = {"REPO_DIR": repo, "TEST_SHA": shas[1], "CALLER_SHA": shas[1], "DB_APPLIED_SHA": shas[0],
                           "MIGRATION_PATH_REGEX": "^db/migration/", "DB_OR_FORMAT_CHANGE": "false"}
        return dict(self._no_db)

    def revertible(self, script):
        """Extra environment for a run whose DB state is proven unchanged, so an automatic revert is allowed."""
        env = self.no_db_change_env()
        self.set_tips([env["TEST_SHA"]])
        script["lambda get-function-configuration q=5 query=Description"] = [
            _resp(out=f"commit={env['DB_APPLIED_SHA']} package_sha256={self.sha}")]
        return env

    def product_env(self, product, caller, **extra):
        # ROUTE_API_ID and ROUTE_INTEGRATION_ID were caller inputs before the 2026-12-28 review. They stay here on purpose:
        # together with the good answer in route_script (key query=IntegrationUri) they must no longer pass the check.
        base = {
            "PRODUCT": product, "CALLER_REPOSITORY": caller,
            "ROUTE_API_ID": self.API, "ROUTE_INTEGRATION_ID": "def456gh",
        }
        env = self.no_db_change_env()
        self.set_tips([env["TEST_SHA"]])
        base.update(env)
        if product in ("devai-oauth", "devai-mcp"):
            # These products have their own real caller files in lib.sh (not the test file of setUp).
            base["CALLER_WORKFLOW_REF"] = "ranikun-labs/oh-my-ai/.github/workflows/dev-lambda-auto-deploy.yml@refs/heads/dev"
        # Saved output of the oh-my-ai builder. Only the OAuth and MCP packages come from it.
        if product in ("devai-oauth", "devai-mcp"):
            base["MANIFEST_PATH"] = self.write_manifest(self.manifest_lines(env["TEST_SHA"]))
        base.update(extra)
        return base

    def manifest_lines(self, commit):
        return [f"head_sha={commit}", "package_zip=/work/release.zip", f"package_sha256={self.sha}",
                f"package_bytes={self.zip_path.stat().st_size}"]

    def write_manifest(self, lines):
        path = self.tmp / "manifest.txt"
        path.write_text("".join(line + "\n" for line in lines))
        return str(path)

    @staticmethod
    def lambda_uri(function, qualifier=":live", account=ACCOUNT, region=REGION):
        return (f"arn:aws:apigateway:{region}:lambda:path/2015-03-31/functions/"
                f"arn:aws:lambda:{region}:{account}:function:{function}{qualifier}/invocations")

    def route_script(self, function, uris=None):
        """Domain -> one API -> one route per URI, each with its own integration. No function URL."""
        uris = uris or [self.lambda_uri(function)]
        script = {
            "apigatewayv2 get-api-mappings": [_resp(out=json.dumps({"Items": [{"ApiId": self.API, "Stage": "$default"}]}))],
            "apigatewayv2 get-routes": [_resp(out=json.dumps({"Items": [
                {"RouteKey": f"POST /r{i}", "Target": f"integrations/int{i}"} for i in range(len(uris))]}))],
            "apigatewayv2 get-integration query=IntegrationUri": [_resp(out=self.lambda_uri(function))],
            "lambda get-function-url-config": [_resp(rc=254, err="An error occurred (ResourceNotFoundException)")],
        }
        for i, uri in enumerate(uris):
            script[f"apigatewayv2 get-integration iid=int{i}"] = [_resp(out=json.dumps({"IntegrationUri": uri}))]
        return script

    def with_desc(self, script, new="6"):
        script["lambda get-function-configuration q=5 query=Description"] = [
            _resp(out=f"commit={self.no_db_change_env()['DB_APPLIED_SHA']} package_sha256={self.sha}")]
        script[f"lambda get-function-configuration q={new} query=Description"] = [
            _resp(out=f"commit={SHA_A} package_sha256={self.sha}")]
        script["lambda get-function-configuration q=live query=State"] = [_resp(out="Active")]
        return script

    def run_product(self, product, script=None, route=None, **extra):
        """Release of one of the three new products with good defaults. Returns (process, deploy_state text)."""
        function, caller = {
            "identity": ("ranikun-platform-dev-identity", self.IDENTITY_CALLER),
            "devai-oauth": ("dev-platform-oauth", self.OAUTH_CALLER),
            "devai-mcp": ("dev-platform-mcp-resource", self.OAUTH_CALLER),
        }[product]
        full = self.with_desc(self.happy_script())
        full.update(self.route_script(function))
        full.update(route or {})
        full.update(script or {})
        out = self.tmp / "gh_output"
        out.unlink(missing_ok=True)
        self.log.unlink(missing_ok=True)
        (self.tmp / "curl.log").unlink(missing_ok=True)
        (self.tmp / "curl-state").unlink(missing_ok=True)
        body = '{"error":"UNAUTHENTICATED"}' if product == "identity" else self.MCP_401
        defaults = {"FAKE_CURL_CODE": "401", "FAKE_CURL_BODY": body, "GITHUB_OUTPUT": str(out)}
        if product == "devai-oauth" and not any(k.startswith("FAKE_CURL") for k in extra):
            defaults["FAKE_CURL_SEQ"] = json.dumps(self.OAUTH_GOOD)
        defaults.update(extra)
        proc = self.run_script("release.sh", full, **self.product_env(product, caller, **defaults))
        return proc, (out.read_text().strip() if out.exists() else "")

    def curl_calls(self):
        log = self.tmp / "curl.log"
        return log.read_text().splitlines() if log.exists() else []

    def assert_refused_before_any_write(self, proc, message):
        self.assertEqual(proc.returncode, 1, proc.stdout + proc.stderr)
        self.assertIn(message, proc.stderr)
        self.assertEqual(self.calls_of("s3api put-object"), [])
        self.assertEqual(self.calls_of("lambda update-function-code"), [])
        self.assertEqual(self.calls_of("lambda update-alias"), [])

    ALIAS_BACK_TO_5 = [
        _resp(out="5\tREVA"), _resp(out="5\tREVA"), _resp(out="6\tREVB"), _resp(out="6\tREVB"),
        _resp(out="6\tREVB"), _resp(out="5\tREVC"), _resp(out="5\tREVC"),
    ]

    def test_oauth_without_alias_refuses_before_any_write(self):
        script = self.with_desc(self.happy_script())
        script["lambda get-alias"] = [_resp(rc=255, err="ResourceNotFoundException: alias not found")]
        proc = self.run_script("release.sh", script, **self.product_env("devai-oauth", self.OAUTH_CALLER))
        self.assertEqual(proc.returncode, 1, proc.stdout + proc.stderr)
        self.assertIn("alias live is missing", proc.stderr)
        self.assertEqual(self.calls_of("s3api put-object"), [])
        self.assertEqual(self.calls_of("lambda update-function-code"), [])

    # ---- M1: the route check starts from the fixed public domain and covers every route

    def test_route_on_latest_refuses_before_code_update(self):
        proc, state = self.run_product("devai-mcp", route=self.route_script(
            "dev-platform-mcp-resource", [self.lambda_uri("dev-platform-mcp-resource", "")]))
        self.assert_refused_before_any_write(proc, "does not call alias live")
        self.assertEqual(state, "")

    def test_route_inputs_missing_refuses_before_any_write(self):
        # The caller has no route input any more: only the fixed domain counts, and a domain without an API is refused.
        proc, _ = self.run_product("devai-oauth", {"apigatewayv2 get-api-mappings": [_resp(out='{"Items": []}')]},
                                   ROUTE_API_ID="", ROUTE_INTEGRATION_ID="")
        self.assert_refused_before_any_write(proc, "no API is mapped to oauth.devai.ranikunlabs.com")
        text = (REPO / ".github/workflows/dev-lambda-release.yml").read_text()
        self.assertNotIn("route_api_id", text)
        self.assertNotIn("route_integration_id", text)

    def test_route_domain_is_fixed_per_product(self):
        for product, domain in (("identity", "api"), ("devai-mcp", "mcp"), ("devai-oauth", "oauth")):
            with self.subTest(product=product):
                proc, state = self.run_product(product)
                self.assertEqual(proc.returncode, 0, proc.stdout + proc.stderr)
                self.assertEqual(state, "deploy_state=deployed")
                for call in self.calls_of("apigatewayv2 get-api-mappings"):
                    self.assertIn(f"--domain-name {domain}.devai.ranikunlabs.com ", call)

    def test_route_must_match_account_region_function_and_alias_exactly(self):
        fn = "dev-platform-mcp-resource"
        cases = {
            "other account": self.lambda_uri(fn, account="444455556666"),
            "other region": self.lambda_uri(fn, region="us-east-1"),
            "other alias": self.lambda_uri(fn, ":document-hub"),
            "version number": self.lambda_uri(fn, ":5"),
            "explicit $LATEST": self.lambda_uri(fn, ":$LATEST"),
            "bare function ARN": f"arn:aws:lambda:{REGION}:{ACCOUNT}:function:{fn}",
        }
        for name, uri in cases.items():
            with self.subTest(case=name):
                proc, _ = self.run_product("devai-mcp", route=self.route_script(fn, [uri]))
                self.assert_refused_before_any_write(proc, "does not call alias live")

    def test_one_latest_route_among_many_refuses(self):
        fn = "ranikun-platform-dev-identity"
        proc, _ = self.run_product("identity", route=self.route_script(
            fn, [self.lambda_uri(fn), self.lambda_uri(fn), self.lambda_uri(fn, "")]))
        self.assert_refused_before_any_write(proc, "does not call alias live")

    def test_latest_route_on_a_later_page_refuses(self):
        fn = "ranikun-platform-dev-identity"
        route = self.route_script(fn, [self.lambda_uri(fn), self.lambda_uri(fn, "")])
        page = lambda i, **more: _resp(out=json.dumps({"Items": [{"Target": f"integrations/int{i}"}], **more}))  # noqa: E731
        route["apigatewayv2 get-routes"] = [page(0, NextToken="T2")]
        route["apigatewayv2 get-routes tok=T2"] = [page(1)]
        proc, _ = self.run_product("identity", route=route)
        self.assert_refused_before_any_write(proc, "does not call alias live")

    def test_second_api_mapping_on_a_later_page_is_checked(self):
        fn = "dev-platform-mcp-resource"
        route = self.route_script(fn, [self.lambda_uri(fn), self.lambda_uri(fn, "")])
        route["apigatewayv2 get-api-mappings"] = [_resp(out='{"Items": [{"ApiId": "abc123de"}], "NextToken": "T2"}')]
        route["apigatewayv2 get-api-mappings tok=T2"] = [_resp(out='{"Items": [{"ApiId": "other999"}]}')]
        route["apigatewayv2 get-routes api=abc123de"] = [_resp(out='{"Items": [{"Target": "integrations/int0"}]}')]
        route["apigatewayv2 get-routes api=other999"] = [_resp(out='{"Items": [{"Target": "integrations/int1"}]}')]
        proc, _ = self.run_product("devai-mcp", route=route)
        self.assert_refused_before_any_write(proc, "does not call alias live")

    def test_route_list_that_never_ends_refuses(self):
        proc, _ = self.run_product("devai-mcp", {"apigatewayv2 get-routes": [
            _resp(out='{"Items": [{"Target": "integrations/int0"}], "NextToken": "SAME"}')]})
        self.assert_refused_before_any_write(proc, "does not end")

    def test_no_route_to_this_function_refuses(self):
        route = self.route_script("dev-platform-mcp-resource", [
            "https://gateway.example.invalid/api/{proxy}", self.lambda_uri("dev-platform-mcp-resource-2")])
        proc, _ = self.run_product("devai-mcp", route=route)
        self.assert_refused_before_any_write(proc, "calls alias live of dev-platform-mcp-resource")

    def test_other_integrations_on_the_same_api_are_allowed(self):
        fn = "ranikun-platform-dev-identity"
        proc, state = self.run_product("identity", route=self.route_script(fn, [
            self.lambda_uri("dev-platform-document-hub", ":web"), "https://gateway.example.invalid/api/v1/auth/{proxy}",
            self.lambda_uri(fn)]))
        self.assertEqual(proc.returncode, 0, proc.stdout + proc.stderr)
        self.assertEqual(state, "deploy_state=deployed")

    def test_integration_with_an_unknown_target_refuses(self):
        for body in ('{"IntegrationType": "AWS_PROXY"}', '{"IntegrationUri": "arn:aws:lambda:${stageVariables.fn}"}', ""):
            with self.subTest(body=body):
                proc, _ = self.run_product("devai-mcp", {"apigatewayv2 get-integration iid=int0": [_resp(out=body)]})
                self.assert_refused_before_any_write(proc, "cannot be determined")

    def test_function_url_refuses(self):
        proc, _ = self.run_product("devai-mcp", {"lambda get-function-url-config": [_resp(out='{"FunctionUrl": "x"}')]})
        self.assert_refused_before_any_write(proc, "has a function URL without a qualifier")

    def test_route_read_failures_refuse(self):
        denied = [_resp(rc=254, err="AccessDeniedException")]
        for key in ("apigatewayv2 get-api-mappings", "apigatewayv2 get-routes", "apigatewayv2 get-integration iid=int0",
                    "lambda get-function-url-config"):
            with self.subTest(read=key):
                proc, state = self.run_product("devai-mcp", {key: denied})
                self.assert_refused_before_any_write(proc, "fail closed")
                self.assertEqual(state, "")

    def test_missing_account_id_refuses(self):
        proc, _ = self.run_product("devai-mcp", DEV_AWS_ACCOUNT_ID="")
        self.assert_refused_before_any_write(proc, "DEV_AWS_ACCOUNT_ID is missing")

    def test_route_changed_before_the_code_update_refuses(self):
        fn = "dev-platform-mcp-resource"
        proc, state = self.run_product("devai-mcp", {"apigatewayv2 get-integration iid=int0": [
            _resp(out=json.dumps({"IntegrationUri": self.lambda_uri(fn)})),
            _resp(out=json.dumps({"IntegrationUri": self.lambda_uri(fn, "")}))]})
        self.assertEqual(proc.returncode, 1, proc.stdout + proc.stderr)
        self.assertIn("does not call alias live", proc.stderr)
        self.assertEqual(len(self.calls_of("s3api put-object")), 1)
        self.assertEqual(self.calls_of("lambda update-function-code"), [])
        self.assertEqual(state, "")  # only the zip was uploaded; the function and the alias are untouched
        self.assertIn("Only the package was uploaded", proc.stdout)

    def test_identity_moves_only_alias_live(self):
        proc, _ = self.run_product("identity")
        self.assertEqual(proc.returncode, 0, proc.stdout + proc.stderr)
        updates = self.calls_of("lambda update-alias")
        self.assertEqual(len(updates), 1)
        self.assertIn("--name live", updates[0])
        self.assertNotIn("document-hub", " ".join(self.calls()))

    # ---- m2: configuration

    def test_latest_config_differs_from_live_refuses_before_write(self):
        proc, _ = self.run_product("devai-mcp", {"lambda get-function-configuration q=5": [_resp(out=self.CFG_DIFF)]})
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

    def test_each_added_config_field_is_compared(self):
        extra = {
            "role": {"Role": "r2"}, "arch": {"Architectures": ["arm64"]}, "layers": {"Layers": [{"Arn": "l2"}]},
            "vpc": {"VpcConfig": {"SubnetIds": ["s2"], "SecurityGroupIds": []}}, "ephemeral": {"EphemeralStorage": {"Size": 1024}},
            "kms": {"KMSKeyArn": "k2"}, "tracing": {"TracingConfig": {"Mode": "Active"}},
            "snapstart": {"SnapStart": {"ApplyOn": "PublishedVersions"}}, "logging": {"LoggingConfig": {"LogFormat": "JSON"}},
            "deadletter": {"DeadLetterConfig": {"TargetArn": "d2"}},
            "filesystems": {"FileSystemConfigs": [{"Arn": "f2", "LocalMountPath": "/mnt/x"}]},
        }
        for field, change in extra.items():
            with self.subTest(field=field):
                script = self.happy_script()
                script["lambda get-function-configuration q=5"] = [_resp(out=json.dumps({**json.loads(CFG_JSON), **change}))]
                self.log.unlink(missing_ok=True)
                proc = self.run_script("release.sh", script)
                self.assert_refused_before_any_write(proc, f"in: {field}\n")

    def test_environment_error_or_empty_configuration_refuses(self):
        broken = json.dumps({"MemorySize": 256, "Environment": {"Error": {"ErrorCode": "AccessDenied", "Message": "kms-detail"}}})
        for body, message in ((broken, "environment error"), ("", "cannot parse the configuration")):
            with self.subTest(message=message):
                script = self.happy_script()
                script["lambda get-function-configuration"] = [_resp(out=body)]
                proc = self.run_script("release.sh", script)
                self.assert_refused_before_any_write(proc, message)
                self.assertNotIn("kms-detail", proc.stdout + proc.stderr)

    def config_change_script(self):
        # Terraform changed $LATEST; the live version still has the old settings. The new version copies $LATEST.
        return {"lambda get-function-configuration": [_resp(out=self.CFG_DIFF)],
                "lambda get-function-configuration q=5": [_resp(out=CFG_JSON)]}

    def test_config_difference_needs_the_explicit_release_confirmation(self):
        for value in (None, "false"):
            with self.subTest(value=value):
                extra = {} if value is None else {"RELEASE_CONFIRM_CONFIG_DIFF": value}
                proc, _ = self.run_product("devai-mcp", self.config_change_script(), **extra)
                self.assert_refused_before_any_write(proc, "differs from live version 5")
        proc, state = self.run_product("devai-mcp", self.config_change_script(), RELEASE_CONFIRM_CONFIG_DIFF="true")
        self.assertEqual(proc.returncode, 0, proc.stdout + proc.stderr)
        self.assertIn("release_confirm_config_diff=true was given", proc.stderr)
        self.assertEqual(state, "deploy_state=deployed")
        proc, _ = self.run_product("devai-mcp", self.config_change_script(), RELEASE_CONFIRM_CONFIG_DIFF="yes")
        self.assert_refused_before_any_write(proc, "release_confirm_config_diff must be true or false")

    def test_confirmed_difference_does_not_cover_a_later_change(self):
        script = self.config_change_script()
        script["lambda get-function-configuration q=6"] = [_resp(out=json.dumps({**json.loads(CFG_JSON), "Timeout": 99}))]
        proc, state = self.run_product("devai-mcp", script, RELEASE_CONFIRM_CONFIG_DIFF="true")
        self.assertEqual(proc.returncode, 1, proc.stdout + proc.stderr)
        self.assertIn("changed during the release", proc.stderr)
        self.assertEqual(self.calls_of("lambda update-alias"), [])
        self.assertEqual(state, "deploy_state=failed_manual_required")

    def test_config_difference_log_has_names_only_no_value_and_no_hash(self):
        import re
        secret = "SECRET-VALUE-DO-NOT-PRINT-9142"
        script = self.config_change_script()
        script["lambda get-function-configuration"] = [_resp(out=json.dumps({
            **json.loads(CFG_JSON), "Role": f"arn:{secret}", "Environment": {"Variables": {"API_KEY": secret}}}))]
        for confirm in ("false", "true"):
            with self.subTest(confirm=confirm):
                proc, _ = self.run_product("devai-mcp", script, RELEASE_CONFIRM_CONFIG_DIFF=confirm)
                text = proc.stdout + proc.stderr
                self.assertIn("in: values", text)
                self.assertIn("in: role", text)
                self.assertNotIn(secret, text)
                self.assertNotIn("API_KEY", text)
                known = {self.sha, SHA_A, self.no_db_change_env()["TEST_SHA"], self.no_db_change_env()["DB_APPLIED_SHA"]}
                self.assertEqual(set(re.findall(r"[0-9a-f]{12,}", text)) - known, set())

    def test_publish_description_carries_commit_and_package_digest(self):
        proc = self.run_script("release.sh", self.with_desc(self.happy_script()))
        self.assert_moved_not_verified(proc)
        publish = self.calls_of("lambda publish-version")[0]
        self.assertIn(f"--description commit={SHA_A} package_sha256={self.sha}", publish)
        self.assertIn("live summary: live -> version 6", proc.stdout)
        self.assertIn(f"description: commit={SHA_A} package_sha256={self.sha}", proc.stdout)

    # ---- M2: public checks

    def assert_moved_not_verified(self, proc):
        """finance, carelog and document-hub have no public check: the alias moves, but the run is not a success."""
        self.assertEqual(proc.returncode, 1, proc.stdout + proc.stderr)
        self.assertIn("NOT VERIFIED: alias live -> 6 (previous 5)", proc.stderr)
        self.assertNotIn("RELEASED", proc.stdout)
        self.assertEqual(len(self.calls_of("lambda update-alias")), 1)

    def test_no_public_check_is_unverified_and_a_failure(self):
        for product, caller in (("finance", "ranikun-labs/finance-harness-be"), ("carelog", "ranikun-labs/carelog-be")):
            with self.subTest(product=product):
                out = self.tmp / f"gh_output_{product}"
                self.log.unlink(missing_ok=True)
                proc = self.run_script("release.sh", self.happy_script(), PRODUCT=product, CALLER_REPOSITORY=caller,
                                       GITHUB_OUTPUT=str(out))
                self.assert_moved_not_verified(proc)
                self.assertEqual(out.read_text().strip(), "deploy_state=deployed_unverified")
                self.assertNotIn("nothing was deployed", proc.stdout)

    def test_identity_public_check_sends_the_agreed_request_and_passes_on_401(self):
        proc, state = self.run_product("identity")
        self.assertEqual(proc.returncode, 0, proc.stdout + proc.stderr)
        self.assertEqual(state, "deploy_state=deployed")
        calls = self.curl_calls()
        self.assertEqual(len(calls), 1)
        self.assertIn("-X POST", calls[0])
        self.assertIn("Origin: https://devai.ranikunlabs.com", calls[0])
        self.assertIn("--data {} https://api.devai.ranikunlabs.com/api/v1/auth/dev-ai/consent/token", calls[0])
        self.assertNotIn("ookie", calls[0])
        self.assertNotIn("Authorization", calls[0])

    def test_identity_wrong_answer_reverts(self):
        answers = {"body": ("401", ""), "gateway body": ("401", '{"message":"Unauthorized"}'),
                   "code": ("200", '{"error":"UNAUTHENTICATED"}'), "server error": ("500", "")}
        for name, (code, body) in answers.items():
            with self.subTest(answer=name):
                proc, state = self.run_product("identity", {"lambda get-alias": self.ALIAS_BACK_TO_5},
                                               FAKE_CURL_CODE=code, FAKE_CURL_BODY=body)
                self.assertEqual(proc.returncode, 1, proc.stdout + proc.stderr)
                self.assertEqual(state, "deploy_state=reverted")
                self.assertEqual(len(self.curl_calls()), 1)
                self.assertIn("--function-version 5", self.calls_of("lambda update-alias")[1])

    def test_identity_timeout_is_retried_twice_then_unverified(self):
        proc, state = self.run_product("identity", FAKE_CURL_SEQ=json.dumps([{"code": "000", "rc": 28}]))
        self.assertEqual(proc.returncode, 1, proc.stdout + proc.stderr)
        self.assertEqual(state, "deploy_state=deployed_unverified")
        self.assertEqual(len(self.curl_calls()), 3)
        self.assertEqual(len(self.calls_of("lambda update-alias")), 1)
        self.assertNotIn("RELEASED", proc.stdout)

    def test_transient_answers_are_retried_and_can_pass(self):
        good = {"code": "401", "body": '{"error":"UNAUTHENTICATED"}'}
        proc, state = self.run_product("identity", FAKE_CURL_SEQ=json.dumps([{"code": "503"}, {"code": "000", "rc": 7}, good]))
        self.assertEqual(proc.returncode, 0, proc.stdout + proc.stderr)
        self.assertEqual(state, "deploy_state=deployed")
        proc, state = self.run_product("identity", {"lambda get-alias": self.ALIAS_BACK_TO_5},
                                       FAKE_CURL_SEQ=json.dumps([{"code": "503"}] * 3 + [good]))
        self.assertEqual(state, "deploy_state=reverted")
        self.assertEqual(len(self.curl_calls()), 3)

    def test_rate_limited_to_the_end_is_unverified_and_not_reverted(self):
        for name, seq in {"429": [{"code": "429"}],
                          "no answer then 429": [{"code": "000", "rc": 28}, {"code": "429"}]}.items():
            with self.subTest(case=name):
                proc, state = self.run_product("identity", FAKE_CURL_SEQ=json.dumps(seq))
                self.assertEqual(proc.returncode, 1, proc.stdout + proc.stderr)
                self.assertEqual(state, "deploy_state=deployed_unverified")
                self.assertEqual(len(self.curl_calls()), 3)
                self.assertEqual(len(self.calls_of("lambda update-alias")), 1)
                self.assertIn("rate limited", proc.stdout)
        with self.subTest(case="first check passed, second 429"):
            ok = {"code": "401", "body": self.MCP_401}
            _, state = self.run_product("devai-mcp", FAKE_CURL_SEQ=json.dumps([ok, {"code": "429"}]))
            self.assertEqual(state, "deploy_state=deployed_unverified")

    def test_an_error_mixed_with_429_still_reverts(self):
        cases = {  # product, answers in order
            "503 then 429 in one check": ("identity", [{"code": "503"}, {"code": "429"}]),
            "429 then 503 in one check": ("identity", [{"code": "429"}, {"code": "503"}]),
            "429 then 500 in one check": ("identity", [{"code": "429"}, {"code": "500"}]),
            "first check 500, second 429": ("devai-mcp", [{"code": "500"}, {"code": "429"}]),
            "first check 429, second 200": ("devai-mcp", [{"code": "429"}] * 3 + [{"code": "200"}]),
        }
        for name, (product, seq) in cases.items():
            with self.subTest(case=name):
                proc, state = self.run_product(product, {"lambda get-alias": self.ALIAS_BACK_TO_5},
                                               FAKE_CURL_SEQ=json.dumps(seq))
                self.assertEqual(state, "deploy_state=reverted", proc.stdout + proc.stderr)

    # oh-my-ai server/oauth: AS metadata, then the refusal of a disconnect start without parameters.
    OAUTH_GOOD = [{"code": "200", "body": '{"issuer":"x"}'}, {"code": "400", "body": '{"error":"invalid_request"}'}]

    def test_oauth_check_expects_the_refusal_of_a_disconnect_start_without_parameters(self):
        proc, state = self.run_product("devai-oauth")
        self.assertEqual(state, "deploy_state=deployed", proc.stdout + proc.stderr)
        start = self.curl_calls()[-1]
        self.assertTrue(start.endswith(" https://oauth.devai.ranikunlabs.com/disconnect/start"), start)
        self.assertIn("-X GET", start)
        for absent in ("Origin", "Authorization", "--data", "?", " -L"):
            self.assertNotIn(absent, start)

    def test_oauth_wrong_answer_to_the_disconnect_start_reverts_without_logging_the_body(self):
        cases = {"feature off": {"code": "503", "body": '{"error":"DisconnectUnavailable","d":"BODYMARK"}'},
                 "started": {"code": "303", "body": "BODYMARK"},
                 "other 400": {"code": "400", "body": '{"error":"other","d":"BODYMARK"}'},
                 "origin": {"code": "403", "body": '{"error":"origin_not_allowed","d":"BODYMARK"}'}}
        for name, answer in cases.items():
            with self.subTest(case=name):
                proc, state = self.run_product("devai-oauth", {"lambda get-alias": self.ALIAS_BACK_TO_5},
                                               FAKE_CURL_SEQ=json.dumps([self.OAUTH_GOOD[0], answer]))
                self.assertEqual(state, "deploy_state=reverted", proc.stdout + proc.stderr)
                self.assertNotIn("BODYMARK", proc.stdout + proc.stderr)

    def test_public_check_failure_reverts_to_previous_version(self):
        proc, _ = self.run_product("devai-mcp", {"lambda get-alias": self.ALIAS_BACK_TO_5}, FAKE_CURL_CODE="200")
        self.assertEqual(proc.returncode, 1, proc.stdout + proc.stderr)
        self.assertIn("release reverted", proc.stderr)
        updates = self.calls_of("lambda update-alias")
        self.assertEqual(len(updates), 2)
        self.assertIn("--function-version 5", updates[1])
        self.assertIn("https://mcp.devai.ranikunlabs.com/mcp", self.curl_calls()[0])

    MCP_401 = '{"jsonrpc":"2.0","error":{"code":-32001,"message":"x"},"id":null}'  # oh-my-ai server/src/lambda.mjs rpcError

    def test_mcp_check_sends_no_token_then_a_fake_token(self):
        proc, state = self.run_product("devai-mcp")
        self.assertEqual(state, "deploy_state=deployed", proc.stdout + proc.stderr)
        first, second = self.curl_calls()
        self.assertNotIn("Authorization", first)
        self.assertIn("Authorization: Bearer fake-token-for-release-check", second)
        self.assertIn("do not prove that a login succeeds or that a revoked token is refused", proc.stdout)

    def test_mcp_wrong_answer_to_the_fake_token_or_a_gateway_401_reverts(self):
        good = {"code": "401", "body": self.MCP_401}
        cases = {"fake token accepted": [good, {"code": "200", "body": "{}"}],
                 "store unreadable": [good] + [{"code": "503", "body": '{"error":"StorageUnavailable"}'}] * 3,
                 "gateway 401": [{"code": "401", "body": '{"message":"Unauthorized"}'}]}
        for name, seq in cases.items():
            with self.subTest(case=name):
                proc, state = self.run_product("devai-mcp", {"lambda get-alias": self.ALIAS_BACK_TO_5},
                                               FAKE_CURL_SEQ=json.dumps(seq))
                self.assertEqual(state, "deploy_state=reverted", proc.stdout + proc.stderr)

    # ---- builder manifest (oh-my-ai scripts/deploy/build-lambda-zip.sh): the zip alone does not prove a finished build

    def test_builder_manifest_is_required_and_must_match(self):
        commit = self.no_db_change_env()["TEST_SHA"]
        good = self.manifest_lines(commit)
        cases = {
            "empty (builder failed)": ([], "head_sha must appear exactly once"),
            "cut short": (good[:3], "package_bytes must appear exactly once"),
            "two builds": (good + good, "head_sha must appear exactly once"),
            "other commit": ([f"head_sha={'c' * 40}"] + good[1:], "head_sha is not test_sha"),
            "other digest": (good[:2] + [f"package_sha256={'d' * 64}", good[3]], "package_sha256 is not the digest"),
            "other size": (good[:3] + ["package_bytes=1"], "package_bytes is not the size"),
        }
        for product in ("devai-oauth", "devai-mcp"):
            for name, (lines, message) in cases.items():
                with self.subTest(product=product, case=name):
                    path = self.tmp / "case-manifest.txt"
                    path.write_text("".join(line + "\n" for line in lines))
                    proc, state = self.run_product(product, MANIFEST_PATH=str(path))
                    self.assertEqual(proc.returncode, 1, proc.stdout + proc.stderr)
                    self.assertIn(message, proc.stderr)
                    self.assertEqual((self.calls(), state), ([], ""))
            with self.subTest(product=product, case="missing"):
                proc, state = self.run_product(product, MANIFEST_PATH="")
                self.assertEqual(proc.returncode, 1, proc.stdout + proc.stderr)
                self.assertIn("builder manifest is missing", proc.stderr)
                self.assertEqual((self.calls(), state), ([], ""))

    def test_public_check_passes_on_401(self):
        proc, _ = self.run_product("devai-mcp")
        self.assertEqual(proc.returncode, 0, proc.stdout + proc.stderr)
        self.assertIn("public check: passed", proc.stdout)

    def test_same_version_rerun_needs_a_passed_public_check(self):
        same = {
            "lambda publish-version": [_resp(out="5")],
            "lambda get-function-configuration q=5 query=CodeSha256": [_resp(out=self.b64)],
            "lambda get-alias": [_resp(out="5\tREVA")],
            "lambda get-function-configuration q=5 query=[State,SnapStart.ApplyOn,SnapStart.OptimizationStatus]": [_resp(out="Active\tNone\tNone")],
        }
        for code, rc, expected in (("401", 0, "already_deployed"), ("200", 2, "failed_manual_required"),
                                   ("000", 1, "deployed_unverified")):
            with self.subTest(code=code):
                proc, state = self.run_product("devai-mcp", same, FAKE_CURL_CODE=code)
                self.assertEqual(proc.returncode, rc, proc.stdout + proc.stderr)
                self.assertIn("ALREADY DEPLOYED", proc.stdout)
                self.assertEqual(state, f"deploy_state={expected}")
                self.assertEqual(self.calls_of("lambda update-alias"), [])

    # ---- M3: no automatic revert unless a DB change is ruled out

    def assert_held(self, proc, state):
        self.assertEqual(proc.returncode, 2, proc.stdout + proc.stderr)
        self.assertIn("NO AUTOMATIC REVERT", proc.stderr)
        self.assertEqual(len(self.calls_of("lambda update-alias")), 1)
        self.assertEqual(state, "deploy_state=failed_manual_required")

    def test_db_change_failure_is_not_reverted_automatically(self):
        proc, state = self.run_product("devai-mcp", {"lambda get-alias": self.ALIAS_BACK_TO_5},
                                       FAKE_CURL_CODE="200", DB_OR_FORMAT_CHANGE="true")
        self.assert_held(proc, state)

    def test_migration_since_the_live_commit_holds_the_revert(self):
        # The migration is already applied (the DB gate passes), but the live version is older than it.
        repo, shas = self.make_repo([{"src/a.txt": "a"}, {"db/migration/V2.sql": "alter"}, {"src/b.txt": "b"}])
        self._no_db = {"REPO_DIR": repo, "TEST_SHA": shas[2], "CALLER_SHA": shas[2], "DB_APPLIED_SHA": shas[1],
                       "MIGRATION_PATH_REGEX": "^db/migration/", "DB_OR_FORMAT_CHANGE": "false"}
        proc, state = self.run_product("devai-mcp", {
            "lambda get-alias": self.ALIAS_BACK_TO_5,
            "lambda get-function-configuration q=5 query=Description": [_resp(out=f"commit={shas[0]}")],
        }, FAKE_CURL_CODE="200")
        self.assert_held(proc, state)

    def test_unknown_live_commit_holds_the_revert(self):
        proc, state = self.run_product("devai-mcp", {
            "lambda get-alias": self.ALIAS_BACK_TO_5,
            "lambda get-function-configuration q=5 query=Description": [_resp(out="")],
        }, FAKE_CURL_CODE="200")
        self.assert_held(proc, state)

    def test_empty_migration_regex_holds_the_revert_for_a_product_with_a_database(self):
        script = self.with_desc(self.happy_script())
        script["lambda get-function-configuration q=live query=[State,CodeSha256]"] = [_resp(out="Active\tWRONG")]
        script["lambda get-alias"] = [_resp(out="5\tREVA"), _resp(out="5\tREVA"), _resp(out="6\tREVB"), _resp(out="6\tREVB"),
                                      _resp(out="5\tREVC")]
        out = self.tmp / "gh_output"
        proc = self.run_script("release.sh", script, GITHUB_OUTPUT=str(out))
        self.assert_held(proc, out.read_text().strip())

    def test_new_products_refuse_empty_db_inputs(self):
        for product in ("identity", "devai-oauth", "devai-mcp"):
            for name, message in (("MIGRATION_PATH_REGEX", "migration_path_regex must not be empty"),
                                  ("DB_OR_FORMAT_CHANGE", "db_or_format_change must be given explicitly")):
                with self.subTest(product=product, empty=name):
                    proc, state = self.run_product(product, **{name: ""})
                    self.assertEqual(proc.returncode, 1, proc.stdout + proc.stderr)
                    self.assertIn(message, proc.stderr)
                    self.assertEqual(self.calls(), [])
                    self.assertEqual(state, "")

    def test_config_difference_at_failure_blocks_automatic_revert(self):
        script = self.with_desc(self.happy_script())
        script["lambda get-function-configuration q=6"] = [_resp(out=CFG_JSON), _resp(out=self.CFG_DIFF)]
        script["lambda get-function-configuration q=live query=[State,CodeSha256]"] = [_resp(out=f"Active\tWRONG")]
        proc = self.run_script("release.sh", script, **self.revertible(script))
        self.assertEqual(proc.returncode, 2, proc.stdout + proc.stderr)
        self.assertIn("NO AUTOMATIC REVERT", proc.stderr)
        self.assertIn("the configuration of version 6 differs", proc.stderr)
        self.assertEqual(len(self.calls_of("lambda update-alias")), 1)

    # ---- m1: every stop after the first write leaves a state

    def test_every_stop_after_a_write_records_a_state(self):
        fail = [_resp(rc=255, err="error")]
        cases = {
            "code update": {"lambda update-function-code": fail},
            "wait": {"lambda wait": fail},
            "cancelled job": {"lambda wait": [{"out": "", "rc": 0, "err": "", "term": True}]},
            "digest after update": {"lambda get-function-configuration query=[LastUpdateStatus,CodeSha256,RevisionId]": [
                _resp(out="Successful\tOTHER\tREVF2")]},
            "publish": {"lambda publish-version": fail},
            "new version config read": {"lambda get-function-configuration q=6": fail},
            "alias changed": {"lambda get-alias": [_resp(out="5\tREVA"), _resp(out="4\tREVQ")]},
            "switch refused": {"lambda update-alias": fail, "lambda get-alias": [_resp(out="5\tREVA")]},
            "config read after the switch": {
                "lambda get-function-configuration q=6": [_resp(out=CFG_JSON), fail[0]],
                "lambda get-function-configuration q=live query=[State,CodeSha256]": [_resp(out="Active\tWRONG")]},
            "revert failed": {
                "lambda get-function-configuration q=live query=[State,CodeSha256]": [_resp(out="Active\tWRONG")],
                "lambda update-alias": [_resp(out="{}"), fail[0]],
                "lambda get-alias": [_resp(out="5\tREVA"), _resp(out="5\tREVA"), _resp(out="6\tREVB")]},
        }
        for name, change in cases.items():
            with self.subTest(stop=name):
                proc, state = self.run_product("devai-mcp", change)
                self.assertNotEqual(proc.returncode, 0, proc.stdout + proc.stderr)
                self.assertEqual(state, "deploy_state=failed_manual_required", proc.stderr)

    def test_stop_before_any_write_records_no_state(self):
        # The S3 object of an earlier run is reused and the second route check refuses: this run wrote nothing.
        fn = "dev-platform-mcp-resource"
        proc, state = self.run_product("devai-mcp", {
            "s3api head-object query=Metadata.sha256": [_resp(out=self.sha)],
            "apigatewayv2 get-integration iid=int0": [
                _resp(out=json.dumps({"IntegrationUri": self.lambda_uri(fn)})),
                _resp(out=json.dumps({"IntegrationUri": self.lambda_uri(fn, "")}))]})
        self.assert_refused_before_any_write(proc, "does not call alias live")
        self.assertEqual(state, "")

    def test_stop_after_the_upload_only_is_not_a_manual_state(self):
        # Only the package reached S3. The function and the alias are untouched, so no manual-check state is recorded.
        fail = [_resp(rc=255, err="error")]
        for name, change in {"s3 upload": {"s3api put-object": fail},
                             "s3 version read": {"s3api head-object query=VersionId": fail}}.items():
            with self.subTest(stop=name):
                proc, state = self.run_product("devai-mcp", change)
                self.assertNotEqual(proc.returncode, 0, proc.stdout + proc.stderr)
                self.assertEqual(state, "")
                self.assertRegex(proc.stdout, r"Only the package was uploaded.*may remain in S3 at dev-lambda/devai-mcp/",
                                 msg=f"stop={name}\nstdout:\n{proc.stdout}\nstderr:\n{proc.stderr}")
                self.assertEqual(self.calls_of("lambda update-function-code"), [])

    def test_failed_rollback_records_a_state(self):
        out = self.tmp / "gh_output"
        script = self.rollback_script(alias_after="6\tREVB")
        script["lambda update-alias"] = [_resp(rc=1, err="PreconditionFailed")]
        proc = self.run_script("rollback.sh", script, MODE="rollback", ROLLBACK_VERSION="5", GITHUB_OUTPUT=str(out))
        self.assertEqual(proc.returncode, 2, proc.stderr)
        self.assertEqual(out.read_text().strip() if out.exists() else "", "deploy_state=failed_manual_required")

    def test_manual_rollback_config_difference_needs_confirmation(self):
        script = {
            "lambda get-alias": [_resp(out="6\tREVB"), _resp(out="6\tREVB"), _resp(out="5\tREVC")],
            "lambda get-function-configuration q=5 query=[State,SnapStart.ApplyOn,SnapStart.OptimizationStatus]": [_resp(out="Active")],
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
        self.assert_moved_not_verified(proc)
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
