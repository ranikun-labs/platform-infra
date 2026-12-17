#!/usr/bin/env python3
"""RPL-537 sh-level check for the DevAI grant DB bootstrap container script (R2).

Reads the script from devai-grant-db-bootstrap.tf (renders the two heredoc locals the same way Terraform does for these
bodies: dedent by the common literal indent, then substitute the shared facts SQL), runs it with fake apk, wget, aws and
psql first on PATH, and checks:
  * no-op: AWSCURRENT login with exact privileges -> exit 0, no write
  * recovery: AWSCURRENT login fails, AWSPENDING login works -> promote only, exit 0, no write
  * drift: a working login with privileges that differ -> FAIL, exit 1, no rotation
  * first run / repair: rotation order PutSecretValue(AWSPENDING) -> psql bootstrap -> login -> promote
  * every failure stops at its named FAIL step with exit 1 and never reaches promotion
  * the generated grant password never appears in stdout, stderr or the call log
  * temporary files are removed on exit

No AWS and no database are used. The fakes only record calls and decide pass or fail from fixtures.
Real aws and psql behaviour is NOT_RUN in this check.
Run: python3 environments/dev/release/platform/tests/devai-grant-bootstrap-sh-check.py
Set TMPDIR to a directory you own if the default is not suitable.
"""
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
import os, sys
sb = os.environ["CHECK_SB"]
args = sys.argv[1:]
with open(os.path.join(sb, "calls.log"), "a") as f:
    f.write("aws " + " ".join("file://<path>" if a.startswith("file://") else a for a in args) + "\n")
fail = os.environ.get("FAKE_FAIL", "")
def arg(name):
    return args[args.index(name) + 1]
if "get-secret-value" in args:
    stage = arg("--version-stage")
    if fail == "getdenied":
        sys.stderr.write("An error occurred (AccessDeniedException) when calling the GetSecretValue operation\n")
        sys.exit(255)
    path = os.path.join(sb, "stage-" + stage)
    if not os.path.exists(path):
        sys.stderr.write("An error occurred (ResourceNotFoundException) when calling the GetSecretValue operation\n")
        sys.exit(254)
    sys.stdout.write(open(path, encoding="utf-8").read())
    sys.exit(0)
if "put-secret-value" in args:
    assert arg("--version-stages") == "AWSPENDING"
    import json
    data = json.load(open(arg("--secret-string")[len("file://"):]))
    assert set(data) == {"username", "password"}
    if fail == "put":
        sys.exit(1)
    print("vid-new")
    sys.exit(0)
if "describe-secret" in args:
    if fail == "describe":
        sys.stderr.write("An error occurred (AccessDeniedException) when calling the DescribeSecret operation\n")
        sys.exit(255)
    # Real CLI with --output text prints "None" when no version has AWSCURRENT.
    print("vid-cur" if os.path.exists(os.path.join(sb, "stage-AWSCURRENT")) else "None")
    sys.exit(0)
if "update-secret-version-stage" in args:
    assert arg("--version-stage") == "AWSCURRENT"
    if fail == "promote":
        sys.exit(1)
    sys.exit(0)
sys.exit(2)
'''

PSQL_FAKE = r'''#!/usr/bin/env python3
import os, sys
sb = os.environ["CHECK_SB"]
sql = sys.stdin.read()
kind = "bootstrap" if "ALTER ROLE dev_ai_grant_cli" in sql else "login"
with open(os.path.join(sb, "calls.log"), "a") as f:
    f.write("psql " + kind + " user=" + os.environ.get("PGUSER", "<admin-env>") + "\n")
if kind == "bootstrap":
    # "lock": the advisory lock wait hits lock_timeout before any ALTER (a before-DB-change failure).
    if os.environ.get("FAKE_FAIL", "") in ("bootstrap", "lock"):
        sys.exit(3)
    with open(os.path.join(sb, "new-pw.txt"), "w") as f:
        f.write(os.environ.get("GRANT_PW", ""))
    sys.exit(0)
def read(name):
    p = os.path.join(sb, name)
    return open(p, encoding="utf-8").read() if os.path.exists(p) else None
accepted = {"cur": read("cur-pw.txt"), "pend": read("pend-pw.txt"), "new": read("new-pw.txt")}.get(os.environ.get("FAKE_ACCEPT", ""))
if accepted is None or os.environ.get("PGPASSWORD") != accepted:
    sys.exit(2)                       # psql: connection or password failure
if os.environ.get("FAKE_CHECK", "ok") == "drift":
    sys.exit(3)                       # ON_ERROR_STOP: a facts or probe check raised
if os.environ.get("FAKE_FAIL", "") == "verify":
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


def render_script():
    """Render the two heredoc locals the way Terraform does: literal dedent, then the facts SQL substitution."""
    src = TF.read_text(encoding="utf-8")
    facts = re.search(r"devai_grant_facts_sql = <<-SQL\n(.*?)\n  SQL\n", src, re.S)
    body = re.search(r"devai_grant_bootstrap_script = <<-SH\n(.*?)\n  SH\n", src, re.S)
    if not facts or not body:
        raise SystemExit("heredoc locals not found in " + str(TF))
    facts_sql = textwrap.dedent(facts.group(1))
    script_body = textwrap.dedent(body.group(1))
    # Terraform substitutes "${local.devai_grant_facts_sql}" with the multi-line value; the placeholder keeps its own indent.
    script_body = re.sub(r"(?m)^[ ]*\$\{local\.devai_grant_facts_sql\}$", lambda m: facts_sql.rstrip("\n"), script_body)
    if "${" in script_body or "%{" in script_body:
        raise SystemExit("unrendered Terraform interpolation left in the script")
    return script_body + "\n"


def run_case(name, env_fail, fixtures, accept, check, script_text, base_dir):
    sb = tempfile.mkdtemp(prefix=name + "-", dir=base_dir)
    bindir = os.path.join(sb, "bin")
    os.mkdir(bindir)
    for cmd, body in [("aws", AWS_FAKE), ("psql", PSQL_FAKE), ("wget", WGET_FAKE), ("apk", APK_FAKE)]:
        path = os.path.join(bindir, cmd)
        with open(path, "w", encoding="utf-8") as f:
            f.write(body)
        os.chmod(path, 0o755)
    for stage, (vid, pw) in fixtures.items():
        with open(os.path.join(sb, "stage-" + stage), "w", encoding="utf-8") as f:
            f.write(vid + "\t" + '{"username":"dev_ai_grant_cli","password":"' + pw + '"}\n')
        with open(os.path.join(sb, {"AWSCURRENT": "cur-pw.txt", "AWSPENDING": "pend-pw.txt"}[stage]), "w") as f:
            f.write(pw)
    # Point the script's /tmp paths into this sandbox.
    script = script_text.replace("/tmp/", sb + "/")
    script_path = os.path.join(sb, "script.sh")
    with open(script_path, "w", encoding="utf-8") as f:
        f.write(script)
    env = {
        "PATH": bindir + os.pathsep + os.environ.get("PATH", "/usr/bin:/bin"),
        "CHECK_SB": sb,
        "FAKE_FAIL": env_fail,
        "FAKE_ACCEPT": accept,
        "FAKE_CHECK": check,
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
    log = os.path.join(sb, "calls.log")
    calls = [line.strip() for line in open(log, encoding="utf-8") if line.strip()] if os.path.exists(log) else []
    secrets = [v for v in (read_optional(sb, "cur-pw.txt"), read_optional(sb, "pend-pw.txt"), read_optional(sb, "new-pw.txt")) if v]
    return {"sb": sb, "rc": proc.returncode, "out": proc.stdout + proc.stderr, "stderr": proc.stderr,
            "calls": calls, "secrets": secrets}


def read_optional(sb, name):
    p = os.path.join(sb, name)
    return open(p, encoding="utf-8").read() if os.path.exists(p) else None


def short(calls):
    out = []
    for c in calls:
        if "get-secret-value" in c:
            out.append("get " + ("cur" if "AWSCURRENT" in c else "pend"))
        elif "put-secret-value" in c:
            out.append("put")
        elif "describe-secret" in c:
            out.append("describe")
        elif "update-secret-version-stage" in c:
            out.append("promote")
        elif c.startswith("psql bootstrap"):
            out.append("bootstrap")
        elif c.startswith("psql login"):
            out.append("login")
        else:
            out.append(c)
    return out


def check(label, cond, failures):
    print(("PASS " if cond else "FAIL ") + label)
    if not cond:
        failures.append(label)


def expect_success(r, label, calls, marker, failures):
    check(label + ": exit 0", r["rc"] == 0, failures)
    check(label + ": calls " + str(calls), short(r["calls"]) == calls, failures)
    check(label + ": prints " + marker, marker in r["out"], failures)
    check(label + ": no leak", not any(s in r["out"] or s in "\n".join(r["calls"]) for s in r["secrets"]), failures)
    check(label + ": temp files removed", not os.path.exists(os.path.join(r["sb"], "grant-secret.json")), failures)


def expect_failure(r, label, calls, step, failures):
    check(label + ": exit non-zero", r["rc"] != 0, failures)
    check(label + ": calls " + str(calls), short(r["calls"]) == calls, failures)
    check(label + ": prints " + step, step in r["stderr"], failures)
    check(label + ": no success marker", "PASS complete" not in r["out"] and "PASS no-op" not in r["out"] and "PASS recovery" not in r["out"], failures)
    check(label + ": no leak", not any(s in r["out"] or s in "\n".join(r["calls"]) for s in r["secrets"]), failures)
    check(label + ": temp files removed", not os.path.exists(os.path.join(r["sb"], "grant-secret.json")), failures)


def main():
    base = os.environ.get("TMPDIR") or None
    script = render_script()
    failures = []
    cur = ("vid-cur", "CurPw0000000000000000000000000000000001")
    pend = ("vid-pend", "PendPw000000000000000000000000000000002")

    # 1. No-op: AWSCURRENT works with exact privileges. No write at all.
    r = run_case("noop", "", {"AWSCURRENT": cur}, "cur", "ok", script, base)
    expect_success(r, "no-op", ["get cur", "login"], "PASS no-op", failures)
    check("no-op: no put and no promote", not any(c in ("put", "promote", "bootstrap") for c in short(r["calls"])), failures)

    # 2. Recovery: AWSCURRENT fails the login, AWSPENDING works. Promote only.
    r = run_case("recovery", "", {"AWSCURRENT": cur, "AWSPENDING": pend}, "pend", "ok", script, base)
    expect_success(r, "recovery", ["get cur", "login", "get pend", "login", "describe", "promote"], "PASS recovery", failures)
    check("recovery: M02 passes --remove-from-version-id for the current AWSCURRENT", any("--remove-from-version-id vid-cur" in c for c in r["calls"]), failures)
    check("recovery: promotes the pending version id", "vid-pend" in r["calls"][-1], failures)
    check("recovery: no put and no bootstrap", not any(c in ("put", "bootstrap") for c in short(r["calls"])), failures)

    # 3. First run: no stages. Full rotation.
    r = run_case("first", "", {}, "new", "ok", script, base)
    expect_success(r, "first run", ["get cur", "get pend", "put", "bootstrap", "login", "describe", "promote"], "PASS complete", failures)
    check("first run: no --remove-from-version-id (no AWSCURRENT yet)", not any("--remove-from-version-id" in c for c in r["calls"]), failures)
    check("first run: promotes the vid returned by put", "vid-new" in r["calls"][-1], failures)

    # 4. Stale pending: AWSCURRENT missing, AWSPENDING from an earlier failed run does not match the DB. Rotate.
    r = run_case("stale", "", {"AWSPENDING": pend}, "new", "ok", script, base)
    expect_success(r, "stale pending", ["get cur", "get pend", "login", "put", "bootstrap", "login", "describe", "promote"], "PASS complete", failures)

    # 5. Drift on a working AWSCURRENT login: must not rotate, must fail with OWNER_GATE step.
    r = run_case("drift-cur", "", {"AWSCURRENT": cur}, "cur", "drift", script, base)
    expect_failure(r, "drift on AWSCURRENT", ["get cur", "login"], "FAIL step=no-op-privilege-drift", failures)
    check("drift on AWSCURRENT: names OWNER_GATE", "OWNER_GATE" in r["stderr"], failures)

    # 6. Drift on a working AWSPENDING login: must not promote.
    r = run_case("drift-pend", "", {"AWSCURRENT": cur, "AWSPENDING": pend}, "pend", "drift", script, base)
    expect_failure(r, "drift on AWSPENDING", ["get cur", "login", "get pend", "login"], "FAIL step=pending-privilege-drift", failures)

    # 7. Failures during rotation. Each stops before promotion.
    r = run_case("put-fail", "put", {}, "new", "ok", script, base)
    expect_failure(r, "put fails", ["get cur", "get pend", "put"], "FAIL step=put-pending-secret", failures)

    r = run_case("bootstrap-fail", "bootstrap", {}, "new", "ok", script, base)
    expect_failure(r, "bootstrap fails", ["get cur", "get pend", "put", "bootstrap"], "FAIL step=db-alter-grant-and-catalog-facts", failures)

    r = run_case("verify-fail", "verify", {}, "new", "ok", script, base)
    expect_failure(r, "login verify fails after commit", ["get cur", "get pend", "put", "bootstrap", "login"], "FAIL step=verify-login-as-dev_ai_grant_cli", failures)

    r = run_case("promote-fail", "promote", {}, "new", "ok", script, base)
    expect_failure(r, "promote fails", ["get cur", "get pend", "put", "bootstrap", "login", "describe", "promote"], "FAIL step=promote-awscurrent", failures)

    # 7b. Before-DB-change failures: advisory lock wait times out (no ALTER, no new password written); DescribeSecret fails.
    r = run_case("lock-fail", "lock", {}, "new", "ok", script, base)
    expect_failure(r, "lock timeout before ALTER", ["get cur", "get pend", "put", "bootstrap"], "FAIL step=db-alter-grant-and-catalog-facts", failures)
    check("lock timeout: script takes the advisory lock before any ALTER", "pg_advisory_xact_lock" in script and script.index("pg_advisory_xact_lock") < script.index("ALTER ROLE dev_ai_grant_cli"), failures)

    r = run_case("describe-fail", "describe", {}, "new", "ok", script, base)
    expect_failure(r, "describe fails before promote", ["get cur", "get pend", "put", "bootstrap", "login", "describe"], "FAIL step=describe-secret", failures)

    # 7c. Static contract: INSERT denial probe present; log_statement attempt present and non-fatal.
    check("script: INSERT denial probe present", "PASS INSERT denied" in script, failures)
    check("script: log_statement attempt is non-fatal (EXCEPTION branch)", "log_statement not suppressed" in script, failures)

    # 8. Unknown read error (not ResourceNotFound) must stop, never rotate.
    r = run_case("getdenied", "getdenied", {}, "new", "ok", script, base)
    expect_failure(r, "read error on AWSCURRENT", ["get cur"], "FAIL step=read-AWSCURRENT-secret", failures)

    print("")
    if failures:
        print("RESULT: FAIL (%d checks)" % len(failures))
        for f in failures:
            print(" - " + f)
        return 1
    print("RESULT: PASS (sh-level fake-binary check; real aws and psql NOT_RUN)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
