"""Contract and behavior tests for the "Register and deploy image" step in .github/workflows/dev-ecs-release.yml.

- Text contract: guards print a reason, the desiredCount 0 branch exists, it ends at desiredCount 0, cleanup is
  a single EXIT trap (no ERR trap), and the timeouts leave room for cleanup.
- Behavior: the step is extracted from the workflow text and run under bash with a stub `aws` that returns scripted
  describe-services responses, can fail named update-service calls, and can return an error for a describe call.
  `sleep` is a no-op and the wall-clock budgets are overridden through RELEASE_* env vars. jq runs for real.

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
# Deployment ids: dep-0 is the initial PRIMARY; the stub returns dep-1 for the first update-service call and dep-2
# for the second (the restore), so the expected ids are fixed.
DEP_INIT, DEP_OURS, DEP_RESTORE = "dep-0", "dep-1", "dep-2"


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
    return {
        "failures": [],
        "services": [{
            "status": status,
            "serviceArn": SERVICE_ARN,
            "taskDefinition": td,
            "desiredCount": desired,
            "runningCount": running,
            "pendingCount": pending,
            "deployments": deployments,
        }],
    }


IDLE = svc(0, PREVIOUS, 0, 0, [dep(DEP_INIT, PREVIOUS)])
RESTORED = svc(0, PREVIOUS, 0, 0, [dep(DEP_RESTORE, PREVIOUS)])
CAND_STARTING = svc(1, CANDIDATE, 0, 1, [dep(DEP_OURS, CANDIDATE, "IN_PROGRESS")])
CAND_READY = svc(1, CANDIDATE, 1, 0, [dep(DEP_OURS, CANDIDATE)])
CAND_FAILED = svc(1, CANDIDATE, 0, 1, [dep(DEP_OURS, CANDIDATE, "FAILED")])
CAND_DOWN_RUNNING = svc(0, CANDIDATE, 1, 0, [dep(DEP_OURS, CANDIDATE)])
CAND_DOWN_DONE = svc(0, CANDIDATE, 0, 0, [dep(DEP_OURS, CANDIDATE)])
CAND_DOWN_FAILED = svc(0, CANDIDATE, 0, 0, [dep(DEP_OURS, CANDIDATE, "FAILED")])
FOREIGN_STATE = svc(1, FOREIGN, 0, 1, [dep("dep-7", FOREIGN, "IN_PROGRESS")])
NORMAL_IDLE = svc(2, PREVIOUS, 2, 0, [dep(DEP_INIT, PREVIOUS)])
NORMAL_READY = svc(2, CANDIDATE, 2, 0, [dep(DEP_OURS, CANDIDATE)])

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
    restore_marker = f"--task-definition {os.environ['FAKE_PREVIOUS']} --desired-count 0"
    if os.path.exists(after) and restore_marker in calls:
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
        sys.exit(254)
    print(json.dumps({"service": {"deployments": [{"id": f"dep-{n}", "status": "PRIMARY"}]}}))
else:
    sys.exit(1)
"""

SLEEP_STUB = "#!/bin/sh\nexit 0\n"


@unittest.skipIf(shutil.which("jq") is None, "jq is required")
class ZeroDesiredStepTest(unittest.TestCase):
    # ---- text contract ---------------------------------------------------------------------------------------------

    def test_zero_branch_scales_back_to_zero_and_ends_there(self):
        text = step_text()
        self.assertIn('if [[ "$mode" == zero ]]; then', text)
        self.assertIn('update_args=(--task-definition "$candidate" --desired-count 1)', text)
        self.assertIn('update_service --desired-count 0 >/dev/null', text)
        self.assertIn('.services[0] | .status == "ACTIVE" and .taskDefinition == $candidate and .desiredCount == 0 and', text)
        self.assertIn("Zero-desired release completed", text)

    def test_single_exit_trap_and_no_err_trap(self):
        text = step_text()
        self.assertNotIn("trap rollback ERR", text)
        self.assertNotIn("trap - ERR", text)
        self.assertIn("trap cleanup EXIT", text)
        self.assertIn("trap 'exit 143' TERM", text)
        self.assertIn("trap 'exit 130' INT", text)
        self.assertIn('rolled_back=false', text)
        self.assertIn('if [[ "$done_ok" == true || "$attempted" != true || "$rolled_back" == true ]]; then', text)

    def test_wall_clock_budgets_and_timeouts(self):
        text = step_text()
        self.assertIn("UP_BUDGET=${RELEASE_UP_BUDGET_SECONDS:-600}", text)
        self.assertIn("DOWN_BUDGET=${RELEASE_DOWN_BUDGET_SECONDS:-600}", text)
        self.assertIn("ROLLBACK_BUDGET=${RELEASE_ROLLBACK_BUDGET_SECONDS:-900}", text)
        self.assertIn("while (( SECONDS < up_deadline )); do", text)
        self.assertIn("while (( SECONDS < down_deadline )); do", text)
        wf = WORKFLOW.read_text(encoding="utf-8")
        step_timeout = int(re.search(r"- name: Register and deploy image\n\s+timeout-minutes: (\d+)", wf).group(1))
        job_timeout = int(re.search(r"deploy:\n(?:.*\n)*?    timeout-minutes: (\d+)\n", wf).group(1))
        # Worst case: up 600s + down 600s + rollback 900s = 35 min, plus margin, so cleanup can finish.
        self.assertGreaterEqual(step_timeout, 40)
        self.assertLessEqual(step_timeout, job_timeout)

    def test_ownership_checked_before_each_mutating_call(self):
        text = step_text()
        self.assertIn("precheck_initial\nattempted=true", text)
        self.assertIn('--arg dep "$initial_dep"', text)
        self.assertIn("# Ownership re-read immediately before the scale-down write.", text)
        self.assertIn('classify "$s"\ncase "$CLS" in\n  owned) ;;', text)
        self.assertIn('restore_dep=$(primary_id <<<"$resp")', text)
        self.assertIn("another release took over", text)
        self.assertIn("shared lock", text)  # residual window documented in a comment

    def test_guards_print_reason_before_failing(self):
        text = step_text()
        for message in (
            "Deploy blocked: release config (account, cluster, service, container, family, repository) is missing or malformed",
            "Deploy blocked: image must be the immutable ECR digest reference",
            "Deploy blocked: aws ecs describe-services failed",
            "Deploy blocked: service description has no readable desiredCount",
            "Deploy blocked: desiredCount",
            "Deploy blocked: service must be ACTIVE with one COMPLETED PRIMARY deployment",
            "Deploy blocked: desiredCount 0 path requires an ACTIVE service",
            "Deploy blocked: describe-task-definition failed for previous revision",
            "Deploy blocked: previous revision $previous does not match",
            "Deploy blocked: register-task-definition failed",
            "Deploy blocked: register-task-definition returned an unexpected ARN",
            "Gateway release blocked: previous revision",
            "Deploy blocked: active container must explicitly set SPRING_FLYWAY_ENABLED=false",
            "Deploy blocked: describe-services failed before update",
            "Deployment failed: candidate rollout reported FAILED",
            "Zero-desired release timed out",
            "Deployment timed out",
            "Scale-down to desiredCount 0 timed out",
            "MANUAL ACTION REQUIRED",
        ):
            self.assertIn(message, text, message)
        lines = text.splitlines()
        for n, line in enumerate(lines):
            if re.search(r"\bexit 1\b", line) and "echo" not in line:
                window = " ".join(lines[max(0, n - 3):n + 1])
                self.assertRegex(window, r'echo "', f"line {n + 1} exits without a reason: {line}")

    def test_quick_tunnel_and_flyway_guards_before_both_paths(self):
        text = step_text()
        first_mutation = text.index("precheck_initial\nattempted=true")
        self.assertLess(text.index("quick_tunnel_filter='"), first_mutation)
        self.assertLess(text.index("SPRING_FLYWAY_ENABLED=false without a secret"), first_mutation)
        self.assertLess(text.index('if [[ "$mode" == normal ]]; then'), text.index("quick_tunnel_filter='"))

    # ---- behavior --------------------------------------------------------------------------------------------------

    def run_step(self, queue, *, previous_task=None, fail_updates="", after_restore=None, budgets=None,
                 signal_after_describes=None):
        tmp = tempfile.mkdtemp()
        self.addCleanup(shutil.rmtree, tmp, ignore_errors=True)
        bin_dir = Path(tmp) / "bin"
        bin_dir.mkdir()
        fake = Path(tmp) / "fake"
        fake.mkdir()
        (bin_dir / "aws").write_text(AWS_STUB, encoding="utf-8")
        (bin_dir / "sleep").write_text(SLEEP_STUB, encoding="utf-8")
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
        script = Path(tmp) / "step.sh"
        script.write_text(step_text(), encoding="utf-8")
        budgets = budgets or {}
        env = {
            "PATH": f"{bin_dir}:{os.environ['PATH']}",
            "FAKE_DIR": str(fake),
            "FAKE_CANDIDATE": CANDIDATE,
            "FAKE_PREVIOUS": PREVIOUS,
            "FAKE_FAIL_UPDATE": fail_updates,
            "RUNNER_TEMP": tmp,
            "ACCOUNT": ACCOUNT,
            "REGION": REGION,
            "REPOSITORY": REPOSITORY,
            "WORKLOAD": "core",
            "CLUSTER": CLUSTER,
            "SERVICE": SERVICE,
            "CONTAINER": CONTAINER,
            "FAMILY": FAMILY,
            "IMAGE": IMAGE,
            "RELEASE_UP_BUDGET_SECONDS": str(budgets.get("up", 3)),
            "RELEASE_DOWN_BUDGET_SECONDS": str(budgets.get("down", 3)),
            "RELEASE_ROLLBACK_BUDGET_SECONDS": str(budgets.get("rollback", 3)),
            "RELEASE_STALE_WINDOW_SECONDS": str(budgets.get("stale", 2)),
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

    def test_zero_path_success_one_update_up_one_down(self):
        queue = [IDLE, IDLE, CAND_STARTING, CAND_READY, CAND_READY, CAND_DOWN_RUNNING, CAND_DOWN_DONE]
        rc, out, err, calls = self.run_step(queue)
        self.assertEqual(rc, 0, err)
        self.assertIn("Zero-desired release completed", out)
        ups = self.updates(calls)
        self.assertEqual(len(ups), 2, calls)
        self.assertIn(f"--task-definition {CANDIDATE} --desired-count 1", ups[0])
        self.assertIn("--desired-count 0", ups[1])
        self.assertNotIn("--task-definition", ups[1])

    def test_update_service_failure_is_reported_and_no_extra_restore_needed(self):
        rc, _, err, calls = self.run_step([IDLE, IDLE, IDLE], fail_updates="1")
        self.assertNotEqual(rc, 0)
        self.assertIn("Release failed: update-service to", err)
        self.assertIn("Rollback stabilized on", err)
        self.assertEqual(len(self.updates(calls)), 1, calls)

    def test_describe_error_during_rollback_is_retried_then_restored_once(self):
        queue = [IDLE, IDLE, CAND_STARTING, CAND_FAILED, CAND_FAILED, "__ERROR__", CAND_FAILED, RESTORED]
        rc, _, err, calls = self.run_step(queue)
        self.assertNotEqual(rc, 0)
        self.assertIn("Rollback check: describe-services failed; retrying", err)
        restores = [u for u in self.updates(calls) if f"--task-definition {PREVIOUS} --desired-count 0" in u]
        self.assertEqual(len(restores), 1, calls)
        self.assertIn("Rollback stabilized on", err)

    def test_stale_read_then_visible_succeeds(self):
        stale_previous = IDLE  # our update not visible yet: service still on previous
        queue = [IDLE, IDLE, stale_previous, CAND_STARTING, CAND_READY, CAND_READY, CAND_DOWN_DONE]
        rc, out, err, calls = self.run_step(queue, budgets={"stale": 60})
        self.assertEqual(rc, 0, err)
        self.assertIn("Zero-desired release completed", out)
        self.assertEqual(len(self.updates(calls)), 2, calls)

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

    def test_duplicate_restore_prevented_exactly_one_restore(self):
        # Candidate FAILED -> rollback sends one restore; stale candidate reads afterwards must not re-send it.
        queue = [IDLE, IDLE, CAND_FAILED, CAND_FAILED, CAND_FAILED, CAND_FAILED, IDLE, RESTORED]
        rc, _, err, calls = self.run_step(queue, budgets={"stale": 60})
        self.assertNotEqual(rc, 0)
        self.assertIn("Release failed", err)
        self.assertIn("candidate rollout reported FAILED", err)
        restores = [u for u in self.updates(calls) if f"--task-definition {PREVIOUS} --desired-count 0" in u]
        self.assertEqual(len(restores), 1, calls)
        self.assertIn("Rollback stabilized on", err)

    def test_final_failed_state_on_scale_down_is_nonzero_and_restored(self):
        queue = [IDLE, IDLE, CAND_READY, CAND_READY, CAND_DOWN_FAILED, CAND_DOWN_FAILED, RESTORED]
        rc, _, err, calls = self.run_step(queue)
        self.assertNotEqual(rc, 0)
        self.assertIn("Scale-down failed: candidate rollout reported FAILED", err)
        restores = [u for u in self.updates(calls) if f"--task-definition {PREVIOUS} --desired-count 0" in u]
        self.assertEqual(len(restores), 1, calls)

    def test_term_signal_during_candidate_check_restores_to_zero(self):
        queue = [IDLE, IDLE] + [CAND_STARTING] * 3
        rc, _, err, calls = self.run_step(queue, budgets={"up": 60, "rollback": 30},
                                          after_restore=RESTORED, signal_after_describes=4)
        self.assertEqual(rc, 143, err)
        self.assertIn("Release failed; restoring previous task definition", err)
        restores = [u for u in self.updates(calls) if f"--task-definition {PREVIOUS} --desired-count 0" in u]
        self.assertEqual(len(restores), 1, calls)
        self.assertIn("Rollback stabilized on", err)

    def test_unconfirmed_rollback_prints_manual_action(self):
        rc, _, err, calls = self.run_step([IDLE, IDLE, CAND_FAILED], fail_updates="2,3", budgets={"rollback": 1})
        self.assertNotEqual(rc, 0)
        self.assertIn("MANUAL ACTION REQUIRED: set example-dev-core", err)
        self.assertIn(f"desiredCount 0 with taskDefinition {PREVIOUS}", err)

    def test_normal_path_success_keeps_original_behavior(self):
        rc, out, err, calls = self.run_step([NORMAL_IDLE, NORMAL_IDLE, NORMAL_READY])
        self.assertEqual(rc, 0, err)
        self.assertIn(f"Deployment completed: {CANDIDATE}", out)
        ups = self.updates(calls)
        self.assertEqual(len(ups), 1)
        self.assertNotIn("--desired-count", ups[0])

    def test_running_not_equal_desired_is_blocked_with_reason(self):
        drifting = svc(2, PREVIOUS, 1, 0, [dep(DEP_INIT, PREVIOUS)])
        rc, _, err, calls = self.run_step([drifting])
        self.assertNotEqual(rc, 0)
        self.assertIn("Deploy blocked: service must be ACTIVE", err)
        self.assertNotIn("register-task-definition", calls)
        self.assertEqual(self.updates(calls), [], calls)


if __name__ == "__main__":
    unittest.main()
