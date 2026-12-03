"""Contract and behavior tests for the "Register and deploy image" step in .github/workflows/dev-ecs-release.yml.

- desiredCount > 0 path: the develop rollback function is kept verbatim (fixtures/dev-ecs-release-base-rollback.sh),
  restores the revision only, and keeps the base wait loop. Only reason messages were added to its guards.
- desiredCount 0 path: a separate block with its own EXIT trap. Ownership is decided by PRIMARY deployment id, and
  writes happen only after a fresh read shows our id. Every AWS call is bounded by the phase deadline.
- Behavior: the step is extracted from the workflow and run under bash with a stub aws (scripted describe responses,
  failing or lost update calls, describe errors, SIGTERM). Budgets are injected into a copy of the script by replacing
  the fixed constants. The workflow itself has no budget overrides. jq runs for real.

Run: python3 -m unittest scripts/tests/test_dev_ecs_release_zero_desired.py
"""

import json
import os
import re
import shutil
import signal
import subprocess
import tempfile
import time
import unittest
from pathlib import Path

REPO = Path(__file__).resolve().parents[2]
WORKFLOW = REPO / ".github" / "workflows" / "dev-ecs-release.yml"
BASE_ROLLBACK = (REPO / "scripts" / "tests" / "fixtures" / "dev-ecs-release-base-rollback.sh").read_text(encoding="utf-8")

ACCOUNT = "111122223333"
REGION = "ap-northeast-2"
CLUSTER = "example-dev-cluster"
SERVICE = "example-dev-core"
CONTAINER = "core"
FAMILY = "example-dev-core"
REPOSITORY = "example-dev-core"
IMAGE = f"{ACCOUNT}.dkr.ecr.{REGION}.amazonaws.com/{REPOSITORY}@sha256:{'a' * 64}"
PREVIOUS = f"arn:aws:ecs:{REGION}:{ACCOUNT}:task-definition/{FAMILY}:5"
CANDIDATE = f"arn:aws:ecs:{REGION}:{ACCOUNT}:task-definition/{FAMILY}:6"
FOREIGN = f"arn:aws:ecs:{REGION}:{ACCOUNT}:task-definition/{FAMILY}:9"
SERVICE_ARN = f"arn:aws:ecs:{REGION}:{ACCOUNT}:service/{CLUSTER}/{SERVICE}"
DEP_INIT, DEP_OURS, DEP_RESTORE = "dep-0", "dep-1", "dep-2"  # the stub numbers update responses dep-1, dep-2, ...
BUDGETS = {"ZERO_UP_BUDGET": 3, "ZERO_DOWN_BUDGET": 3, "ZERO_ROLLBACK_BUDGET": 3, "ZERO_READ_LAG": 2}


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


def dep(dep_id, td, rollout="COMPLETED", status="PRIMARY"):
    return {"id": dep_id, "status": status, "taskDefinition": td, "rolloutState": rollout}


def svc(desired, td, running, pending, deployments, status="ACTIVE"):
    return {"failures": [], "services": [{
        "status": status, "serviceArn": SERVICE_ARN, "taskDefinition": td, "desiredCount": desired,
        "runningCount": running, "pendingCount": pending, "deployments": deployments}]}


IDLE = svc(0, PREVIOUS, 0, 0, [dep(DEP_INIT, PREVIOUS)])
RESTORED = svc(0, PREVIOUS, 0, 0, [dep(DEP_RESTORE, PREVIOUS)])
CAND_STARTING = svc(1, CANDIDATE, 0, 1, [dep(DEP_OURS, CANDIDATE, "IN_PROGRESS")])
CAND_READY = svc(1, CANDIDATE, 1, 0, [dep(DEP_OURS, CANDIDATE)])
CAND_FAILED = svc(1, CANDIDATE, 0, 1, [dep(DEP_OURS, CANDIDATE, "FAILED")])
CAND_DOWN_RUNNING = svc(0, CANDIDATE, 1, 0, [dep(DEP_OURS, CANDIDATE)])
CAND_DOWN_DONE = svc(0, CANDIDATE, 0, 0, [dep(DEP_OURS, CANDIDATE)])
CAND_DOWN_FAILED = svc(0, CANDIDATE, 0, 0, [dep(DEP_OURS, CANDIDATE, "FAILED")])
FOREIGN_STATE = svc(1, FOREIGN, 0, 1, [dep("dep-7", FOREIGN, "IN_PROGRESS")])
SAME_TD_OTHER_DEP = svc(1, CANDIDATE, 0, 1, [dep("dep-7", CANDIDATE, "IN_PROGRESS")])
NORMAL_IDLE = svc(2, PREVIOUS, 2, 0, [dep(DEP_INIT, PREVIOUS)])
NORMAL_READY = svc(2, CANDIDATE, 2, 0, [dep(DEP_OURS, CANDIDATE)])
NORMAL_EXTERNAL_ZERO = svc(0, CANDIDATE, 0, 0, [dep(DEP_OURS, CANDIDATE, "IN_PROGRESS")])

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

if args[:2] == ["ecs", "describe-services"]:
    n = bump("describe.count")
    calls = open(os.path.join(d, "calls.log")).read()
    after = os.path.join(d, "after_restore.json")
    if os.path.exists(after) and f"--task-definition {os.environ['FAKE_PREVIOUS']} --desired-count 0" in calls:
        print(open(after).read())
    else:
        queue = json.load(open(os.path.join(d, "describe.json")))
        item = queue[min(n, len(queue) - 1)]
        if item == "__ERROR__":
            sys.exit(255)
        print(json.dumps(item))
elif args[:2] == ["ecs", "describe-task-definition"]:
    print(open(os.path.join(d, "task.json")).read())
elif args[:2] == ["ecs", "register-task-definition"]:
    print(os.environ["FAKE_CANDIDATE"])
elif args[:2] == ["ecs", "update-service"]:
    n = bump("update.count") + 1
    fails = {int(x) for x in os.environ.get("FAKE_FAIL_UPDATE", "").split(",") if x}
    if n in fails:
        sys.exit(254)  # the call fails and its response is lost (no output)
    print(json.dumps({"service": {"deployments": [{"id": f"dep-{n}", "status": "PRIMARY"}]}}))
else:
    sys.exit(1)
"""


def build_script(tmp: Path) -> Path:
    text = step_text()
    for name, value in BUDGETS.items():
        pattern = re.compile(rf"^(\s*){name}=\d+$", re.M)
        assert len(pattern.findall(text)) == 1, name
        text = pattern.sub(lambda m: f"{m.group(1)}{name}={value}", text)
    script = tmp / "step.sh"
    script.write_text(text, encoding="utf-8")
    return script


@unittest.skipIf(shutil.which("jq") is None, "jq is required")
class ReleaseStepTest(unittest.TestCase):
    # ---- text contract ---------------------------------------------------------------------------------------------

    def test_normal_path_rollback_is_develop_verbatim(self):
        self.assertIn(BASE_ROLLBACK, step_text())
        self.assertNotIn("--desired-count", BASE_ROLLBACK)  # >0 restore is revision-only, as on develop

    def test_normal_path_wait_loop_is_develop(self):
        text = step_text()
        self.assertIn('for ((i=0; i<120; i++)); do', text)
        self.assertIn("if (( i < 6 )) && jq -e", text)
        self.assertIn('echo "Deployment timed out" >&2\nfalse\n', text)
        self.assertIn('aws ecs update-service --cluster "$CLUSTER" --service "$SERVICE" --task-definition "$candidate" >/dev/null\n', text)

    def test_zero_block_is_separate_and_exits_on_every_path(self):
        text = step_text()
        start = text.index("if (( desired == 0 )); then")
        end = text.index("# Recheck just before update")
        block = text[start:end]
        self.assertTrue(block.rstrip().endswith("fi"))
        self.assertIn("trap zero_cleanup EXIT", block)
        self.assertNotIn("trap rollback ERR", block)
        self.assertNotIn("trap rollback ERR", text[:start])  # the >0 trap is not installed before the zero block
        self.assertNotRegex(block, r"(?<!\bexit )(?<!\$\?)(?<!')\bexit 0\b(?!\s*\n\s*fi)")

    def test_budgets_are_fixed_constants_without_env_overrides(self):
        text = step_text()
        for name, value in (("ZERO_UP_BUDGET", 600), ("ZERO_DOWN_BUDGET", 600), ("ZERO_ROLLBACK_BUDGET", 900), ("ZERO_READ_LAG", 90)):
            self.assertIn(f"{name}={value}", text)
        self.assertNotIn("RELEASE_", text)

    def test_aws_calls_on_zero_path_are_bounded_with_floor(self):
        text = step_text()
        self.assertIn('timeout "$left" aws "$@"', text)
        self.assertIn("(( left >= 30 )) || left=30", text)

    def test_timeouts_leave_room_for_cleanup(self):
        wf = WORKFLOW.read_text(encoding="utf-8")
        step_timeout = int(re.search(r"- name: Register and deploy image\n\s+timeout-minutes: (\d+)", wf).group(1))
        job_timeout = int(re.search(r"deploy:\n(?:.*\n)*?    timeout-minutes: (\d+)\n", wf).group(1))
        self.assertGreaterEqual(step_timeout, 40)  # up 600s + down 600s + rollback 900s worst case
        self.assertLessEqual(step_timeout, job_timeout)

    def test_guards_print_reason_before_failing(self):
        text = step_text()
        for message in (
            "Deploy blocked: release config (account, cluster, service, container, family, repository) is missing or malformed",
            "Deploy blocked: image must be the immutable ECR digest reference",
            "Deploy blocked: aws ecs describe-services failed",
            "Deploy blocked: service description has no readable desiredCount",
            "Deploy blocked: desiredCount '$desired' is not a non-negative integer",
            "Deploy blocked: service must be ACTIVE with one COMPLETED PRIMARY deployment",
            "Deploy blocked: desiredCount 0 path requires an ACTIVE service",
            "Deploy blocked: describe-task-definition failed for previous revision",
            "Deploy blocked: previous revision $previous does not match",
            "Gateway release blocked: previous revision",
            "Deploy blocked: active container must explicitly set SPRING_FLYWAY_ENABLED=false",
            "Deploy blocked: register-task-definition failed",
            "Deploy blocked: register-task-definition returned an unexpected ARN",
            "Deploy blocked: service changed between the first check and the recheck",
            "Deployment failed: candidate $candidate is not the PRIMARY revision",
            "Deploy aborted: another release took over before update",
            "MANUAL ACTION REQUIRED: ownership unconfirmed",
            "MANUAL ACTION REQUIRED: set $SERVICE",
        ):
            self.assertIn(message, text, message)
        lines = text.splitlines()
        for n, line in enumerate(lines):
            if re.search(r"\bexit 1\b", line) and "echo" not in line:
                window = " ".join(lines[max(0, n - 3):n + 1])
                self.assertRegex(window, r'echo "', f"line {n + 1} exits without a reason: {line}")

    def test_quick_tunnel_and_flyway_guards_before_first_write(self):
        text = step_text()
        first_write = text.index("zero_attempted=true") if "zero_attempted=true" in text else text.index("attempted=true\n")
        self.assertLess(text.index("quick_tunnel_filter='"), first_write)
        self.assertLess(text.index("SPRING_FLYWAY_ENABLED=false without a secret"), first_write)

    # ---- behavior --------------------------------------------------------------------------------------------------

    def run_step(self, queue, *, previous_task=None, fail_updates="", after_restore=None, budgets=None,
                 signal_after_describes=None):
        tmp = Path(tempfile.mkdtemp())
        self.addCleanup(shutil.rmtree, tmp, ignore_errors=True)
        bin_dir = tmp / "bin"
        bin_dir.mkdir()
        fake = tmp / "fake"
        fake.mkdir()
        (bin_dir / "aws").write_text(AWS_STUB, encoding="utf-8")
        (bin_dir / "sleep").write_text("#!/bin/sh\nexit 0\n", encoding="utf-8")
        for name in ("aws", "sleep"):
            (bin_dir / name).chmod(0o755)
        (fake / "describe.json").write_text(json.dumps(queue), encoding="utf-8")
        if after_restore is not None:
            (fake / "after_restore.json").write_text(json.dumps(after_restore), encoding="utf-8")
        (fake / "task.json").write_text(json.dumps(previous_task or {"taskDefinition": {
            "family": FAMILY,
            "containerDefinitions": [{
                "name": CONTAINER,
                "image": f"{ACCOUNT}.dkr.ecr.{REGION}.amazonaws.com/{REPOSITORY}:old",
                "environment": [{"name": "SPRING_FLYWAY_ENABLED", "value": "false"}],
            }],
        }}), encoding="utf-8")
        script = build_script(tmp)
        if budgets:
            text = script.read_text(encoding="utf-8")
            for name, value in budgets.items():
                text = re.sub(rf"^(\s*){name}=\d+$", lambda m: f"{m.group(1)}{name}={value}", text, flags=re.M)
            script.write_text(text, encoding="utf-8")
        env = {
            "PATH": f"{bin_dir}:{os.environ['PATH']}",
            "FAKE_DIR": str(fake), "FAKE_CANDIDATE": CANDIDATE, "FAKE_PREVIOUS": PREVIOUS,
            "FAKE_FAIL_UPDATE": fail_updates, "RUNNER_TEMP": str(tmp),
            "ACCOUNT": ACCOUNT, "REGION": REGION, "REPOSITORY": REPOSITORY, "WORKLOAD": "core",
            "CLUSTER": CLUSTER, "SERVICE": SERVICE, "CONTAINER": CONTAINER, "FAMILY": FAMILY, "IMAGE": IMAGE,
        }
        proc = subprocess.Popen(["bash", str(script)], env=env, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
        if signal_after_describes is not None:
            count_file = fake / "describe.count"
            deadline = time.time() + 30
            while time.time() < deadline:
                if count_file.exists() and int(count_file.read_text()) >= signal_after_describes:
                    break
                time.sleep(0.02)
            proc.send_signal(signal.SIGTERM)
        stdout, stderr = proc.communicate(timeout=120)
        calls = (fake / "calls.log").read_text(encoding="utf-8") if (fake / "calls.log").exists() else ""
        return proc.returncode, stdout, stderr, calls

    @staticmethod
    def updates(calls):
        return [line for line in calls.splitlines() if line.startswith("ecs update-service")]

    @staticmethod
    def restores(calls):
        return [u for u in ReleaseStepTest.updates(calls) if f"--task-definition {PREVIOUS}" in u]

    def test_zero_success_one_up_one_down(self):
        queue = [IDLE, IDLE, CAND_STARTING, CAND_READY, CAND_READY, CAND_DOWN_RUNNING, CAND_DOWN_DONE]
        rc, out, err, calls = self.run_step(queue)
        self.assertEqual(rc, 0, err)
        self.assertIn("Zero-desired release completed", out)
        ups = self.updates(calls)
        self.assertEqual(len(ups), 2, calls)
        self.assertIn(f"--task-definition {CANDIDATE} --desired-count 1", ups[0])
        self.assertIn("--desired-count 0", ups[1])

    def test_lost_update_response_then_candidate_appears_late_no_write_manual(self):
        queue = [IDLE, IDLE, IDLE, IDLE, CAND_STARTING]
        rc, _, err, calls = self.run_step(queue, fail_updates="1")
        self.assertNotEqual(rc, 0)
        self.assertIn("MANUAL ACTION REQUIRED: ownership unconfirmed for candidate", err)
        self.assertIn(f"candidate {CANDIDATE}", err)
        self.assertIn(f"previous {PREVIOUS}", err)
        self.assertEqual(len(self.updates(calls)), 1, calls)  # only the lost update; no restore write
        self.assertEqual(self.restores(calls), [], calls)

    def test_lost_update_response_service_never_moves_is_not_treated_as_restored(self):
        rc, _, err, calls = self.run_step([IDLE], fail_updates="1")
        self.assertNotEqual(rc, 0)
        self.assertIn("update-service result was unknown and", err)
        self.assertIn("no write was needed", err)
        self.assertNotIn("Rollback stabilized", err)
        self.assertEqual(len(self.updates(calls)), 1, calls)

    def test_same_revision_different_primary_deployment_id_no_write(self):
        queue = [IDLE, IDLE, SAME_TD_OTHER_DEP]
        rc, _, err, calls = self.run_step(queue)
        self.assertNotEqual(rc, 0)
        self.assertIn("Deploy aborted: another release took over during the candidate check", err)
        self.assertIn("not ours", err)
        self.assertEqual(len(self.updates(calls)), 1, calls)
        self.assertEqual(self.restores(calls), [], calls)

    def test_foreign_release_just_before_scale_down_is_not_scaled_down(self):
        queue = [IDLE, IDLE, CAND_STARTING, CAND_READY, FOREIGN_STATE]
        rc, _, err, calls = self.run_step(queue)
        self.assertNotEqual(rc, 0)
        self.assertIn("Deploy aborted: another release took over before scale-down", err)
        self.assertNotIn("--desired-count 0", calls)
        self.assertEqual(len(self.updates(calls)), 1, calls)

    def test_foreign_release_before_initial_update_aborts_without_touching(self):
        rc, _, err, calls = self.run_step([IDLE, FOREIGN_STATE])
        self.assertNotEqual(rc, 0)
        self.assertIn("Deploy aborted: another release took over before update", err)
        self.assertEqual(self.updates(calls), [], calls)

    def test_stale_read_then_visible_succeeds(self):
        queue = [IDLE, IDLE, IDLE, CAND_STARTING, CAND_READY, CAND_READY, CAND_DOWN_DONE]
        rc, out, err, calls = self.run_step(queue, budgets={"ZERO_READ_LAG": 60})
        self.assertEqual(rc, 0, err)
        self.assertIn("Zero-desired release completed", out)
        self.assertEqual(len(self.updates(calls)), 2, calls)

    def test_duplicate_restore_prevented_exactly_one_restore(self):
        queue = [IDLE, IDLE, CAND_FAILED, CAND_FAILED, CAND_FAILED, CAND_FAILED, IDLE, RESTORED]
        rc, _, err, calls = self.run_step(queue, budgets={"ZERO_READ_LAG": 60})
        self.assertNotEqual(rc, 0)
        self.assertIn("candidate rollout reported FAILED", err)
        self.assertEqual(len(self.restores(calls)), 1, calls)
        self.assertIn("Rollback stabilized on", err)

    def test_failed_final_state_on_scale_down_is_nonzero_and_restored_once(self):
        queue = [IDLE, IDLE, CAND_READY, CAND_READY, CAND_DOWN_FAILED, CAND_DOWN_FAILED, RESTORED]
        rc, _, err, calls = self.run_step(queue)
        self.assertNotEqual(rc, 0)
        self.assertIn("Scale-down failed: candidate rollout reported FAILED", err)
        self.assertEqual(len(self.restores(calls)), 1, calls)
        self.assertIn(f"--task-definition {PREVIOUS} --desired-count 0", self.restores(calls)[0])

    def test_term_signal_during_candidate_check_restores_to_zero(self):
        queue = [IDLE, IDLE] + [CAND_STARTING] * 3
        rc, _, err, calls = self.run_step(queue, budgets={"ZERO_UP_BUDGET": 60, "ZERO_ROLLBACK_BUDGET": 30},
                                          after_restore=RESTORED, signal_after_describes=4)
        self.assertEqual(rc, 143, err)
        self.assertIn("Release failed; restoring previous task definition", err)
        self.assertEqual(len(self.restores(calls)), 1, calls)
        self.assertIn("Rollback stabilized on", err)

    def test_describe_error_during_rollback_is_retried_then_restored_once(self):
        queue = [IDLE, IDLE, CAND_STARTING, CAND_FAILED, CAND_FAILED, "__ERROR__", CAND_FAILED, RESTORED]
        rc, _, err, calls = self.run_step(queue)
        self.assertNotEqual(rc, 0)
        self.assertIn("Rollback check: describe-services failed; retrying", err)
        self.assertEqual(len(self.restores(calls)), 1, calls)

    def test_unconfirmed_rollback_prints_manual_action(self):
        rc, _, err, calls = self.run_step([IDLE, IDLE, CAND_FAILED], fail_updates="2,3", budgets={"ZERO_ROLLBACK_BUDGET": 1})
        self.assertNotEqual(rc, 0)
        self.assertIn("MANUAL ACTION REQUIRED: set example-dev-core", err)
        self.assertIn(f"desiredCount 0 with taskDefinition {PREVIOUS}", err)

    # >0 path: behaves as develop

    def test_normal_path_success_keeps_develop_behavior(self):
        rc, out, err, calls = self.run_step([NORMAL_IDLE, NORMAL_IDLE, NORMAL_READY])
        self.assertEqual(rc, 0, err)
        self.assertIn(f"Deployment completed: {CANDIDATE}", out)
        ups = self.updates(calls)
        self.assertEqual(len(ups), 1)
        self.assertNotIn("--desired-count", ups[0])

    def test_normal_path_external_scale_to_zero_restore_has_no_desired_count(self):
        queue = [NORMAL_IDLE, NORMAL_IDLE, NORMAL_EXTERNAL_ZERO]
        rc, _, err, calls = self.run_step(queue)
        self.assertNotEqual(rc, 0)
        self.assertIn("Deployment failed: candidate", err)
        self.assertIn("service changed externally, so rollback was skipped", err)
        for u in self.restores(calls):
            self.assertNotIn("--desired-count", u)
        self.assertEqual(self.restores(calls), [], calls)

    def test_normal_path_running_not_equal_desired_is_blocked_with_reason(self):
        drifting = svc(2, PREVIOUS, 1, 0, [dep(DEP_INIT, PREVIOUS)])
        rc, _, err, calls = self.run_step([drifting])
        self.assertNotEqual(rc, 0)
        self.assertIn("Deploy blocked: service must be ACTIVE with one COMPLETED PRIMARY deployment", err)
        self.assertNotIn("register-task-definition", calls)
        self.assertEqual(self.updates(calls), [], calls)


if __name__ == "__main__":
    unittest.main()
