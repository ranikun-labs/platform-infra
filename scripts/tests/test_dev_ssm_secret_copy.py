"""Behavior tests for scripts/dev-ssm-secret-copy.sh with a fake aws binary (RPL-636).

Run: python3 -m unittest scripts/tests/test_dev_ssm_secret_copy.py
No AWS call is made. Every value is fake. The fake aws records argv and environment so the tests can prove that the
value never reaches either, and it stores what it receives on stdin so exact copies can be checked.
"""

import hashlib
import json
import os
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

REPO = Path(__file__).resolve().parents[2]
SCRIPT = REPO / "scripts" / "dev-ssm-secret-copy.sh"
ACCOUNT = "111122223333"
OLD = "ranikun/dev/shared-identity/jwt"
NEW = "/ranikun/dev/shared/jwt"
VALUE = "fake-value-Zx81"

AWS_STUB = """#!{python} -I
import json, os, sys
root = {root!r}
argv = sys.argv[1:]
with open(root + "/calls.jsonl", "a") as f:
    f.write(json.dumps({{"argv": argv, "env": dict(os.environ)}}) + "\\n")
state = json.load(open(root + "/state.json"))
op = argv[1] if argv[0] != "configure" else "configure"
def arg(name):
    return argv[argv.index(name) + 1]
def out(value):
    sys.stdout.write(json.dumps(value, indent=4) + "\\n")
if op == "configure":
    if not state.get("history"):
        sys.exit(1)
    print(state["history"])
    sys.exit(0)
fail = state.get("fail", {{}}).get(op)
if fail:
    sys.stderr.write("\\nAn error occurred (%s) when calling the Fake operation: detail %s\\n" % (fail, state["leak"]))
    sys.exit(254)
if op in state.get("silent", []):
    sys.exit(0)
if op == "get-caller-identity":
    out(state["account"])
elif op == "get-secret-value":
    assert arg("--query") == "SecretString"
    out(state["old"])
elif op == "get-parameter":
    assert "--with-decryption" in argv
    path = root + "/param.json"
    if not os.path.exists(path):
        sys.stderr.write("\\nAn error occurred (ParameterNotFound) when calling the GetParameter operation: \\n")
        sys.exit(254)
    out(json.load(open(path)))
elif op == "put-parameter":
    assert arg("--value") == "file:///dev/stdin"
    value = sys.stdin.buffer.read().decode("utf-8")
    if "--no-overwrite" in argv and os.path.exists(root + "/param.json"):
        sys.stderr.write("\\nAn error occurred (ParameterAlreadyExists) when calling the PutParameter operation: exists\\n")
        sys.exit(254)
    json.dump({{"Type": arg("--type"), "Value": state.get("store_as", value)}}, open(root + "/param.json", "w"))
    out(state.get("put_response", {{"Version": 1, "Tier": arg("--tier")}}))
else:
    sys.exit(99)
if op in state.get("late_fail", []):  # full output, then a failing exit code
    sys.exit(255)
"""


class DevSsmSecretCopyTest(unittest.TestCase):
    def setUp(self):
        self.tmp = Path(tempfile.mkdtemp(prefix="dev-ssm-copy-test-"))
        self.addCleanup(shutil.rmtree, self.tmp, True)
        (self.tmp / "bin").mkdir()
        stub = self.tmp / "bin" / "aws"
        stub.write_text(AWS_STUB.format(python=sys.executable, root=str(self.tmp)))
        stub.chmod(0o755)

    def run_tool(self, op="copy", *extra, old_value=VALUE, param=None, old=OLD, new=NEW, account=ACCOUNT,
                 confirmed=True, bash_args=(), env=None, **state):
        self.secrets = [s for s in (old_value, state.get("store_as"), (param or {}).get("Value")) if isinstance(s, str) and s]
        (self.tmp / "calls.jsonl").write_text("")
        (self.tmp / "param.json").unlink(missing_ok=True)
        if param is not None:
            (self.tmp / "param.json").write_text(json.dumps(param))
        (self.tmp / "state.json").write_text(json.dumps({"account": account, "old": old_value, "leak": VALUE, **state}))
        args = ["bash", *bash_args, str(SCRIPT), op, "--old", old, "--new", new, "--expected-account", ACCOUNT, *extra]
        if op == "copy" and confirmed:
            args.append("--readers-confirmed")
        full_env = {"PATH": f"{self.tmp / 'bin'}:{os.environ['PATH']}", "HOME": str(self.tmp), "TMPDIR": str(self.tmp), **(env or {})}
        result = subprocess.run(args, env=full_env, capture_output=True, text=True, timeout=60)
        self.calls = [json.loads(line) for line in (self.tmp / "calls.jsonl").read_text().splitlines()]
        self.assert_no_leak(result)
        return result

    def assert_no_leak(self, result):
        """Neither the value nor its hash may appear in stdout, stderr, any child argv or any child environment."""
        seen = result.stdout + result.stderr + json.dumps(self.calls, ensure_ascii=False)
        for secret in {VALUE, *self.secrets}:
            for form in (secret, json.dumps(secret)[1:-1]):
                for data in (form, form + "\n"):
                    self.assertNotIn(hashlib.sha256(data.encode()).hexdigest(), seen)
                if len(form.strip()) >= 4:
                    self.assertNotIn(form.strip(), seen)
        self.assertNotIn(ACCOUNT, result.stdout + result.stderr)

    def ops(self):
        return [c["argv"][1] for c in self.calls]

    def put_argv(self):
        return next(c["argv"] for c in self.calls if c["argv"][1] == "put-parameter")

    def stored(self):
        path = self.tmp / "param.json"
        return json.loads(path.read_text())["Value"] if path.exists() else None

    def assert_result(self, result, code, word=""):
        self.assertEqual(result.returncode, code, result.stderr)
        self.assertEqual(result.stdout.strip(), word)

    def assert_nothing_written(self):
        self.assertNotIn("put-parameter", self.ops())
        self.assertIsNone(self.stored())

    # ---- copy
    def test_copies_exact_value_and_compares(self):
        for value in (VALUE, "ends-with-newline\n", "two-newlines\n\n", "한글-비밀-🔑", "-----BEGIN X-----\nabc\n-----END X-----\n",
                      'q"uo\\te $HOME `id` %s', "  spaces  ", '{"whole":"json"}'):
            with self.subTest(value=value):
                self.assert_result(self.run_tool(old_value=value), 0, "같음")
                self.assertEqual(self.stored(), value)
        put = self.put_argv()
        self.assertEqual(put[put.index("--type") + 1], "SecureString")
        self.assertEqual(put[put.index("--tier") + 1], "Standard")
        self.assertNotIn("--key-id", put)

    def test_json_key_copies_only_that_key(self):
        secret = json.dumps({"signing.key": "only-this-한\n", "other": "not-this-one"})
        self.assert_result(self.run_tool("copy", "--json-key", "signing.key", old_value=secret), 0, "같음")
        self.assertEqual(self.stored(), "only-this-한\n")

    def test_bad_source_values_are_never_stored(self):
        keyed = {"missing": {"other": "x"}, "null": {"k": None}, "number": {"k": 7}, "object": {"k": {"a": "b"}},
                 "empty": {"k": ""}, "array": ["k"]}
        cases = {name: json.dumps(body) for name, body in keyed.items()}
        cases["not json"] = "plain-text-value"
        for name, value in cases.items():
            with self.subTest(case=name):
                self.assert_result(self.run_tool("copy", "--json-key", "k", old_value=value), 3, "확인 실패")
                self.assert_nothing_written()
        for value in ("", None):  # None: a binary secret has no SecretString
            with self.subTest(whole=value):
                self.assert_result(self.run_tool(old_value=value), 3, "확인 실패")
                self.assert_nothing_written()

    def test_unreadable_source_is_not_stored(self):
        for state in ({"fail": {"get-secret-value": "AccessDeniedException"}}, {"silent": ["get-secret-value"]}):
            self.assert_result(self.run_tool(**state), 3, "확인 실패")
            self.assert_nothing_written()

    def test_size_limit_counts_bytes(self):
        for value in ("a" * 4096, "한" * 1365 + "a"):
            self.assert_result(self.run_tool(old_value=value), 0, "같음")
        for value in ("a" * 4097, "한" * 1366):
            result = self.run_tool(old_value=value)
            self.assert_result(result, 2)
            self.assertIn(str(len(value.encode())), result.stderr)
            self.assert_nothing_written()

    def test_carriage_return_is_refused_before_write(self):
        self.assert_result(self.run_tool(old_value="line-one\r\nline-two"), 2)
        self.assert_nothing_written()

    def test_existing_parameter_is_not_overwritten(self):
        result = self.run_tool(param={"Type": "SecureString", "Value": "already-there"})
        self.assert_result(result, 4)
        self.assertIn("AWS 오류 종류: ParameterAlreadyExists", result.stderr)
        self.assertEqual(self.stored(), "already-there")

    def test_unclear_put_result_is_not_success(self):
        self.assert_result(self.run_tool(silent=["put-parameter"]), 4)
        self.assert_result(self.run_tool(fail={"put-parameter": "InternalServerError"}), 4)
        for response in ({}, {"Version": 2, "Tier": "Standard"}, {"Version": 1, "Tier": "Advanced"}, None):
            with self.subTest(response=response):
                self.assert_result(self.run_tool(put_response=response), 4)

    def test_copy_reports_mismatch_and_failed_check_after_write(self):
        self.assert_result(self.run_tool(store_as="something-else"), 1, "다름")
        self.assert_result(self.run_tool(fail={"get-parameter": "AccessDeniedException"}), 3, "확인 실패")

    def test_kms_key_is_passed_to_put(self):
        key = "alias/dev-ssm-example"
        self.assert_result(self.run_tool("copy", "--kms-key-id", key), 0, "같음")
        put = self.put_argv()
        self.assertEqual(put[put.index("--key-id") + 1], key)

    # ---- compare
    def test_compare_same_and_different(self):
        self.assert_result(self.run_tool("compare", param={"Type": "SecureString", "Value": VALUE}), 0, "같음")
        self.assertNotIn("put-parameter", self.ops())
        for other in (VALUE + "\n", VALUE + " ", "null"):
            with self.subTest(other=other):
                self.assert_result(self.run_tool("compare", param={"Type": "SecureString", "Value": other}), 1, "다름")

    def test_compare_read_failures_are_not_same(self):
        param = {"Type": "SecureString", "Value": VALUE}
        old, new = "get-secret-value", "get-parameter"
        for failing in ([old, new], [old], [new]):
            with self.subTest(fail=failing):
                result = self.run_tool("compare", param=param, fail={op: "ExpiredTokenException" for op in failing})
                self.assert_result(result, 3, "확인 실패")
                self.assertIn("AWS 오류 종류: ExpiredTokenException", result.stderr)
            with self.subTest(silent=failing):
                self.assert_result(self.run_tool("compare", param=param, silent=failing), 3, "확인 실패")

    def test_failing_exit_code_counts_even_with_full_output(self):
        # Only pipefail catches these: every later command in the pipe succeeds.
        param = {"Type": "SecureString", "Value": VALUE}
        for op in ("get-secret-value", "get-parameter"):
            with self.subTest(op=op):
                self.assert_result(self.run_tool("compare", param=param, late_fail=[op]), 3, "확인 실패")
        self.assert_result(self.run_tool(late_fail=["put-parameter"]), 4)
        self.assert_refused(self.run_tool(late_fail=["get-caller-identity"]))

    def test_compare_null_empty_and_plain_string_type(self):
        null = {"Type": "SecureString", "Value": "null"}
        self.assert_result(self.run_tool("compare", "--json-key", "k", old_value='{"other":"x"}', param=null), 3, "확인 실패")
        self.assert_result(self.run_tool("compare", old_value="", param={"Type": "SecureString", "Value": ""}), 3, "확인 실패")
        self.assert_result(self.run_tool("compare", param={"Type": "String", "Value": VALUE}), 3, "확인 실패")

    # ---- refusals before any secret is read
    def assert_refused(self, result):
        self.assert_result(result, 2)
        self.assertFalse({"get-secret-value", "get-parameter", "put-parameter"} & set(self.ops()))

    def test_wrong_or_unknown_account(self):
        for op in ("copy", "compare"):
            self.assert_refused(self.run_tool(op, account="999988887777"))
            self.assert_refused(self.run_tool(op, fail={"get-caller-identity": "ExpiredToken"}))
            self.assert_refused(self.run_tool(op, silent=["get-caller-identity"]))

    def test_names_outside_allowlist(self):
        for new in ("/ranikun/prod/shared/jwt", "/ranikun/dev/other/jwt", "ranikun/dev/shared/jwt", "/ranikun/dev/shared/",
                    "/ranikun/dev/shared", "/ranikun/dev/shared/../finance/x", "/ranikun/dev/shared/a//b", "/ranikun/dev/shared/a\n"):
            with self.subTest(new=new):
                self.assert_refused(self.run_tool(new=new))
        for old in ("ranikun/prod/jwt", "/ranikun/dev/jwt", "arn:aws:secretsmanager:ap-northeast-2:000000000000:secret:ranikun/dev/x"):
            with self.subTest(old=old):
                self.assert_refused(self.run_tool(old=old))
        for service in ("shared", "gateway", "core", "carelog", "finance"):
            self.assert_result(self.run_tool(new=f"/ranikun/dev/{service}/a.b/c-d_e"), 0, "같음")

    def test_shared_db_admin_is_refused(self):
        for old in ("ranikun/dev/shared-db-admin", "ranikun/dev/shared/db-admin", "ranikun/dev/Shared_DB_Admin"):
            for op in ("copy", "compare"):
                with self.subTest(old=old, op=op):
                    self.assert_refused(self.run_tool(op, old=old))
        for new in ("/ranikun/dev/shared/db-admin", "/ranikun/dev/finance/shared-db-admin", "/ranikun/dev/core/db/admin"):
            with self.subTest(new=new):
                self.assert_refused(self.run_tool(new=new))

    def test_readers_confirmation_is_required(self):
        self.assert_refused(self.run_tool(confirmed=False))

    def test_xtrace_and_cli_history_are_refused(self):
        self.assert_refused(self.run_tool(bash_args=("-x",)))
        self.assert_refused(self.run_tool(env={"SHELLOPTS": "xtrace"}))
        self.assert_refused(self.run_tool(history="enabled"))

    def test_value_does_not_reach_child_environment(self):
        # run_tool checks every recorded child environment through assert_no_leak.
        self.assert_result(self.run_tool(bash_args=("-a",)), 0, "같음")
        self.assert_result(self.run_tool(env={"old_json": "x", "new_json": "x"}), 0, "같음")

    def test_unknown_argument_is_not_echoed(self):
        result = self.run_tool("copy", "pasted-by-mistake")
        self.assert_refused(result)
        self.assertNotIn("pasted-by-mistake", result.stderr)

    def test_no_files_left_behind(self):
        self.run_tool()
        self.assertEqual({p.name for p in self.tmp.iterdir()}, {"bin", "calls.jsonl", "state.json", "param.json"})


if __name__ == "__main__":
    unittest.main()
