#!/usr/bin/env python3
"""RPL-537 R4 sh-level check for the DevAI grant DB bootstrap container script (fake aws and fake psql).

Renders the script from devai-grant-db-bootstrap.tf (dedent like Terraform, substitute the facts SQL), runs it with
fake apk, wget, aws and psql first on PATH and real jq, and checks each invariant I1-I7 (README "불변조건"):
  I1 every unknown state stops with "FAIL step=" and a non-zero exit before the next write
  I2 MODE only from the environment: create | verify | recover-pending; missing or other value -> exit 1, no call at all
  I3 only the 28P01 server message is reported as an auth failure; other psql errors are "error"; both never write
  I4 lock busy -> no write; lock session dies or loses the lock before put / DB / promote -> that write never runs;
     PutSecretValue carries ClientRequestToken = run id
  I5 (SQL text) has no NOTICE-only finding; real privilege behaviour is in devai-grant-bootstrap-pg-check.sh
  I6 log suppression preflight refused -> no write
  I7 DescribeSecret fixtures (AWS documentation shape): AWSCURRENT 0, 1, 2 and AWSPENDING present; malformed shapes fail
The fake aws keeps real Secrets Manager stage rules: moving AWSCURRENT while another version holds it without
--remove-from-version-id is rejected (the R2 M02 bug class).
No AWS and no database are used here. Evidence kind: "fake aws flow" and "fixture parsing".
Run: python3 environments/dev/release/platform/tests/devai-grant-bootstrap-sh-check.py   (needs jq on PATH)
     python3 .../devai-grant-bootstrap-sh-check.py --render   prints the rendered script (used by the real PG check)
"""
import copy
import json
import os
import pathlib
import re
import shutil
import subprocess
import sys
import tempfile
import textwrap

HERE = pathlib.Path(__file__).resolve().parent
TF = HERE.parent / "devai-grant-db-bootstrap.tf"
DOC_FIXTURE = HERE / "fixtures" / "describe-secret-aws-doc-example.json"

AWS_FAKE = r'''#!/usr/bin/env python3
import json, os, sys
sb = os.environ["CHECK_SB"]
args = sys.argv[1:]
st_path = os.path.join(sb, "state.json")
st = json.load(open(st_path))
def log(line):
    with open(os.path.join(sb, "calls.log"), "a") as f:
        f.write(line + "\n")
def arg(name):
    return args[args.index(name) + 1] if name in args else None
def save():
    json.dump(st, open(st_path, "w"))
fail = os.environ.get("FAKE_FAIL", "")
op = args[1]
log("aws " + op + " " + " ".join("file://<path>" if a.startswith("file://") else a for a in args[2:]))
if op == "describe-secret":
    hook = os.environ.get("FAKE_DESCRIBE_HOOK", "")
    if hook and not os.path.exists(os.path.join(sb, "hook.done")):
        open(os.path.join(sb, "hook.done"), "w").close()
        import subprocess
        subprocess.run(hook, shell=True, check=False)
    if fail == "describe":
        sys.stderr.write("An error occurred (AccessDeniedException)\n"); sys.exit(255)
    doc = json.load(open(os.environ["DOC_FIXTURE"]))
    if "raw_stages" in st:
        doc["VersionIdsToStages"] = st["raw_stages"]
    else:
        vs = {k: v["stages"] for k, v in st["versions"].items() if v["stages"]}
        if vs:
            doc["VersionIdsToStages"] = vs
        else:
            doc.pop("VersionIdsToStages", None)   # a secret with no version has no VersionIdsToStages
    print(json.dumps(doc, indent=4)); sys.exit(0)
if op == "get-secret-value":
    vid, stage = arg("--version-id"), arg("--version-stage")
    v = st["versions"].get(vid)
    if v is None or stage not in v["stages"]:
        sys.stderr.write("An error occurred (ResourceNotFoundException)\n"); sys.exit(254)
    print(json.dumps({"ARN": "x", "Name": "x", "VersionId": vid, "SecretString": v["secret"], "VersionStages": v["stages"]}))
    sys.exit(0)
if op == "put-secret-value":
    assert arg("--version-stages") == "AWSPENDING"
    tok = arg("--client-request-token")
    data = json.load(open(arg("--secret-string")[len("file://"):]))
    assert set(data) == {"username", "password"}
    if fail == "put":
        sys.exit(1)
    for v in st["versions"].values():
        if "AWSPENDING" in v["stages"]:
            v["stages"].remove("AWSPENDING")
    st["versions"][tok] = {"stages": ["AWSPENDING"], "secret": json.dumps(data)}
    save(); print(tok); sys.exit(0)
if op == "update-secret-version-stage":
    stage, to, rm = arg("--version-stage"), arg("--move-to-version-id"), arg("--remove-from-version-id")
    assert stage == "AWSCURRENT"
    if fail == "promote":
        sys.exit(1)
    holder = [k for k, v in st["versions"].items() if stage in v["stages"]]
    if holder and holder[0] != to and rm != holder[0]:
        sys.stderr.write("InvalidParameterException: staging label is attached to another version; specify RemoveFromVersionId\n"); sys.exit(254)
    for k in holder:
        st["versions"][k]["stages"].remove(stage)
        st["versions"][k]["stages"].append("AWSPREVIOUS")
    st["versions"][to]["stages"].append(stage)
    save(); sys.exit(0)
sys.exit(2)
'''

PSQL_FAKE = r'''#!/usr/bin/env python3
import json, os, sys
sb = os.environ["CHECK_SB"]
st_path = os.path.join(sb, "state.json")
fail = os.environ.get("FAKE_FAIL", "")
def log(line):
    with open(os.path.join(sb, "calls.log"), "a") as f:
        f.write(line + "\n")
def state():
    return json.load(open(st_path))
if "session=lock" in sys.argv:
    log("psql lock-open")
    if fail == "lockconnect":
        sys.stderr.write("psql: error: connection to server failed: Connection refused\n"); sys.exit(2)
    asserts = 0
    die_at = int(os.environ.get("FAKE_LOCK_DIE_AT", "0"))
    lost_at = int(os.environ.get("FAKE_LOCK_LOST_AT", "0"))
    for line in sys.stdin:
        if "pg_try_advisory_lock" in line:
            print(("false" if fail == "lockbusy" else "true") + ":4242", flush=True)
        elif "FROM pg_locks" in line:
            asserts += 1
            log("psql lock-assert")
            if asserts == die_at:
                sys.exit(2)          # session terminated by the server
            print("4242:" + ("0" if asserts == lost_at else "1"), flush=True)
        elif "FROM pg_roles" in line:
            print("1" if state().get("role_pw") else "0", flush=True)
        elif "log_statement" in line:
            log("psql log-preflight")
            if fail == "logpreflight":
                sys.stderr.write("ERROR:  42501: permission denied to set parameter \"log_statement\"\n"); sys.exit(3)
            print("none:panic", flush=True)
        else:
            sys.exit(3)
    sys.exit(0)
sql = sys.stdin.read()
if "CREATE ROLE dev_ai_grant_cli WITH LOGIN" in sql:
    log("psql create-role lock_backend=" + os.environ.get("LOCK_BACKEND", ""))
    if fail == "tx":
        sys.exit(3)
    st = state(); st["role_pw"] = os.environ["GRANT_PW"]; json.dump(st, open(st_path, "w"))
    sys.exit(0)
log("psql login")
if fail == "loginconn":
    sys.stderr.write("psql: error: connection to server at \"db\" failed: Connection timed out\n"); sys.exit(2)
if os.environ.get("PGPASSWORD") != state().get("role_pw"):
    sys.stderr.write('psql: error: connection to server at "db" failed: FATAL:  password authentication failed for user "dev_ai_grant_cli"\n')
    sys.exit(2)
if fail == "drift":
    sys.stderr.write("ERROR:  P0001: FAIL table privilege outside the allowed set\n"); sys.exit(3)
sys.exit(0)
'''

WGET_FAKE = '#!/bin/sh\nout=""\nwhile [ $# -gt 0 ]; do case "$1" in -O) out="$2"; shift 2 ;; *) shift ;; esac; done\necho fake-ca > "$out"\n'
APK_FAKE = "#!/bin/sh\nexit 0\n"
PW_RE = re.compile(r"[A-Za-z0-9]{40}")


def render_script():
    src = TF.read_text(encoding="utf-8")
    facts = re.search(r"devai_grant_facts_sql = <<-SQL\n(.*?)\n  SQL\n", src, re.S)
    body = re.search(r"devai_grant_bootstrap_script = <<-SH\n(.*?)\n  SH\n", src, re.S)
    if not facts or not body:
        raise SystemExit("heredoc locals not found in " + str(TF))
    facts_sql = textwrap.dedent(facts.group(1))
    script_body = textwrap.dedent(body.group(1))
    script_body = re.sub(r"(?m)^[ ]*\$\{local\.devai_grant_facts_sql\}$", lambda m: facts_sql.rstrip("\n"), script_body)
    if "${" in script_body or "%{" in script_body:
        raise SystemExit("unrendered Terraform interpolation left in the script")
    return script_body + "\n"


def pw(c):
    return (c * 40)[:40]


def secret(p):
    return json.dumps({"username": "dev_ai_grant_cli", "password": p})


def run_case(name, script, state, mode="create", fail="", extra=None):
    sb = tempfile.mkdtemp(prefix="rpl537-" + name + "-", dir=os.environ.get("TMPDIR") or None)
    bindir = os.path.join(sb, "bin")
    os.mkdir(bindir)
    for cmd, body in [("aws", AWS_FAKE), ("psql", PSQL_FAKE), ("wget", WGET_FAKE), ("apk", APK_FAKE)]:
        path = os.path.join(bindir, cmd)
        with open(path, "w", encoding="utf-8") as f:
            f.write(body)
        os.chmod(path, 0o755)
    json.dump(state, open(os.path.join(sb, "state.json"), "w"))
    script_path = os.path.join(sb, "script.sh")
    with open(script_path, "w", encoding="utf-8") as f:
        f.write(script.replace("/tmp/", sb + "/"))
    env = {
        "PATH": bindir + os.pathsep + os.environ.get("PATH", "/usr/bin:/bin"),
        "CHECK_SB": sb, "FAKE_FAIL": fail, "DOC_FIXTURE": str(DOC_FIXTURE),
        "RDS_CA_URL": "https://truststore.example.invalid/ca.pem",
        "GRANT_SECRET_ARN": "arn:aws:secretsmanager:us-east-1:123456789012:secret:ranikun/dev/devai-grant/db-cli-AbCdEf",
        "TARGET_DB": "app", "PGHOST": "db.example.invalid", "PGPORT": "5432", "PGDATABASE": "app",
        "PGUSER": "admin-from-ecs", "PGPASSWORD": "admin-from-ecs-secret", "HOME": sb,
    }
    if mode is not None:
        env["MODE"] = mode
    env.update(extra or {})
    proc = subprocess.run(["sh", script_path], env=env, capture_output=True, text=True, cwd=sb, timeout=60)
    log = os.path.join(sb, "calls.log")
    calls = [line.split()[0] + " " + line.split()[1] for line in open(log)] if os.path.exists(log) else []
    raw = open(log).read() if os.path.exists(log) else ""
    st = json.load(open(os.path.join(sb, "state.json")))
    leftovers = os.path.exists(os.path.join(sb, "grant-work"))
    shutil.rmtree(sb, ignore_errors=True)
    return {"rc": proc.returncode, "out": proc.stdout, "err": proc.stderr, "calls": calls, "raw": raw, "state": st,
            "leftovers": leftovers}


WRITES = ("aws put-secret-value", "aws update-secret-version-stage", "psql create-role")


def check(label, cond, failures):
    print(("PASS " if cond else "FAIL ") + label)
    if not cond:
        failures.append(label)


def no_leak(r):
    secrets = [r["state"].get("role_pw")] + [json.loads(v["secret"])["password"] for v in r["state"].get("versions", {}).values()]
    blob = r["out"] + r["err"] + r["raw"]
    return not any(s and s in blob for s in secrets)


def expect_fail(r, label, step, failures, writes_allowed=()):
    check(label + ": exit non-zero", r["rc"] != 0, failures)
    check(label + ": prints FAIL step=" + step, ("FAIL step=" + step) in r["err"], failures)
    done = [c for c in r["calls"] if c in WRITES]
    check(label + ": writes " + str(list(writes_allowed)) + " got " + str(done), done == list(writes_allowed), failures)
    check(label + ": no success marker", "PASS complete" not in r["out"] and "PASS recovery" not in r["out"] and "PASS verify" not in r["out"], failures)
    check(label + ": no secret in output", no_leak(r), failures)
    check(label + ": work dir removed", not r["leftovers"], failures)


def main():
    script = render_script()
    if sys.argv[1:] == ["--render"]:
        sys.stdout.write(script)
        return 0
    if len(sys.argv) == 3 and sys.argv[1] == "--write-fakes":
        for cmd, body in [("aws", AWS_FAKE), ("wget", WGET_FAKE), ("apk", APK_FAKE)]:
            path = os.path.join(sys.argv[2], cmd)
            with open(path, "w", encoding="utf-8") as f:
                f.write(body)
            os.chmod(path, 0o755)
        return 0
    if not shutil.which("jq"):
        print("NOT_RUN: jq not on PATH")
        return 2
    F = []
    empty = {"versions": {}}
    cur = "11111111-1111-1111-1111-111111111111"
    pend = "22222222-2222-2222-2222-222222222222"
    good_cur = {"versions": {cur: {"stages": ["AWSCURRENT"], "secret": secret(pw("C"))}}, "role_pw": pw("C")}

    # I2 mode
    for m in (None, "", "rotate", "CREATE"):
        r = run_case("mode", script, empty, mode=m)
        check("I2 MODE=%r: exit 1 and no call at all" % (m,), r["rc"] == 1 and r["calls"] == [] and "FAIL step=mode" in r["err"], F)

    # create happy path
    r = run_case("create", script, empty)
    check("create: exit 0", r["rc"] == 0, F)
    order = [c for c in r["calls"] if c in WRITES or c in ("psql lock-open", "psql lock-assert", "psql log-preflight", "psql login")]
    want = ["psql lock-open", "psql log-preflight", "psql lock-assert", "aws put-secret-value", "psql lock-assert", "psql create-role",
            "psql login", "psql lock-assert", "aws update-secret-version-stage"]
    check("create: order " + str(order), order == want, F)
    vids = list(r["state"]["versions"])
    check("create: I4 ClientRequestToken = run id = VersionId", len(vids) == 1 and ("--client-request-token " + vids[0]) in r["raw"] and ("run_id=" + vids[0]) in r["out"], F)
    check("create: promoted version holds AWSCURRENT only once", r["state"]["versions"][vids[0]]["stages"].count("AWSCURRENT") == 1, F)
    check("create: lock backend pid handed to the DB transaction", "create-role lock_backend=4242" in r["raw"], F)
    check("create: no secret in output", no_leak(r), F)
    check("create: work dir removed", not r["leftovers"], F)

    # create refuses existing state
    expect_fail(run_case("c-role", script, {"versions": {}, "role_pw": pw("X")}), "create with existing role", "create-precheck-role", F)
    expect_fail(run_case("c-ver", script, {"versions": {pend: {"stages": ["AWSPENDING"], "secret": secret(pw("P"))}}}), "create with existing version", "create-precheck-secret", F)

    # I4 lock
    expect_fail(run_case("busy", script, empty, fail="lockbusy"), "I4 lock busy", "lock-busy", F)
    expect_fail(run_case("lconn", script, empty, fail="lockconnect"), "I1 lock session cannot connect", "lock-connect", F)
    expect_fail(run_case("die1", script, empty, extra={"FAKE_LOCK_DIE_AT": "1"}), "I4 lock session killed before put", "lock-check-before-put-pending-secret", F)
    expect_fail(run_case("die2", script, empty, extra={"FAKE_LOCK_DIE_AT": "2"}), "I4 lock session killed before DB transaction", "lock-check-before-db-create-role", F, ("aws put-secret-value",))
    expect_fail(run_case("die3", script, empty, extra={"FAKE_LOCK_DIE_AT": "3"}), "I4 lock session killed before promote", "lock-check-before-promote-awscurrent", F, ("aws put-secret-value", "psql create-role"))
    expect_fail(run_case("lost2", script, empty, extra={"FAKE_LOCK_LOST_AT": "2"}), "I4 lock row missing in pg_locks before DB transaction", "lock-check-before-db-create-role", F, ("aws put-secret-value",))

    # I6 log suppression preflight
    expect_fail(run_case("logpre", script, empty, fail="logpreflight"), "I6 SET LOCAL log_statement refused", "log-suppress-preflight", F)

    # Other create failures
    expect_fail(run_case("put", script, empty, fail="put"), "I1 put fails (attempt only, rejected)", "put-pending-secret", F, ("aws put-secret-value",))
    expect_fail(run_case("tx", script, empty, fail="tx"), "I1 DB transaction fails (rolled back)", "db-create-role", F, ("aws put-secret-value", "psql create-role"))
    expect_fail(run_case("describe", script, empty, fail="describe"), "I1 describe fails", "describe-secret-create", F)

    # verify
    r = run_case("verify", script, good_cur, mode="verify")
    check("verify: exit 0, no write, no lock", r["rc"] == 0 and not [c for c in r["calls"] if c in WRITES or c == "psql lock-open"] and "PASS verify" in r["out"], F)
    bad = copy.deepcopy(good_cur); bad["role_pw"] = pw("Z")
    r = run_case("v-auth", script, bad, mode="verify")
    expect_fail(r, "I3 verify wrong password", "verify-login", F)
    check("I3 verify wrong password: reported as sqlstate=28P01", "sqlstate=28P01" in r["err"], F)
    r = run_case("v-conn", script, good_cur, mode="verify", fail="loginconn")
    expect_fail(r, "I3 verify connection timeout", "verify-login", F)
    check("I3 connection timeout: NOT reported as 28P01", "sqlstate=28P01" not in r["err"] and "login_result=error" in r["out"], F)
    expect_fail(run_case("v-drift", script, good_cur, mode="verify", fail="drift"), "I5 verify privilege finding", "verify-login", F)

    # I7 fixtures: AWS documentation shape (EXAMPLE22222 current, EXAMPLE33333 pending)
    doc = json.load(open(DOC_FIXTURE))["VersionIdsToStages"]
    ex = {k: {"stages": list(v), "secret": secret(pw("D") if "AWSPENDING" in v else pw("E"))} for k, v in doc.items()}
    st = {"versions": ex, "role_pw": pw("D")}
    r = run_case("doc-recover", script, st, mode="recover-pending")
    check("I7 doc fixture recover-pending: exit 0", r["rc"] == 0 and "PASS recovery" in r["out"], F)
    check("I7 doc fixture: removes AWSCURRENT from EXAMPLE22222", "--move-to-version-id a1b2c3d4-5678-90ab-cdef-EXAMPLE33333 --remove-from-version-id a1b2c3d4-5678-90ab-cdef-EXAMPLE22222" in r["raw"], F)
    r = run_case("doc-verify", script, {"versions": copy.deepcopy(ex), "role_pw": pw("E")}, mode="verify")
    check("I7 doc fixture verify reads EXAMPLE22222 (1 AWSCURRENT)", r["rc"] == 0 and "--version-id a1b2c3d4-5678-90ab-cdef-EXAMPLE22222 --version-stage AWSCURRENT" in r["raw"], F)
    zero = {"versions": {pend: {"stages": ["AWSPENDING"], "secret": secret(pw("P"))}}, "role_pw": pw("P")}
    r = run_case("zero-cur", script, zero, mode="recover-pending")
    check("I7 AWSCURRENT 0 + one AWSPENDING: promote without --remove-from-version-id", r["rc"] == 0 and "--remove-from-version-id" not in r["raw"], F)
    two = copy.deepcopy(st); two["raw_stages"] = {"a": ["AWSCURRENT"], "b": ["AWSCURRENT"], "a1b2c3d4-5678-90ab-cdef-EXAMPLE33333": ["AWSPENDING"]}
    expect_fail(run_case("two-cur", script, two, mode="recover-pending"), "I7 AWSCURRENT on 2 versions", "promote-awscurrent", F)
    r = run_case("two-cur-verify", script, two, mode="verify")
    expect_fail(r, "I7 verify with AWSCURRENT on 2 versions", "verify-awscurrent", F)
    twop = copy.deepcopy(st); twop["raw_stages"] = {"a": ["AWSPENDING"], "b": ["AWSPENDING"]}
    expect_fail(run_case("two-pend", script, twop, mode="recover-pending"), "I2 recover-pending with 2 AWSPENDING", "recover-pending", F)
    expect_fail(run_case("no-pend", script, good_cur, mode="recover-pending"), "I2 recover-pending with 0 AWSPENDING", "recover-pending", F)
    arr = copy.deepcopy(st); arr["raw_stages"] = [["AWSCURRENT"]]
    expect_fail(run_case("array", script, arr, mode="verify"), "I7 VersionIdsToStages as array (R2 M02 assumption)", "parse-describe-verify", F)
    strv = copy.deepcopy(st); strv["raw_stages"] = {"a": "AWSCURRENT"}
    expect_fail(run_case("strval", script, strv, mode="verify"), "I7 stage list not an array", "parse-stage-AWSCURRENT", F)
    wrong = copy.deepcopy(st); wrong["role_pw"] = pw("Q")
    r = run_case("pend-auth", script, wrong, mode="recover-pending")
    expect_fail(r, "I3 recover-pending wrong password", "recover-login", F)

    # I5/I6 static text: no NOTICE-only finding, no warn-and-continue log path
    check("I5 facts: no FINDING/INFO notice path", "FINDING" not in script and "not suppressed (" not in script, F)
    check("I6 SET LOCAL log_statement is top-level (not inside an EXCEPTION block) before CREATE ROLE",
          script.index("SET LOCAL log_statement = 'none';\n") < script.index("CREATE ROLE dev_ai_grant_cli WITH LOGIN"), F)
    check("I1 no warn-and-continue: no '|| true' outside cleanup", script.count("|| true") == 3, F)

    print("")
    if F:
        print("RESULT: FAIL (%d checks)" % len(F))
        for f in F:
            print(" - " + f)
        return 1
    print("RESULT: PASS (fake aws flow + fixture parsing; real SQL is in devai-grant-bootstrap-pg-check.sh)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
