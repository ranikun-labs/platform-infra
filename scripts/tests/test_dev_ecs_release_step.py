"""Contract and behavior tests for the "Register and deploy image" step in .github/workflows/dev-ecs-release.yml.

- Dormant (desiredCount 0): registers the candidate and updates the service without desiredCount. No task starts.
- Live (desiredCount > 0): stability wait and rollback, unchanged apart from the base revision.
- Base revision: newest ACTIVE revision of the family tagged ranikun:td-source=terraform-baseline; fallback to the
  service's current revision with a WARNING.
- Gates before any write: stale-commit (deploy_ref tip) and DB migration (migration_path_regex, base_sha).

The step runs under bash with stub aws/gh and sleep. jq and git run for real.
Run: python3 -m unittest scripts/tests/test_dev_ecs_release_step.py
"""

import json
import os
import re
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path

REPO = Path(__file__).resolve().parents[2]
WORKFLOW = REPO / ".github" / "workflows" / "dev-ecs-release.yml"

ACCOUNT = "111122223333"
REGION = "ap-northeast-2"
CLUSTER = "example-dev-cluster"
SERVICE = "example-dev-core"
CONTAINER = "core"
FAMILY = "example-dev-core"
REPOSITORY = "example-dev-core"
IMAGE = f"{ACCOUNT}.dkr.ecr.{REGION}.amazonaws.com/{REPOSITORY}@sha256:{'a' * 64}"
TD_PREFIX = f"arn:aws:ecs:{REGION}:{ACCOUNT}:task-definition/{FAMILY}:"
PREVIOUS = TD_PREFIX + "5"   # service's current revision (a release revision)
BASE = TD_PREFIX + "4"       # Terraform baseline revision
CANDIDATE = TD_PREFIX + "7"
SERVICE_ARN = f"arn:aws:ecs:{REGION}:{ACCOUNT}:service/{CLUSTER}/{SERVICE}"
KEEPALIVE_HOST = "gateway.dev.example.invalid"
KEEPALIVE_ORIGIN = f"https://{KEEPALIVE_HOST}"
KEEPALIVE_PATH = "/api/v1/users/customers"
ZERO_SHA = "0" * 40
TEST_SHA = "b" * 40
OTHER_SHA = "c" * 40

FLYWAY_OFF = {"name": "SPRING_FLYWAY_ENABLED", "value": "false"}
TAG_BASELINE = {"key": "ranikun:td-source", "value": "terraform-baseline"}
TAG_RELEASE = {"key": "ranikun:td-source", "value": "release"}


def td_doc(env=None, containers=None, tags=None, family=FAMILY, image=None):
    cdef = {"name": CONTAINER, "image": image or f"{ACCOUNT}.dkr.ecr.{REGION}.amazonaws.com/{REPOSITORY}:old",
            "environment": [FLYWAY_OFF] if env is None else env, "secrets": []}
    return {"taskDefinition": {"family": family, "containerDefinitions": [cdef] + (containers or []),
                               "networkMode": "awsvpc", "requiresCompatibilities": ["FARGATE"],
                               "cpu": "256", "memory": "512"},
            "tags": tags or []}


QUICK_TUNNEL = {"name": "cloudflared-quick", "image": "example/cloudflared:latest",
                "command": ["tunnel", "--url", "http://localhost:8080"], "environment": [], "secrets": []}


def dep(dep_id, td, rollout="COMPLETED", status="PRIMARY"):
    return {"id": dep_id, "status": status, "taskDefinition": td, "rolloutState": rollout}


def svc(desired, td, running, pending, deployments):
    return {"failures": [], "services": [{
        "status": "ACTIVE", "serviceArn": SERVICE_ARN, "taskDefinition": td, "desiredCount": desired,
        "runningCount": running, "pendingCount": pending, "deployments": deployments}]}


IDLE_ZERO = svc(0, PREVIOUS, 0, 0, [dep("dep-0", PREVIOUS)])
IDLE = svc(2, PREVIOUS, 2, 0, [dep("dep-0", PREVIOUS)])
READY = svc(2, CANDIDATE, 2, 0, [dep("dep-1", CANDIDATE)])
DORMANT_READY = svc(0, CANDIDATE, 0, 0, [dep("dep-1", CANDIDATE)])
WOKEN = svc(2, CANDIDATE, 0, 1, [dep("dep-1", CANDIDATE, "IN_PROGRESS")])
CAND_FAILED = svc(2, CANDIDATE, 0, 1, [dep("dep-1", CANDIDATE, "FAILED")])
EXTERNAL_ZERO = svc(0, CANDIDATE, 0, 0, [dep("dep-1", CANDIDATE, "IN_PROGRESS")])
RESTORED = svc(2, PREVIOUS, 2, 0, [dep("dep-2", PREVIOUS)])
THIRD = TD_PREFIX + "9"
EXT_ZERO_PREVIOUS = svc(0, PREVIOUS, 0, 0, [dep("dep-0", PREVIOUS)])
EXT_ZERO_THIRD = svc(0, THIRD, 0, 0, [dep("dep-3", THIRD, "IN_PROGRESS")])
RESTORED_ZERO = svc(0, PREVIOUS, 0, 0, [dep("dep-2", PREVIOUS)])

AWS_STUB = r"""#!/usr/bin/env python3
import json, os, sys
d = os.environ["FAKE_DIR"]
args = sys.argv[1:]
with open(os.path.join(d, "calls.log"), "a") as f:
    f.write(" ".join(args) + "\n")

def bump(name):
    p = os.path.join(d, name)
    n = int(open(p).read()) if os.path.exists(p) else 0
    open(p, "w").write(str(n + 1))
    return n

def load(name):
    return json.load(open(os.path.join(d, name)))

if args[:2] == ["ecs", "describe-services"]:
    n = bump("describe.count")
    lines = open(os.path.join(d, "calls.log")).read().splitlines()
    restored_write = any(l.startswith("ecs update-service") and f"--task-definition {os.environ['FAKE_PREVIOUS']}" in l
                         and "--desired-count" not in l for l in lines)
    after = os.path.join(d, "after_restore.json")
    if restored_write and os.path.exists(after):
        print(open(after).read())
    else:
        queue = load("describe.json")
        print(json.dumps(queue[min(n, len(queue) - 1)]))
elif args[:2] == ["ecs", "describe-task-definition"]:
    arn = args[args.index("--task-definition") + 1]
    tds = load("tds.json")
    if arn not in tds:
        sys.exit(1)
    print(json.dumps(tds[arn]))
elif args[:2] == ["ecs", "list-task-definitions"]:
    print(json.dumps({"taskDefinitionArns": load("list.json")}))
elif args[:2] == ["ecs", "register-task-definition"]:
    src = [a for a in args if a.startswith("file://")][0][len("file://"):]
    open(os.path.join(d, "registered.json"), "w").write(open(src).read())
    print(os.environ["FAKE_CANDIDATE"])
elif args[:2] == ["ssm", "get-parameter"]:
    p = os.path.join(d, "ssm.json")
    if not os.path.exists(p):
        sys.exit(1)
    ssm = load("ssm.json")
    if ssm.get("fail"):
        sys.exit(254)
    print(ssm["value"])
elif args[:2] == ["ecs", "update-service"]:
    n = bump("update.count") + 1
    print(json.dumps({"service": {"deployments": [{"id": f"dep-{n}", "status": "PRIMARY"}]}}))
else:
    sys.exit(1)
"""

GH_STUB = r"""#!/usr/bin/env python3
import os, sys
args = sys.argv[1:]
if os.environ.get("FAKE_GH_FAIL") == "1":
    sys.exit(1)
if args[:1] == ["api"] and any("/git/ref/heads/" in a for a in args):
    p = os.path.join(os.environ["FAKE_DIR"], "gh.count")
    n = int(open(p).read()) if os.path.exists(p) else 0
    open(p, "w").write(str(n + 1))
    late = os.environ.get("FAKE_TIP_LATE", "")
    print(late if (late and n >= 1) else os.environ["FAKE_TIP"])
    sys.exit(0)
sys.exit(1)
"""
CURL_STUB = r"""#!/usr/bin/env python3
import os, sys
with open(os.path.join(os.environ["FAKE_DIR"], "calls.log"), "a") as f:
    f.write("curl " + " ".join(sys.argv[1:]) + "\n")
if "--write-out" in sys.argv:
    print(os.environ.get("FAKE_CURL_CODE", "401"), end="")
sys.exit(int(os.environ.get("FAKE_CURL_RC", "0")))
"""
GIT_ENV = {"GIT_AUTHOR_NAME": "t", "GIT_AUTHOR_EMAIL": "t@example.invalid",
           "GIT_COMMITTER_NAME": "t", "GIT_COMMITTER_EMAIL": "t@example.invalid"}


def step_text() -> str:
    lines = WORKFLOW.read_text(encoding="utf-8").splitlines()
    start = next(i for i, line in enumerate(lines) if line.strip() == "- name: Register and deploy image")
    run = next(i for i in range(start, len(lines)) if lines[i] == "        run: |")
    body = []
    for line in lines[run + 1:]:
        if line.strip() and not line.startswith(" " * 10):
            break
        body.append(line[10:] if line.strip() else "")
    return "\n".join(body) + "\n"


def make_repo(base_files, test_files):
    """Two commits in a real git repo: base (base_files) then test (base_files + test_files)."""
    repo = Path(tempfile.mkdtemp())
    subprocess.run(["git", "init", "-q", "-b", "main", str(repo)], check=True)

    def commit(files, msg):
        for rel, body in files.items():
            p = repo / rel
            p.parent.mkdir(parents=True, exist_ok=True)
            p.write_text(body, encoding="utf-8")
        subprocess.run(["git", "-C", str(repo), "add", "-A"], check=True)
        subprocess.run(["git", "-C", str(repo), "-c", "commit.gpgsign=false", "commit", "-q", "-m", msg],
                       check=True, env={**os.environ, **GIT_ENV})
        return subprocess.run(["git", "-C", str(repo), "rev-parse", "HEAD"], check=True,
                              capture_output=True, text=True).stdout.strip()

    base = commit(base_files, "base")
    test = commit({**base_files, **test_files}, "test")
    return repo, base, test


def make_history(*commits):
    """Real git history: each dict adds/overwrites files on top of the previous commit. Returns (repo, [sha, ...])."""
    repo = Path(tempfile.mkdtemp())
    subprocess.run(["git", "init", "-q", "-b", "main", str(repo)], check=True)
    shas, files = [], {}
    for n, step in enumerate(commits):
        files.update(step)
        for rel, body in files.items():
            (repo / rel).parent.mkdir(parents=True, exist_ok=True)
            (repo / rel).write_text(body, encoding="utf-8")
        subprocess.run(["git", "-C", str(repo), "add", "-A"], check=True)
        subprocess.run(["git", "-C", str(repo), "-c", "commit.gpgsign=false", "commit", "-q", "-m", f"c{n}"],
                       check=True, env={**os.environ, **GIT_ENV})
        shas.append(subprocess.run(["git", "-C", str(repo), "rev-parse", "HEAD"], check=True,
                                   capture_output=True, text=True).stdout.strip())
    return repo, shas


Result = dict


@unittest.skipIf(shutil.which("jq") is None, "jq is required")
class ReleaseStepTest(unittest.TestCase):
    # ---- contract --------------------------------------------------------------------------------------------------

    def test_step_never_sets_desired_count(self):
        # Dormant path must not wake the service; the only desiredCount write in the workflow is the live update path.
        self.assertNotIn("--desired-count", step_text())

    def test_concurrency_is_serialized_per_service_deploy_group(self):
        wf = WORKFLOW.read_text(encoding="utf-8")
        self.assertIn("      group: dev-${{ inputs.service }}-deploy\n      cancel-in-progress: false\n", wf)

    def test_job_timeout_is_40_and_no_step_timeout(self):
        wf = WORKFLOW.read_text(encoding="utf-8")
        self.assertIsNone(re.search(r"- name: Register and deploy image\n\s+timeout-minutes:", wf))
        job_timeout = re.search(r"deploy:\n(?:.*\n)*?    timeout-minutes: (\d+)\n", wf).group(1)
        self.assertEqual(job_timeout, "40")

    def test_new_inputs_are_optional_with_safe_defaults(self):
        wf = WORKFLOW.read_text(encoding="utf-8")
        for name in ("deploy_ref", "db_applied_sha", "db_applied_sha_ssm_parameter", "migration_path_regex"):
            self.assertRegex(wf, rf"      {name}:\n(?:        .*\n)*?        default: ''\n", name)
        self.assertNotRegex(wf, r"(?m)^      (deploy_ref|base_sha|migration_path_regex):\n        required: true")

    # ---- behavior --------------------------------------------------------------------------------------------------

    def run_step(self, queue, *, tds=None, listing=(), test_sha=TEST_SHA, deploy_ref="", tip=TEST_SHA,
                 gh_fail=False, db_applied_sha="", regex="", repo=None, workload="core", after_restore=None,
                 require_dev_tip=False, tip_late=None, ssm_parameter="", ssm=None,
                 keepalive_origin="", allowed_hosts=KEEPALIVE_HOST, curl_rc=0, curl_code="401"):
        tmp = Path(tempfile.mkdtemp())
        self.addCleanup(shutil.rmtree, tmp, ignore_errors=True)
        bin_dir = tmp / "bin"
        bin_dir.mkdir()
        fake = tmp / "fake"
        fake.mkdir()
        for name, body in (("aws", AWS_STUB), ("gh", GH_STUB), ("curl", CURL_STUB), ("sleep", "#!/bin/sh\nexit 0\n")):
            (bin_dir / name).write_text(body, encoding="utf-8")
            (bin_dir / name).chmod(0o755)
        (fake / "describe.json").write_text(json.dumps(queue), encoding="utf-8")
        (fake / "list.json").write_text(json.dumps(list(listing)), encoding="utf-8")
        default_tds = {PREVIOUS: td_doc(env=[FLYWAY_OFF, {"name": "STALE_RELEASE_ONLY", "value": "1"}],
                                        tags=[TAG_RELEASE])}
        (fake / "tds.json").write_text(json.dumps({**default_tds, **(tds or {})}), encoding="utf-8")
        if after_restore is not None:
            (fake / "after_restore.json").write_text(json.dumps(after_restore), encoding="utf-8")
        if ssm is not None:
            (fake / "ssm.json").write_text(json.dumps(ssm), encoding="utf-8")
        script = tmp / "step.sh"
        script.write_text(step_text(), encoding="utf-8")
        output = fake / "output.txt"
        env = {
            "PATH": f"{bin_dir}:{os.environ['PATH']}",
            "FAKE_DIR": str(fake), "FAKE_CANDIDATE": CANDIDATE, "FAKE_PREVIOUS": PREVIOUS,
            "FAKE_TIP": tip, "FAKE_GH_FAIL": "1" if gh_fail else "0",
            "RUNNER_TEMP": str(tmp), "GITHUB_OUTPUT": str(output),
            "GITHUB_REPOSITORY": "ranikun-labs/platform-infra", "GH_TOKEN": "test-token-not-secret",
            "ACCOUNT": ACCOUNT, "REGION": REGION, "REPOSITORY": REPOSITORY, "WORKLOAD": workload,
            "CLUSTER": CLUSTER, "SERVICE": SERVICE, "CONTAINER": CONTAINER, "FAMILY": FAMILY, "IMAGE": IMAGE,
            "TEST_SHA": test_sha, "DEPLOY_REF": deploy_ref, "DB_APPLIED_SHA": db_applied_sha, "MIGRATION_PATH_REGEX": regex,
            "FAKE_TIP_LATE": tip_late or "",
            "DB_APPLIED_SHA_SSM_PARAMETER": ssm_parameter,
            "REQUIRE_CURRENT_DEV_TIP": "true" if require_dev_tip else "false",
            "KEEPALIVE_ORIGIN": keepalive_origin, "KEEPALIVE_ALLOWED_HOSTS": allowed_hosts,
            "FAKE_CURL_RC": str(curl_rc), "FAKE_CURL_CODE": curl_code,
        }
        proc = subprocess.run(["bash", str(script)], env=env, cwd=str(repo or tmp), capture_output=True,
                              text=True, timeout=120)
        calls = (fake / "calls.log").read_text(encoding="utf-8") if (fake / "calls.log").exists() else ""
        mode = outcome = None
        if output.exists():
            emitted = dict(l.split("=", 1) for l in output.read_text(encoding="utf-8").splitlines() if "=" in l)
            mode, outcome = emitted.get("deploy_mode"), emitted.get("deploy_outcome")
        registered = json.loads((fake / "registered.json").read_text(encoding="utf-8")) \
            if (fake / "registered.json").exists() else None
        return {"rc": proc.returncode, "out": proc.stdout, "err": proc.stderr, "calls": calls,
                "mode": mode, "outcome": outcome, "registered": registered}

    @staticmethod
    def updates(calls):
        return [line for line in calls.splitlines() if line.startswith("ecs update-service")]

    @staticmethod
    def writes(calls):
        return [l for l in calls.splitlines() if l.startswith(("ecs update-service", "ecs register-task-definition"))]

    # dormant (desiredCount 0)

    def test_dormant_registers_and_points_service_without_desired_count(self):
        r = self.run_step([IDLE_ZERO, IDLE_ZERO, DORMANT_READY], listing=[BASE, PREVIOUS],
                          tds={BASE: td_doc(tags=[TAG_BASELINE])})
        self.assertEqual(r["rc"], 0, r["err"])
        self.assertIn("Dormant deploy", r["out"])
        self.assertIn("starts on the next wake", r["out"])
        self.assertEqual(r["outcome"], "registered")
        self.assertEqual(r["mode"], "dormant")
        self.assertEqual(self.updates(r["calls"]),
                         [f"ecs update-service --cluster {CLUSTER} --service {SERVICE} --task-definition {CANDIDATE}"])
        self.assertNotIn("--desired-count", r["calls"])

    def test_dormant_candidate_is_built_from_terraform_baseline_with_release_tags(self):
        base_env = [FLYWAY_OFF, {"name": "BASE_MARK", "value": "terraform"}]
        r = self.run_step([IDLE_ZERO, IDLE_ZERO, DORMANT_READY], listing=[PREVIOUS, BASE],
                          tds={BASE: td_doc(env=base_env, tags=[TAG_BASELINE, {"key": "ranikun:env", "value": "dev"}])})
        self.assertEqual(r["rc"], 0, r["err"])
        names = {e["name"] for e in r["registered"]["containerDefinitions"][0]["environment"]}
        self.assertEqual(names, {"SPRING_FLYWAY_ENABLED", "BASE_MARK"})  # previous release-only env is not copied
        self.assertEqual(r["registered"]["containerDefinitions"][0]["image"], IMAGE)
        tags = {t["key"]: t["value"] for t in r["registered"]["tags"]}
        self.assertEqual(tags, {"ranikun:td-source": "release", "ranikun:base-revision": BASE, "ranikun:env": "dev"})

    def test_dormant_zero_desired_with_quick_tunnel_in_base_is_blocked_before_write(self):
        r = self.run_step([IDLE_ZERO], workload="gateway", listing=[BASE],
                          tds={BASE: td_doc(containers=[QUICK_TUNNEL], tags=[TAG_BASELINE])})
        self.assertNotEqual(r["rc"], 0)
        self.assertIn("Gateway release blocked: base task definition", r["err"])
        self.assertEqual(self.writes(r["calls"]), [], r["calls"])

    def test_dormant_wake_during_release_succeeds_without_waiting(self):
        r = self.run_step([IDLE_ZERO, IDLE_ZERO, WOKEN], listing=[BASE], tds={BASE: td_doc(tags=[TAG_BASELINE])})
        self.assertEqual(r["rc"], 0, r["err"])
        self.assertEqual(r["mode"], "woken")
        self.assertEqual(r["outcome"], "woken_unverified")
        self.assertIn("woken during the release; not waiting", r["err"])
        self.assertEqual(len(self.updates(r["calls"])), 1)

    def test_dormant_candidate_not_visible_after_reads_is_blocked(self):
        r = self.run_step([IDLE_ZERO], listing=[BASE], tds={BASE: td_doc(tags=[TAG_BASELINE])})
        self.assertNotEqual(r["rc"], 0)
        self.assertIn("is not the service revision at desiredCount 0 after update", r["err"])
        self.assertEqual(len(self.updates(r["calls"])), 1)

    # base revision selection

    def test_base_is_newest_terraform_tagged_revision_not_release_or_other_family(self):
        other_family = f"arn:aws:ecs:{REGION}:{ACCOUNT}:task-definition/{FAMILY}-2:9"
        r = self.run_step([IDLE_ZERO, IDLE_ZERO, DORMANT_READY], listing=[PREVIOUS, BASE, other_family],
                          tds={BASE: td_doc(env=[FLYWAY_OFF, {"name": "BASE_MARK", "value": "terraform"}],
                                            tags=[TAG_BASELINE])})
        self.assertEqual(r["rc"], 0, r["err"])
        self.assertIn(f"Base revision: {BASE}", r["out"])
        self.assertNotIn("WARNING", r["err"])
        self.assertNotIn("::warning", r["out"])

    def test_no_tagged_baseline_falls_back_to_current_revision_with_warning(self):
        r = self.run_step([IDLE_ZERO, IDLE_ZERO, DORMANT_READY], listing=[PREVIOUS])
        self.assertEqual(r["rc"], 0, r["err"])
        self.assertIn("::warning title=No tagged baseline::", r["out"])
        names = {e["name"] for e in r["registered"]["containerDefinitions"][0]["environment"]}
        self.assertIn("STALE_RELEASE_ONLY", names)  # fallback copies the current revision
        tags = {t["key"]: t["value"] for t in r["registered"]["tags"]}
        self.assertEqual(tags["ranikun:base-revision"], PREVIOUS)

    def test_base_describe_failure_fails_closed_without_write(self):
        # ECS read error (e.g. missing IAM) must not fall back silently.
        r = self.run_step([IDLE_ZERO], listing=[BASE], tds={})
        self.assertNotEqual(r["rc"], 0)
        self.assertEqual(self.writes(r["calls"]), [], r["calls"])

    # live (desiredCount > 0)

    def test_live_success_updates_once_to_candidate_without_desired_count(self):
        r = self.run_step([IDLE, IDLE, READY], listing=[BASE], tds={BASE: td_doc(tags=[TAG_BASELINE])})
        self.assertEqual(r["rc"], 0, r["err"])
        self.assertIn(f"Deployment completed: {CANDIDATE}", r["out"])
        self.assertEqual(r["mode"], "live")
        self.assertEqual(r["outcome"], "deployed")
        self.assertEqual(self.updates(r["calls"]),
                         [f"ecs update-service --cluster {CLUSTER} --service {SERVICE} --task-definition {CANDIDATE}"])

    def test_external_scale_to_zero_during_release_skips_restore(self):
        r = self.run_step([IDLE, IDLE, EXTERNAL_ZERO])
        self.assertNotEqual(r["rc"], 0)
        self.assertIn("service changed externally, so rollback was skipped", r["err"])
        self.assertEqual(len(self.updates(r["calls"])), 1, r["calls"])

    def test_failed_candidate_restores_previous_once(self):
        r = self.run_step([IDLE, IDLE, CAND_FAILED], after_restore=RESTORED)
        self.assertNotEqual(r["rc"], 0)
        self.assertIn("Deploy blocked: candidate", r["err"])
        self.assertIn("Rollback stabilized on " + PREVIOUS, r["err"])
        restores = [u for u in self.updates(r["calls"]) if f"--task-definition {PREVIOUS}" in u]
        self.assertEqual(restores, [f"ecs update-service --cluster {CLUSTER} --service {SERVICE} --task-definition {PREVIOUS}"], r["calls"])

    def test_running_not_equal_desired_is_blocked_with_no_write(self):
        r = self.run_step([svc(2, PREVIOUS, 1, 0, [dep("dep-0", PREVIOUS)])])
        self.assertNotEqual(r["rc"], 0)
        self.assertIn("Deploy blocked: service must be ACTIVE with desiredCount > 0", r["err"])
        self.assertEqual(self.writes(r["calls"]), [], r["calls"])

    # stale-commit gate

    def test_tip_mismatch_skips_with_notice_and_no_aws_call(self):
        r = self.run_step([IDLE_ZERO], deploy_ref="main", tip=OTHER_SHA)
        self.assertEqual(r["rc"], 0, r["err"])
        self.assertIn("superseded by newer commit", r["out"])
        self.assertEqual(r["mode"], "skipped")
        self.assertEqual(r["outcome"], "superseded")
        self.assertEqual(r["calls"], "")

    def test_tip_match_proceeds(self):
        r = self.run_step([IDLE_ZERO, IDLE_ZERO, DORMANT_READY], deploy_ref="main", tip=TEST_SHA,
                          listing=[BASE], tds={BASE: td_doc(tags=[TAG_BASELINE])})
        self.assertEqual(r["rc"], 0, r["err"])
        self.assertEqual(r["mode"], "dormant")

    def test_tip_read_failure_fails_closed_with_no_aws_call(self):
        r = self.run_step([IDLE_ZERO], deploy_ref="main", gh_fail=True)
        self.assertNotEqual(r["rc"], 0)
        self.assertIn("unable to read the current tip of main", r["err"])
        self.assertEqual(r["calls"], "")

    def test_empty_deploy_ref_keeps_old_callers_working(self):
        r = self.run_step([IDLE_ZERO, IDLE_ZERO, DORMANT_READY], listing=[BASE], tds={BASE: td_doc(tags=[TAG_BASELINE])})
        self.assertEqual(r["rc"], 0, r["err"])
        self.assertIn("Stale-commit check is off", r["out"])

    def test_require_current_dev_tip_maps_to_dev_when_deploy_ref_empty(self):
        r = self.run_step([IDLE_ZERO], require_dev_tip=True, tip=OTHER_SHA)
        self.assertEqual(r["rc"], 0, r["err"])
        self.assertIn("superseded by newer commit (dev is at", r["out"])
        self.assertEqual(r["calls"], "")

    def test_explicit_deploy_ref_takes_precedence_over_require_flag(self):
        r = self.run_step([IDLE_ZERO], deploy_ref="main", require_dev_tip=True, tip=OTHER_SHA)
        self.assertIn("superseded by newer commit (main is at", r["out"])

    def test_malformed_test_sha_is_blocked(self):
        r = self.run_step([IDLE_ZERO], test_sha="main")
        self.assertNotEqual(r["rc"], 0)
        self.assertIn("test_sha must be a full commit SHA", r["err"])

    # DB migration gate (real git history)

    def migration_repo(self, test_files):
        return make_repo({"README.md": "x\n", "db/migration/V1__init.sql": "create table a(id int);\n"},
                         test_files)

    def test_migration_change_skips_deploy_with_notice(self):
        repo, base, test = self.migration_repo({"db/migration/V2__add_b.sql": "create table b(id int);\n"})
        r = self.run_step([IDLE_ZERO], repo=repo, test_sha=test, db_applied_sha=base, regex="^db/migration/")
        self.assertEqual(r["rc"], 0, r["err"])
        self.assertIn("DB migration changed — run migration manually then re-run deploy", r["out"])
        self.assertEqual(r["mode"], "skipped")
        self.assertEqual(r["outcome"], "blocked_migration")
        self.assertEqual(r["calls"], "")

    def test_non_migration_change_proceeds(self):
        repo, base, test = self.migration_repo({"src/app.txt": "feature\n"})
        r = self.run_step([IDLE_ZERO, IDLE_ZERO, DORMANT_READY], repo=repo, test_sha=test, db_applied_sha=base,
                          regex="^db/migration/", listing=[BASE], tds={BASE: td_doc(tags=[TAG_BASELINE])})
        self.assertEqual(r["rc"], 0, r["err"])
        self.assertEqual(r["mode"], "dormant")

    def test_unknown_applied_sha_with_gate_on_skips(self):
        for applied in ("", ZERO_SHA, OTHER_SHA):
            with self.subTest(applied=applied):
                repo, _, test = self.migration_repo({"src/app.txt": "feature\n"})
                r = self.run_step([IDLE_ZERO], repo=repo, test_sha=test, db_applied_sha=applied, regex="^db/migration/")
                self.assertEqual(r["rc"], 0, r["err"])
                self.assertIn("DB migration changed — run migration manually then re-run deploy", r["out"])
                self.assertEqual(r["calls"], "")

    def test_gate_off_ignores_base_sha(self):
        r = self.run_step([IDLE_ZERO, IDLE_ZERO, DORMANT_READY], db_applied_sha="", regex="",
                          listing=[BASE], tds={BASE: td_doc(tags=[TAG_BASELINE])})
        self.assertEqual(r["rc"], 0, r["err"])
        self.assertEqual(r["mode"], "dormant")

    def test_invalid_migration_regex_is_blocked_not_treated_as_no_match(self):
        repo, base, test = self.migration_repo({"src/app.txt": "feature\n"})
        r = self.run_step([IDLE_ZERO], repo=repo, test_sha=test, db_applied_sha=base, regex="(")
        self.assertNotEqual(r["rc"], 0)
        self.assertIn("migration_path_regex is not a valid extended regular expression", r["err"])
        self.assertEqual(r["calls"], "")

    # SSM applied-SHA source (RPL-387 W4). SSM is the single source when db_applied_sha_ssm_parameter is set.

    SSM_PARAM = "/ranikun/dev/carelog/db-applied-sha"

    def test_ssm_happy_path_reads_sha_and_deploys(self):
        repo, base, test = self.migration_repo({"src/app.txt": "feature\n"})
        r = self.run_step([IDLE_ZERO, IDLE_ZERO, DORMANT_READY], repo=repo, test_sha=test, regex="^db/migration/",
                          ssm_parameter=self.SSM_PARAM, ssm={"value": base}, listing=[BASE],
                          tds={BASE: td_doc(tags=[TAG_BASELINE])})
        self.assertEqual(r["rc"], 0, r["err"])
        self.assertEqual(r["mode"], "dormant")
        self.assertIn(f"ssm get-parameter --name {self.SSM_PARAM}", r["calls"])

    def test_ssm_applied_sha_behind_migration_change_skips_with_notice(self):
        repo, base, test = self.migration_repo({"db/migration/V2__add_b.sql": "create table b(id int);\n"})
        r = self.run_step([IDLE_ZERO], repo=repo, test_sha=test, regex="^db/migration/",
                          ssm_parameter=self.SSM_PARAM, ssm={"value": base})
        self.assertEqual(r["rc"], 0, r["err"])
        self.assertIn("DB migration changed — run migration manually then re-run deploy", r["out"])
        self.assertEqual(r["mode"], "skipped")
        self.assertEqual(r["outcome"], "blocked_migration")
        self.assertEqual(self.writes(r["calls"]), [])

    def test_ssm_source_wins_over_legacy_input(self):
        # OTHER_SHA is not in the repository, so the legacy input alone would skip. The SSM value proves the gate.
        repo, base, test = self.migration_repo({"src/app.txt": "feature\n"})
        r = self.run_step([IDLE_ZERO, IDLE_ZERO, DORMANT_READY], repo=repo, test_sha=test, db_applied_sha=OTHER_SHA,
                          regex="^db/migration/", ssm_parameter=self.SSM_PARAM, ssm={"value": base},
                          listing=[BASE], tds={BASE: td_doc(tags=[TAG_BASELINE])})
        self.assertEqual(r["rc"], 0, r["err"])
        self.assertEqual(r["mode"], "dormant")

    def test_ssm_read_failure_blocks_without_any_write(self):
        repo, base, test = self.migration_repo({"src/app.txt": "feature\n"})
        r = self.run_step([IDLE_ZERO], repo=repo, test_sha=test, regex="^db/migration/",
                          ssm_parameter=self.SSM_PARAM, ssm={"value": base, "fail": True})
        self.assertNotEqual(r["rc"], 0)
        self.assertIn("unable to read the applied DB SHA from SSM", r["err"])
        self.assertEqual(self.writes(r["calls"]), [])
        self.assertIsNone(r["mode"])

    def test_ssm_placeholder_empty_zero_or_non_sha_blocks_fail_closed(self):
        repo, base, test = self.migration_repo({"src/app.txt": "feature\n"})
        for value in ("PLACEHOLDER-SEED-REQUIRED", "", ZERO_SHA, "abc123", base.upper()):
            with self.subTest(value=value):
                r = self.run_step([IDLE_ZERO], repo=repo, test_sha=test, regex="^db/migration/",
                                  ssm_parameter=self.SSM_PARAM, ssm={"value": value})
                self.assertNotEqual(r["rc"], 0)
                self.assertIn("is a placeholder, empty, all-zero or not a full commit SHA", r["err"])
                self.assertEqual(self.writes(r["calls"]), [])
                self.assertIsNone(r["mode"])

    def test_ssm_parameter_name_with_bad_characters_blocks_before_any_read(self):
        repo, base, test = self.migration_repo({"src/app.txt": "feature\n"})
        r = self.run_step([IDLE_ZERO], repo=repo, test_sha=test, regex="^db/migration/",
                          ssm_parameter="carelog;rm", ssm={"value": base})
        self.assertNotEqual(r["rc"], 0)
        self.assertIn("db_applied_sha_ssm_parameter has an invalid format", r["err"])
        self.assertNotIn("ssm get-parameter", r["calls"])

    def test_ssm_not_read_when_migration_gate_is_off(self):
        # The gate is the only consumer, so a broken parameter must not block a deploy that never reads it.
        r = self.run_step([IDLE_ZERO, IDLE_ZERO, DORMANT_READY], regex="", ssm_parameter=self.SSM_PARAM,
                          ssm={"value": "", "fail": True}, listing=[BASE], tds={BASE: td_doc(tags=[TAG_BASELINE])})
        self.assertEqual(r["rc"], 0, r["err"])
        self.assertEqual(r["mode"], "dormant")
        self.assertNotIn("ssm get-parameter", r["calls"])

    def test_legacy_input_path_is_unchanged_without_ssm_parameter(self):
        repo, base, test = self.migration_repo({"src/app.txt": "feature\n"})
        r = self.run_step([IDLE_ZERO, IDLE_ZERO, DORMANT_READY], repo=repo, test_sha=test, db_applied_sha=base,
                          regex="^db/migration/", listing=[BASE], tds={BASE: td_doc(tags=[TAG_BASELINE])})
        self.assertEqual(r["rc"], 0, r["err"])
        self.assertEqual(r["mode"], "dormant")
        self.assertNotIn("ssm get-parameter", r["calls"])
        r2 = self.run_step([IDLE_ZERO], repo=repo, test_sha=test, db_applied_sha=OTHER_SHA, regex="^db/migration/")
        self.assertEqual(r2["mode"], "skipped")
        self.assertEqual(r2["calls"], "")

    # Codex review regressions (RPL-249 @d01ecb6)

    MIGRATION_HISTORY = (
        {"README.md": "x\n", "db/migration/V1__init.sql": "create table a(id int);\n"},
        {"db/migration/V2__add_b.sql": "create table b(id int);\n"},
        {"src/app.txt": "feature\n"},
    )

    def test_migration_push_then_code_only_push_both_skip(self):
        # A skipped migration push must not let the next code-only push deploy unapplied DDL.
        repo, (applied, migration, code) = make_history(*self.MIGRATION_HISTORY)
        r1 = self.run_step([IDLE_ZERO], repo=repo, test_sha=migration, db_applied_sha=applied, regex="^db/migration/")
        self.assertEqual(r1["mode"], "skipped", r1["err"])
        self.assertEqual(r1["calls"], "")
        r2 = self.run_step([IDLE_ZERO], repo=repo, test_sha=code, db_applied_sha=applied, regex="^db/migration/")
        self.assertEqual(r2["mode"], "skipped", r2["err"])
        self.assertIn("DB migration changed", r2["out"])
        self.assertEqual(r2["calls"], "")

    def test_code_only_push_deploys_once_operator_confirms_migration(self):
        repo, (_, migration, code) = make_history(*self.MIGRATION_HISTORY)
        r = self.run_step([IDLE_ZERO, IDLE_ZERO, DORMANT_READY], repo=repo, test_sha=code, db_applied_sha=migration,
                          regex="^db/migration/", listing=[BASE], tds={BASE: td_doc(tags=[TAG_BASELINE])})
        self.assertEqual(r["rc"], 0, r["err"])
        self.assertEqual(r["mode"], "dormant")

    def test_existing_applied_sha_that_is_not_an_ancestor_skips(self):
        # Codex re-review: an object that exists but is not in test_sha's history must not be used as the diff base.
        repo, (base, code) = make_history(
            {"README.md": "x\n", "db/migration/V1__init.sql": "create table a(id int);\n"},
            {"src/app.txt": "feature\n"},
        )
        subprocess.run(["git", "-C", str(repo), "checkout", "-q", "-b", "side", base], check=True)
        (repo / "src").mkdir(exist_ok=True)
        (repo / "src" / "side.txt").write_text("side\n", encoding="utf-8")
        subprocess.run(["git", "-C", str(repo), "add", "-A"], check=True)
        subprocess.run(["git", "-C", str(repo), "-c", "commit.gpgsign=false", "commit", "-q", "-m", "side"],
                       check=True, env={**os.environ, **GIT_ENV})
        side = subprocess.run(["git", "-C", str(repo), "rev-parse", "HEAD"], check=True,
                              capture_output=True, text=True).stdout.strip()
        subprocess.run(["git", "-C", str(repo), "checkout", "-q", "main"], check=True)
        self.assertNotEqual(side, code)
        r = self.run_step([IDLE_ZERO], repo=repo, test_sha=code, db_applied_sha=side, regex="^db/migration/")
        self.assertEqual(r["mode"], "skipped", r["err"])
        self.assertIn("not an ancestor of test_sha", r["out"])
        self.assertEqual(r["calls"], "")

    def test_tip_moved_during_registration_supersedes_before_dormant_update(self):
        r = self.run_step([IDLE_ZERO, IDLE_ZERO, DORMANT_READY], deploy_ref="main", tip=TEST_SHA, tip_late=OTHER_SHA,
                          listing=[BASE], tds={BASE: td_doc(tags=[TAG_BASELINE])})
        self.assertEqual(r["rc"], 0, r["err"])
        self.assertIn("superseded by newer commit", r["out"])
        self.assertEqual(r["mode"], "skipped")
        self.assertEqual(r["outcome"], "superseded")
        self.assertEqual(self.updates(r["calls"]), [], r["calls"])

    def test_tip_moved_before_live_update_supersedes(self):
        r = self.run_step([IDLE, IDLE, READY], deploy_ref="main", tip=TEST_SHA, tip_late=OTHER_SHA)
        self.assertEqual(r["rc"], 0, r["err"])
        self.assertEqual(r["mode"], "skipped")
        self.assertEqual(self.updates(r["calls"]), [], r["calls"])

    def test_wake_onto_other_revision_fails_closed(self):
        wrong_wake = svc(2, PREVIOUS, 2, 0, [dep("dep-0", PREVIOUS)])
        r = self.run_step([IDLE_ZERO, IDLE_ZERO, wrong_wake], listing=[BASE], tds={BASE: td_doc(tags=[TAG_BASELINE])})
        self.assertNotEqual(r["rc"], 0)
        self.assertIn("woken onto a revision other than candidate", r["err"])
        self.assertIsNone(r["mode"])

    def test_wake_with_candidate_taskdef_but_not_primary_fails_closed(self):
        not_primary = svc(2, CANDIDATE, 0, 0, [dep("dep-0", PREVIOUS)])
        r = self.run_step([IDLE_ZERO, IDLE_ZERO, not_primary], listing=[BASE], tds={BASE: td_doc(tags=[TAG_BASELINE])})
        self.assertNotEqual(r["rc"], 0)
        self.assertIsNone(r["mode"])

    # Mid-release scale-to-zero and keep-alive (RPL-249)

    def curl_calls(self, calls):
        return [l for l in calls.splitlines() if l.startswith("curl ")]

    def test_zero_during_release_with_previous_or_third_revision_is_blocked_without_restore_claim(self):
        for name, zero in (("previous", EXT_ZERO_PREVIOUS), ("third", EXT_ZERO_THIRD)):
            with self.subTest(revision=name):
                r = self.run_step([IDLE, IDLE, zero])
                self.assertNotEqual(r["rc"], 0)
                self.assertIsNone(r["mode"])
                self.assertIn("Deploy blocked: candidate", r["err"])
                self.assertNotIn("Rollback stabilized", r["err"])
                self.assertNotIn("Deploy not verified", r["err"])
                self.assertEqual(len(self.updates(r["calls"])), 1, r["calls"])

    def test_zero_during_release_with_candidate_primary_is_reported_as_not_verified(self):
        r = self.run_step([IDLE, IDLE, EXTERNAL_ZERO])
        self.assertNotEqual(r["rc"], 0)
        self.assertIsNone(r["mode"])  # never reported as live
        self.assertIn("Deploy not verified: candidate", r["err"])
        self.assertIn("applies on the next wake", r["err"])
        self.assertNotIn("Deployment completed", r["out"])

    def test_zero_during_rollback_never_claims_restored(self):
        r = self.run_step([IDLE, IDLE, CAND_FAILED], after_restore=RESTORED_ZERO)
        self.assertNotEqual(r["rc"], 0)
        self.assertIn("Rollback target " + PREVIOUS + " is PRIMARY at desiredCount 0", r["err"])
        self.assertNotIn("Rollback stabilized", r["err"])
        self.assertIsNone(r["mode"])

    def test_keepalive_first_call_is_after_live_decision_and_before_register(self):
        r = self.run_step([IDLE, IDLE, READY], keepalive_origin=KEEPALIVE_ORIGIN)
        self.assertEqual(r["rc"], 0, r["err"])
        lines = r["calls"].splitlines()
        first_curl = next(i for i, l in enumerate(lines) if l.startswith("curl "))
        register = next(i for i, l in enumerate(lines) if l.startswith("aws ecs register-task-definition") or l.startswith("ecs register-task-definition"))
        self.assertLess(first_curl, register, r["calls"])
        self.assertTrue(any(l.startswith("ecs describe-services") for l in lines[:first_curl]), r["calls"])

    def test_keepalive_before_register_is_present(self):
        # Exactly one ping lies between the live decision and the register call (the pre-register ping).
        r = self.run_step([IDLE, IDLE, READY], keepalive_origin=KEEPALIVE_ORIGIN)
        lines = r["calls"].splitlines()
        register = next(i for i, l in enumerate(lines) if l.startswith("ecs register-task-definition"))
        before = [l for l in lines[:register] if l.startswith("curl ")]
        self.assertGreaterEqual(len(before), 2, r["calls"])

    def test_keepalive_non_401_status_logs_one_warning_line_and_does_not_fail(self):
        r = self.run_step([IDLE, IDLE, READY], keepalive_origin=KEEPALIVE_ORIGIN, curl_code="503")
        self.assertEqual(r["rc"], 0, r["err"])
        self.assertEqual(r["mode"], "live")
        self.assertIn("::warning title=Keep-alive::status 503 (expected 401)", r["out"])
        self.assertNotIn(KEEPALIVE_HOST, r["out"] + r["err"])  # the address is never printed

    def test_keepalive_401_logs_no_warning(self):
        r = self.run_step([IDLE, IDLE, READY], keepalive_origin=KEEPALIVE_ORIGIN, curl_code="401")
        self.assertEqual(r["rc"], 0, r["err"])
        self.assertNotIn("::warning title=Keep-alive", r["out"])

    def test_keepalive_disabled_when_origin_empty(self):
        r = self.run_step([IDLE, IDLE, READY], keepalive_origin="")
        self.assertEqual(r["rc"], 0, r["err"])
        self.assertEqual(self.curl_calls(r["calls"]), [])

    def test_keepalive_never_runs_in_dormant_mode(self):
        r = self.run_step([IDLE_ZERO, IDLE_ZERO, DORMANT_READY], listing=[BASE], tds={BASE: td_doc(tags=[TAG_BASELINE])},
                          keepalive_origin=KEEPALIVE_ORIGIN)
        self.assertEqual(r["rc"], 0, r["err"])
        self.assertEqual(r["mode"], "dormant")
        self.assertEqual(self.curl_calls(r["calls"]), [])

    def test_keepalive_live_sends_one_unauthenticated_get_to_allowed_origin(self):
        r = self.run_step([IDLE, IDLE, READY], keepalive_origin=KEEPALIVE_ORIGIN)
        self.assertEqual(r["rc"], 0, r["err"])
        self.assertEqual(r["mode"], "live")
        calls = self.curl_calls(r["calls"])
        self.assertGreaterEqual(len(calls), 2, calls)
        for call in calls:
            args = call.split()[1:]
            self.assertEqual(args[0], "-q")
            self.assertEqual(args[-1], KEEPALIVE_ORIGIN + KEEPALIVE_PATH)
            self.assertIn("--proto", args)
            self.assertIn("--max-redirs", args)
            self.assertIn("--connect-timeout", args)
            self.assertEqual(args[args.index("--connect-timeout") + 1], "2")
            self.assertEqual(args[args.index("--max-time") + 1], "3")
            for forbidden in ("-H", "--header", "-b", "--cookie", "-d", "--data", "-X", "--request", "-u", "--user"):
                self.assertNotIn(forbidden, args)
            self.assertNotIn("Authorization", call)

    def test_keepalive_path_is_a_protected_constant(self):
        wf = WORKFLOW.read_text(encoding="utf-8")
        self.assertIn('"${KEEPALIVE_ORIGIN}/api/v1/users/customers"', wf)
        self.assertNotIn("/api/v1/auth/", step_text())

    def test_keepalive_continues_during_rollback_wait(self):
        # Live loop pings at iteration 0, then the rollback stabilize loop pings at its iteration 0: at least two.
        r = self.run_step([IDLE, IDLE, CAND_FAILED], after_restore=RESTORED_ZERO, keepalive_origin=KEEPALIVE_ORIGIN)
        self.assertNotEqual(r["rc"], 0)
        self.assertGreaterEqual(len(self.curl_calls(r["calls"])), 2, r["calls"])

    def test_candidate_primary_at_zero_states_no_restore_in_precise_words(self):
        r = self.run_step([IDLE, IDLE, EXTERNAL_ZERO])
        self.assertIn("Candidate " + CANDIDATE + " is PRIMARY at desiredCount 0. This run did not change desiredCount", r["err"])
        self.assertIn("service changed externally, so rollback was skipped", r["err"])
        self.assertNotIn("Rollback stabilized", r["err"])

    def test_keepalive_is_bounded_by_the_wait_loop(self):
        # Wait loop: 120 iterations, one ping per 6 iterations = 20. A timed-out wait then rolls back, and the
        # rollback stabilize loop (60 iterations) pings once per 6 = 10. Total bound: 30.
        queue = [IDLE, IDLE] + [WOKEN] * 130 + [READY]
        r = self.run_step(queue, keepalive_origin=KEEPALIVE_ORIGIN)
        self.assertLessEqual(len(self.curl_calls(r["calls"])), 32, r["calls"])

    def test_keepalive_request_failure_does_not_fail_the_deploy(self):
        r = self.run_step([IDLE, IDLE, READY], keepalive_origin=KEEPALIVE_ORIGIN, curl_rc=7)
        self.assertEqual(r["rc"], 0, r["err"])
        self.assertEqual(r["mode"], "live")

    def test_invalid_keepalive_origin_is_blocked_before_any_write(self):
        bad = ["http://" + KEEPALIVE_HOST, KEEPALIVE_ORIGIN + "/", KEEPALIVE_ORIGIN + ":8443",
               "https://user@" + KEEPALIVE_HOST, "https://evil.example.invalid", "https://" + KEEPALIVE_HOST + "?x=1",
               "https://" + KEEPALIVE_HOST.upper()]
        for origin in bad:
            with self.subTest(origin=origin):
                r = self.run_step([IDLE, IDLE, READY], keepalive_origin=origin)
                self.assertNotEqual(r["rc"], 0)
                self.assertEqual(self.writes(r["calls"]), [], r["calls"])
                self.assertEqual(self.curl_calls(r["calls"]), [])

    def test_keepalive_host_outside_allow_list_is_blocked(self):
        r = self.run_step([IDLE, IDLE, READY], keepalive_origin=KEEPALIVE_ORIGIN, allowed_hosts="other.example.invalid")
        self.assertNotEqual(r["rc"], 0)
        self.assertIn("not in the allow-list", r["err"])
        self.assertEqual(self.writes(r["calls"]), [])

    def test_keepalive_input_is_optional_and_defaults_to_empty(self):
        wf = WORKFLOW.read_text(encoding="utf-8")
        self.assertRegex(wf, r"      gateway_keepalive_origin:\n(?:        .*\n)*?        default: ''\n")
        self.assertIn("KEEPALIVE_ORIGIN: ${{ inputs.gateway_keepalive_origin }}", wf)


if __name__ == "__main__":
    unittest.main()
