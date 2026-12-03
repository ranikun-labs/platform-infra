"""Contract tests for the "Register and deploy image" step in .github/workflows/dev-ecs-release.yml.

Two layers, no AWS access:
- Text contract: guards print a reason, the desiredCount 0 branch exists, the path ends at desiredCount 0,
  and the rollback trap covers the 0 path.
- Behavior: the step script is extracted from the workflow text and run under bash with a stub `aws`
  (scripted describe-services responses) and a no-op `sleep`. jq runs for real.

Run: python3 -m unittest scripts/tests/test_dev_ecs_release_zero_desired.py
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
DIGEST = "a" * 64
IMAGE = f"{ACCOUNT}.dkr.ecr.{REGION}.amazonaws.com/{REPOSITORY}@sha256:{DIGEST}"
PREVIOUS = f"arn:aws:ecs:{REGION}:{ACCOUNT}:task-definition/{FAMILY}:5"
CANDIDATE = f"arn:aws:ecs:{REGION}:{ACCOUNT}:task-definition/{FAMILY}:6"
SERVICE_ARN = f"arn:aws:ecs:{REGION}:{ACCOUNT}:service/{CLUSTER}/{SERVICE}"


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


def service(desired, task_def, running, pending, deployments, status="ACTIVE"):
    return {
        "failures": [],
        "services": [{
            "status": status,
            "serviceArn": SERVICE_ARN,
            "taskDefinition": task_def,
            "desiredCount": desired,
            "runningCount": running,
            "pendingCount": pending,
            "deployments": deployments,
        }],
    }


def primary(task_def, rollout="COMPLETED"):
    return [{"status": "PRIMARY", "taskDefinition": task_def, "rolloutState": rollout}]


AWS_STUB = r"""#!/usr/bin/env python3
import json, os, sys
d = os.environ["FAKE_DIR"]
args = sys.argv[1:]
with open(os.path.join(d, "calls.log"), "a") as log:
    log.write(" ".join(args) + "\n")
if args[:2] == ["ecs", "describe-services"]:
    queue = json.load(open(os.path.join(d, "describe.json")))
    counter = os.path.join(d, "describe.count")
    n = int(open(counter).read()) if os.path.exists(counter) else 0
    open(counter, "w").write(str(n + 1))
    print(json.dumps(queue[min(n, len(queue) - 1)]))
elif args[:2] == ["ecs", "describe-task-definition"]:
    print(open(os.path.join(d, "task.json")).read())
elif args[:2] == ["ecs", "register-task-definition"]:
    print(os.environ["FAKE_CANDIDATE"])
elif args[:2] == ["ecs", "update-service"]:
    sys.exit(0)
else:
    sys.exit(1)
"""

SLEEP_STUB = "#!/bin/sh\nexit 0\n"


@unittest.skipIf(shutil.which("jq") is None, "jq is required")
class ZeroDesiredStepTest(unittest.TestCase):
    # ---- text contract -------------------------------------------------------------------------------------------

    def test_zero_desired_branch_exists_and_scales_back_to_zero(self):
        text = step_text()
        self.assertIn('if (( desired == 0 )); then mode=zero; fi', text)
        self.assertIn('if [[ "$mode" == zero ]]; then', text)
        self.assertIn('--task-definition "$candidate" --desired-count 1', text)
        self.assertIn('update-service --cluster "$CLUSTER" --service "$SERVICE" --desired-count 0', text)
        self.assertIn("(.services[0] | .taskDefinition == $candidate and .desiredCount == 0 and .runningCount == 0 and .pendingCount == 0)", text)

    def test_zero_path_waits_are_bounded(self):
        text = step_text()
        self.assertIn("for ((i=0; i<60; i++)); do", text)  # zero path: candidate up-wait
        self.assertIn("for ((k=0; k<60; k++)); do", text)  # zero path: scale-down wait
        self.assertIn("for ((i=0; i<120; i++)); do", text)  # normal path loop, unchanged

    def test_rollback_trap_covers_zero_path(self):
        text = step_text()
        rollback_start = text.index("rollback() {")
        rollback_end = text.index("trap rollback ERR", rollback_start)
        rollback_body = text[rollback_start:rollback_end]
        self.assertIn('if [[ "$mode" == zero ]]; then', rollback_body)
        self.assertIn('--task-definition "$previous" --desired-count 0', rollback_body)
        self.assertLess(text.index("trap rollback ERR"), text.index('if [[ "$mode" == zero ]]; then\n  # Idle'))
        self.assertIn('attempted=true', text[text.index("trap rollback ERR"):])

    def test_normal_path_update_is_unchanged(self):
        text = step_text()
        self.assertIn('aws ecs update-service --cluster "$CLUSTER" --service "$SERVICE" --task-definition "$candidate" >/dev/null\nfor ((i=0; i<120; i++)); do', text)
        self.assertIn('(.services[0] | .status == "ACTIVE" and .desiredCount > 0 and', text)

    def test_guards_print_reason_before_failing(self):
        text = step_text()
        for guard in (
            "release config (account, cluster, service, container, family, repository) is missing or malformed",
            "image must be the immutable ECR digest reference",
            "aws ecs describe-services failed",
            "has no readable desiredCount",
            "is not a non-negative integer",
            "service must be ACTIVE with one COMPLETED PRIMARY deployment",
            "desiredCount 0 path requires an ACTIVE service",
            "describe-task-definition failed for previous revision",
            "does not match the expected family, container, or ECR repository",
            "register-task-definition failed",
            "register-task-definition returned an unexpected ARN",
            "service changed between the first check and the recheck",
            "Gateway release blocked: previous revision",
            "active container must explicitly set SPRING_FLYWAY_ENABLED=false",
        ):
            self.assertIn(guard, text, guard)
        # Every guard that exits 1 must carry a message: a bare `exit 1` with no echo directly before it is rejected.
        for line_no, line in enumerate(text.splitlines(), 1):
            if re.search(r"\bexit 1\b", line):
                previous_lines = " ".join(text.splitlines()[max(0, line_no - 3):line_no])
                self.assertRegex(previous_lines, r'echo "', f"line {line_no} exits without a reason: {line}")

    def test_scale_down_tolerance_is_limited(self):
        text = step_text()
        self.assertIn("Only desiredCount 0 is acceptable here", text)
        self.assertIn("idle alarm may fire", text)

    def test_quick_tunnel_and_flyway_guards_apply_before_both_paths(self):
        text = step_text()
        mode_branch = text.index('if [[ "$mode" == zero ]]; then\n  # Idle')
        self.assertLess(text.index("quick_tunnel_filter='"), mode_branch)
        self.assertLess(text.index("SPRING_FLYWAY_ENABLED=false without a secret"), mode_branch)
        self.assertLess(text.index('if [[ "$mode" == normal ]]; then'), text.index("previous=$(jq -r"))

    # ---- behavior --------------------------------------------------------------------------------------------------

    def run_step(self, describe_queue, task_def=None, candidate=CANDIDATE):
        tmp = tempfile.mkdtemp()
        self.addCleanup(shutil.rmtree, tmp, ignore_errors=True)
        bin_dir = Path(tmp) / "bin"
        bin_dir.mkdir()
        fake_dir = Path(tmp) / "fake"
        fake_dir.mkdir()
        (bin_dir / "aws").write_text(AWS_STUB, encoding="utf-8")
        (bin_dir / "sleep").write_text(SLEEP_STUB, encoding="utf-8")
        for name in ("aws", "sleep"):
            (bin_dir / name).chmod(0o755)
        (fake_dir / "describe.json").write_text(json.dumps(describe_queue), encoding="utf-8")
        (fake_dir / "task.json").write_text(json.dumps(task_def or {
            "taskDefinition": {
                "family": FAMILY,
                "containerDefinitions": [{
                    "name": CONTAINER,
                    "image": f"{ACCOUNT}.dkr.ecr.{REGION}.amazonaws.com/{REPOSITORY}:old",
                    "environment": [{"name": "SPRING_FLYWAY_ENABLED", "value": "false"}],
                }],
            }
        }), encoding="utf-8")
        script = Path(tmp) / "step.sh"
        script.write_text(step_text(), encoding="utf-8")
        env = {
            "PATH": f"{bin_dir}:{os.environ['PATH']}",
            "FAKE_DIR": str(fake_dir),
            "FAKE_CANDIDATE": candidate,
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
        }
        result = subprocess.run(["bash", str(script)], env=env, capture_output=True, text=True, timeout=120)
        log = (fake_dir / "calls.log").read_text(encoding="utf-8") if (fake_dir / "calls.log").exists() else ""
        return result, log

    def test_zero_path_success_ends_at_desired_zero(self):
        idle = service(0, PREVIOUS, 0, 0, primary(PREVIOUS))
        queue = [
            idle,                                                                  # initial guard
            idle,                                                                  # recheck before update
            service(1, CANDIDATE, 0, 1, primary(CANDIDATE, "IN_PROGRESS")),        # candidate starting
            service(1, CANDIDATE, 1, 0, primary(CANDIDATE)),                       # candidate healthy
            service(0, CANDIDATE, 1, 0, primary(CANDIDATE)),                       # scaling down
            service(0, CANDIDATE, 0, 0, primary(CANDIDATE)),                       # done
        ]
        result, log = self.run_step(queue)
        self.assertEqual(result.returncode, 0, result.stderr + result.stdout)
        self.assertIn("Zero-desired release completed", result.stdout)
        updates = [line for line in log.splitlines() if line.startswith("ecs update-service")]
        self.assertEqual(len(updates), 2, log)
        self.assertIn(f"--task-definition {CANDIDATE} --desired-count 1", updates[0])
        self.assertIn("--desired-count 0", updates[1])
        self.assertNotIn("--task-definition", updates[1])

    def test_zero_path_failed_rollout_rolls_back_to_previous_at_zero(self):
        idle = service(0, PREVIOUS, 0, 0, primary(PREVIOUS))
        failed = service(1, CANDIDATE, 0, 1, primary(CANDIDATE, "FAILED"))
        restored = service(0, PREVIOUS, 0, 0, primary(PREVIOUS))
        queue = [idle, idle, failed, failed, restored]
        result, log = self.run_step(queue)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("rollout reported FAILED", result.stderr)
        self.assertIn("restoring previous task definition", result.stderr)
        rollback_calls = [line for line in log.splitlines() if f"--task-definition {PREVIOUS} --desired-count 0" in line]
        self.assertEqual(len(rollback_calls), 1, log)

    def test_zero_path_external_desired_change_is_failure_with_rollback(self):
        idle = service(0, PREVIOUS, 0, 0, primary(PREVIOUS))
        external = service(2, CANDIDATE, 0, 2, primary(CANDIDATE, "IN_PROGRESS"))
        restored = service(0, PREVIOUS, 0, 0, primary(PREVIOUS))
        queue = [idle, idle, external, external, restored]
        result, log = self.run_step(queue)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("changed externally during the candidate check", result.stderr)
        self.assertIn(f"--task-definition {PREVIOUS} --desired-count 0", log)

    def test_running_service_with_running_not_equal_desired_is_blocked_with_reason(self):
        drifting = service(2, PREVIOUS, 1, 0, primary(PREVIOUS))
        result, log = self.run_step([drifting])
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("Deploy blocked: service must be ACTIVE", result.stderr)
        self.assertNotIn("register-task-definition", log)
        self.assertNotIn("update-service", log)


if __name__ == "__main__":
    unittest.main()
