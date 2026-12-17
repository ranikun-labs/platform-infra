#!/usr/bin/env python3
"""RPL-537 sh-level check for the DevAI grant DB bootstrap container script.

Reads the script from devai-grant-db-bootstrap.tf, runs it with fake apk, wget, aws and psql first on PATH, and checks:
  * call order: PutSecretValue (AWSPENDING) -> psql bootstrap -> psql login verify -> UpdateSecretVersionStage
  * a failure at each step stops the run, prints one "FAIL step=<name>" line and skips the later steps
  * the generated grant password never appears in stdout, stderr, the call log or argv
  * the pending secret file is removed on exit

No AWS, no database. The fakes only record calls. Real aws and psql behaviour is NOT_RUN in this check.
Run: python3 environments/dev/release/platform/tests/devai-grant-bootstrap-sh-check.py
Set TMPDIR to a directory you own if the default /tmp is not suitable.
"""
import json
import os
import pathlib
import re
import subprocess
import sys
import tempfile
import textwrap

HERE = pathlib.Path(__file__).resolve().parent
TF = HERE.parent / "devai-grant-db-bootstrap.tf"

AWS_FAKE = r'''#!/usr/bin/env python3
import json, os, sys
sb = os.environ["CHECK_SB"]
args = sys.argv[1:]
with open(os.path.join(sb, "calls.log"), "a") as f:
    f.write("aws " + " ".join("file://<path>" if a.startswith("file://") else a for a in args) + "\n")
fail = os.environ.get("FAKE_FAIL", "")
if "put-secret-value" in args:
    assert args[args.index("--version-stages") + 1] == "AWSPENDING"
    data = json.load(open(args[args.index("--secret-string") + 1][len("file://"):]))
    assert set(data) == {"username", "password"}
    if fail == "put":
        sys.exit(1)
    print("vid-pending-1")
    sys.exit(0)
if "update-secret-version-stage" in args:
    assert args[args.index("--version-stage") + 1] == "AWSCURRENT"
    assert args[args.index("--move-to-version-id") + 1] == "vid-pending-1"
    if fail == "promote":
        sys.exit(1)
    sys.exit(0)
sys.exit(2)
'''

PSQL_FAKE = r'''#!/usr/bin/env python3
import os, sys
sb = os.environ["CHECK_SB"]
sql = sys.stdin.read()
pw = os.environ.get("GRANT_PW", "")
kind = "bootstrap" if "ALTER ROLE dev_ai_grant_cli" in sql else "verify"
with open(os.path.join(sb, "calls.log"), "a") as f:
    f.write("psql " + kind + " user=" + os.environ.get("PGUSER", "<admin-env>") + "\n")
with open(os.path.join(sb, "pw.txt"), "w") as f:
    f.write(pw)
if pw and (pw in sql or pw in " ".join(sys.argv)):
    sys.exit(9)
if kind == "verify" and os.environ.get("PGPASSWORD") != pw:
    sys.exit(8)
if os.environ.get("FAKE_FAIL", "") == kind:
    sys.exit(3)
sys.exit(0)
'''

WGET_FAKE = '''#!/bin/sh
out=""
while [ $# -gt 0 ]; do
  case "$1" in
    -O) out="$2"; shift 2 ;;
    *) shift ;;
  esac
done
echo "fake-ca" > "$out"
exit 0
'''

APK_FAKE = "#!/bin/sh\nexit 0\n"


def extract_script():
    src = TF.read_text(encoding="utf-8")
    m = re.search(r"devai_grant_bootstrap_script = <<-SH\n(.*?)\n  SH\n", src, re.S)
    if not m:
        raise SystemExit("bootstrap script heredoc not found in " + str(TF))
    return textwrap.dedent(m.group(1)) + "\n"


def run_case(name, fake_fail, script_text, base_dir):
    sb = tempfile.mkdtemp(prefix=name + "-", dir=base_dir)
    bindir = os.path.join(sb, "bin")
    os.mkdir(bindir)
    for cmd, body in [("aws", AWS_FAKE), ("psql", PSQL_FAKE), ("wget", WGET_FAKE), ("apk", APK_FAKE)]:
        path = os.path.join(bindir, cmd)
        with open(path, "w", encoding="utf-8") as f:
            f.write(body)
        os.chmod(path, 0o755)
    # Point the script's /tmp paths into this case's sandbox (the script is otherwise unchanged).
    script = script_text.replace("/tmp/", sb + "/")
    script_path = os.path.join(sb, "script.sh")
    with open(script_path, "w", encoding="utf-8") as f:
        f.write(script)
    env = {
        "PATH": bindir + os.pathsep + os.environ.get("PATH", "/usr/bin:/bin"),
        "CHECK_SB": sb,
        "FAKE_FAIL": fake_fail,
        "RDS_CA_URL": "https://truststore.example.invalid/ca.pem",
        "GRANT_SECRET_ARN": "arn:aws:secretsmanager:us-east-1:123456789012:secret:ranikun/dev/devai-grant/db-cli-AbCdEf",
        "TARGET_DB": "app",
        "PGHOST": "db.example.invalid",
        "PGPORT": "5432",
        "PGDATABASE": "app",
        "PGSSLMODE": "verify-full",
        "PGUSER": "admin-from-ecs",
        "PGPASSWORD": "admin-from-ecs-secret",
        "HOME": sb,
    }
    proc = subprocess.run(["sh", script_path], env=env, capture_output=True, text=True, cwd=sb)
    calls = []
    log = os.path.join(sb, "calls.log")
    if os.path.exists(log):
        calls = [line.strip() for line in open(log, encoding="utf-8") if line.strip()]
    pw = open(os.path.join(sb, "pw.txt"), encoding="utf-8").read() if os.path.exists(os.path.join(sb, "pw.txt")) else ""
    return {"sb": sb, "rc": proc.returncode, "out": proc.stdout + proc.stderr, "stderr": proc.stderr,
            "calls": calls, "pw": pw}


def short_calls(calls):
    out = []
    for c in calls:
        if "put-secret-value" in c:
            out.append("aws put")
        elif "update-secret-version-stage" in c:
            out.append("aws update")
        elif c.startswith("psql bootstrap"):
            out.append("psql bootstrap")
        elif c.startswith("psql verify"):
            out.append("psql verify")
        else:
            out.append(c)
    return out


def check(label, cond, failures):
    print(("PASS " if cond else "FAIL ") + label)
    if not cond:
        failures.append(label)


def main():
    base = os.environ.get("TMPDIR") or None
    script = extract_script()
    failures = []

    # 1. Happy path: exact order and no leaks.
    r = run_case("happy", "", script, base)
    check("happy: exit 0", r["rc"] == 0, failures)
    check("happy: AWSPENDING put is the first call", "--version-stages AWSPENDING" in r["calls"][0], failures)
    check("happy: exact call order " + str(["aws put", "psql bootstrap", "psql verify", "aws update"]),
          short_calls(r["calls"]) == ["aws put", "psql bootstrap", "psql verify", "aws update"], failures)
    check("happy: pending secret file removed on exit", not os.path.exists(os.path.join(r["sb"], "grant-secret.json")), failures)
    check("happy: password value not in output or call log", bool(r["pw"]) and r["pw"] not in r["out"] and r["pw"] not in "\n".join(r["calls"]), failures)

    # 2. Failure at each step: named FAIL step, later steps skipped.
    cases = [
        ("put", "FAIL step=put-pending-secret", ["aws put"], "no psql call after a failed AWSPENDING write"),
        ("bootstrap", "FAIL step=db-alter-grant-and-catalog-facts", ["aws put", "psql bootstrap"], "no login verify and no promote after a rolled-back bootstrap"),
        ("verify", "FAIL step=verify-login-as-dev_ai_grant_cli", ["aws put", "psql bootstrap", "psql verify"], "no promote after a failed login verify"),
        ("promote", "FAIL step=promote-awscurrent", ["aws put", "psql bootstrap", "psql verify", "aws update"], "promote is the last step"),
    ]
    for fake, step, expect, label in cases:
        rr = run_case("fail-" + fake, fake, script, base)
        check("fail " + fake + ": exit non-zero", rr["rc"] != 0, failures)
        check("fail " + fake + ": prints " + step, step in rr["stderr"], failures)
        check("fail " + fake + ": exact calls " + str(expect) + " (" + label + ")", short_calls(rr["calls"]) == expect, failures)
        check("fail " + fake + ": password value not leaked", not rr["pw"] or rr["pw"] not in rr["out"], failures)
        check("fail " + fake + ": pending file removed on exit", not os.path.exists(os.path.join(rr["sb"], "grant-secret.json")), failures)

    print("")
    if failures:
        print("RESULT: FAIL (%d checks)" % len(failures))
        for f in failures:
            print(" - " + f)
        return 1
    print("RESULT: PASS (sh-level fake-binary check; real aws/psql NOT_RUN)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
