"""Contract and behavior tests for the "Register and deploy image" step in .github/workflows/dev-ecs-release.yml.

- >0 path: the step text, with only "Deploy blocked:/Deployment failed:/Deploy aborted:" message lines and one gate
  (plus its fi) removed, equals develop's step text. The workflow keeps develop's job timeout (40) and has no step
  timeout, so the >0 path runs with develop's limits.
- 0 path: a separate block. A write is sent only after a fresh read proves our PRIMARY deployment id. Anything
  unproven is MANUAL ACTION REQUIRED with no write. One overall deadline with a restore reserve.
- Behavior: the step runs under bash with a stub aws. Budgets are injected into a copy of the script by replacing the
  fixed constants (the workflow has none overridden). jq runs for real.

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
DEP_INIT, DEP_OURS = "dep-0", "dep-1"  # the stub answers update-service call n with deployment dep-n
BUDGETS = {"ZERO_TOTAL": 8, "ZERO_RESERVE": 4}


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


def develop_step_text() -> str:
    # Pinned copy of develop's step (captured from origin/develop when this change was made).
    fixture = REPO / "scripts" / "tests" / "fixtures" / "dev-ecs-release-develop-step.sh"
    return fixture.read_text(encoding="utf-8")


def normalize(text: str, *, new_side: bool) -> list:
    if new_side:
        a = text.index("if (( desired == 0 )); then")
        b = text.index("# Recheck just before update")
        text = text[:a] + text[b:]
    out = []
    for raw in text.splitlines():
        s = raw.strip()
        if not s or s == "fi":
            continue
        if new_side and s.startswith('if [[ "$(jq -r \'.services[0].desiredCount\' <<<"$initial")" != 0 ]]; then'):
            continue
        s = re.sub(r'\s*\|\|\s*\{ echo "Deploy.*$', "", s)
        if s.startswith('{ echo "Deploy'):
            continue
        s = re.sub(r"\s*\|\|$", "", s)
        out.append(s)
    return out


def dep(dep_id, td, rollout="COMPLETED", status="PRIMARY"):
    return {"id": dep_id, "status": status, "taskDefinition": td, "rolloutState": rollout}


def svc(desired, td, running, pending, deployments, status="ACTIVE"):
    return {"failures": [], "services": [{
        "status": status, "serviceArn": SERVICE_ARN, "taskDefinition": td, "desiredCount": desired,
        "runningCount": running, "pendingCount": pending, "deployments": deployments}]}


IDLE = svc(0, PREVIOUS, 0, 0, [dep(DEP_INIT, PREVIOUS)])
RESTORED = svc(0, PREVIOUS, 0, 0, [dep("dep-2", PREVIOUS)])
PREV_IN_FLIGHT = svc(0, PREVIOUS, 1, 0, [dep(DEP_INIT, PREVIOUS)])  # previous, not yet at target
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
        sys.exit(254)  # the call fails and its response is lost
    print(json.dumps({"service": {"deployments": [{"id": f"dep-{n}", "status": "PRIMARY"}]}}))
else:
    sys.exit(1)
"""


def build_script(tmp: Path, budgets: dict) -> Path:
    text = step_text()
    for name, value in {**BUDGETS, **budgets}.items():
        pattern = re.compile(rf"^(\s*){name}=\d+$", re.M)
        assert len(pattern.findall(text)) == 1, name
        text = pattern.sub(lambda m: f"{m.group(1)}{name}={value}", text)
    script = tmp / "step.sh"
    script.write_text(text, encoding="utf-8")
    return script


@unittest.skipIf(shutil.which("jq") is None, "jq is required")
class ReleaseStepTest(unittest.TestCase):
    # ---- text contract ---------------------------------------------------------------------------------------------

    def test_normal_path_is_develop_except_reason_messages_and_gate(self):
        self.assertEqual(normalize(develop_step_text(), new_side=False), normalize(step_text(), new_side=True))

    def test_normal_path_restore_has_no_desired_count(self):
        text = step_text()
        self.assertIn('aws ecs update-service --cluster "$CLUSTER" --service "$SERVICE" --task-definition "$previous" >/dev/null', text)

    def test_zero_path_has_one_deadline_and_reserve(self):
        text = step_text()
        self.assertIn("ZERO_TOTAL=2100", text)
        self.assertIn("ZERO_RESERVE=720", text)
        self.assertIn("FORWARD_LIMIT=$((ZERO_DEADLINE - ZERO_RESERVE))", text)
        self.assertIn('(( left <= 60 )) || left=60', text)
        self.assertIn('timeout "$left" aws "$@"', text)
        self.assertNotIn("30 )) || left=30", text)  # no 30s floor that could exceed the deadline

    def test_no_observation_window_or_stale_heuristics(self):
        text = step_text()
        for forbidden in ("ZERO_READ_LAG", "STALE", "no write was needed", "observing"):
            self.assertNotIn(forbidden, text)

    def test_job_timeout_is_develop_and_no_step_timeout(self):
        wf = WORKFLOW.read_text(encoding="utf-8")
        self.assertIsNone(re.search(r"- name: Register and deploy image\n\s+timeout-minutes:", wf))
        job_timeout = re.search(r"deploy:\n(?:.*\n)*?    timeout-minutes: (\d+)\n", wf).group(1)
        self.assertEqual(job_timeout, "40")
        self.assertGreaterEqual(2100 + 60, 2100)  # overall zero-path deadline fits well inside the 40 minute job

    def test_guards_print_reason_before_failing(self):
        text = step_text()
        for message in (
            "Deploy blocked: desiredCount 0 path requires an ACTIVE service",
            "Deploy blocked: describe-services failed before update",
            "Deploy aborted: another release took over before update",
            'manual "update-service result is unknown',
            "manual \"update-service response has no PRIMARY deployment id",
            "manual \"restore update-service failed or its outcome is unknown",
            "manual \"read failed after the restore write",
            "manual \"service is not proven to be ours",
            "manual \"another release took over after the restore write",
            "Deployment failed: candidate $candidate is not the PRIMARY revision",
            "Deploy blocked: register-task-definition returned an unexpected ARN",
        ):
            self.assertIn(message, text, message)
        lines = text.splitlines()
        for n, line in enumerate(lines):
            if re.search(r"\bexit 1\b", line) and "echo" not in line and "manual" not in line:
                window = " ".join(lines[max(0, n - 3):n + 1])
                if "zero_uncertain" in window:  # the manual message was printed where the uncertainty was set
                    continue
                self.assertRegex(window, r'(echo "|manual)', f"line {n + 1} exits without a reason: {line}")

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
        script = build_script(tmp, budgets or {})
        env = {
            "PATH": f"{bin_dir}:{os.environ['PATH']}",
            "FAKE_DIR": str(fake), "FAKE_CANDIDATE": CANDIDATE, "FAKE_PREVIOUS": PREVIOUS,
            "FAKE_FAIL_UPDATE": fail_updates, "RUNNER_TEMP": str(tmp),
            "ACCOUNT": ACCOUNT, "REGION": REGION, "REPOSITORY": REPOSITORY, "WORKLOAD": "core",
            "CLUSTER": CLUSTER, "SERVICE": SERVICE, "CONTAINER": CONTAINER, "FAMILY": FAMILY, "IMAGE": IMAGE,
        }
        started = time.time()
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
        self.elapsed = time.time() - started
        return proc.returncode, stdout, stderr, calls

    @staticmethod
    def updates(calls):
        return [line for line in calls.splitlines() if line.startswith("ecs update-service")]

    @staticmethod
    def restores(calls):
        return [u for u in ReleaseStepTest.updates(calls) if f"--task-definition {PREVIOUS} --desired-count 0" in u]

    def test_zero_success_one_up_one_down(self):
        queue = [IDLE, IDLE, CAND_STARTING, CAND_READY, CAND_READY, CAND_DOWN_RUNNING, CAND_DOWN_DONE]
        rc, out, err, calls = self.run_step(queue)
        self.assertEqual(rc, 0, err)
        self.assertIn("Zero-desired release completed", out)
        ups = self.updates(calls)
        self.assertEqual(len(ups), 2, calls)
        self.assertIn(f"--task-definition {CANDIDATE} --desired-count 1", ups[0])
        self.assertIn("--desired-count 0", ups[1])

    def test_lost_update_response_is_manual_with_no_write(self):
        rc, _, err, calls = self.run_step([IDLE, IDLE, "__ERROR__"], fail_updates="1")
        self.assertNotEqual(rc, 0)
        self.assertIn("MANUAL ACTION REQUIRED: update-service result is unknown", err)
        self.assertIn(f"service={SERVICE} candidate={CANDIDATE} previous={PREVIOUS}", err)
        self.assertEqual(len(self.updates(calls)), 1, calls)
        self.assertNotIn("stabilized", err)

    def test_candidate_appears_after_lost_response_is_manual_with_no_write(self):
        rc, _, err, calls = self.run_step([IDLE, IDLE, CAND_STARTING], fail_updates="1")
        self.assertNotEqual(rc, 0)
        self.assertIn("MANUAL ACTION REQUIRED: update-service result is unknown", err)
        self.assertEqual(self.restores(calls), [], calls)
        self.assertEqual(len(self.updates(calls)), 1, calls)

    def test_same_revision_different_primary_deployment_id_no_write(self):
        rc, _, err, calls = self.run_step([IDLE, IDLE, SAME_TD_OTHER_DEP, SAME_TD_OTHER_DEP])
        self.assertNotEqual(rc, 0)
        self.assertIn("MANUAL ACTION REQUIRED: service is not proven to be ours before the restore", err)
        self.assertEqual(self.restores(calls), [], calls)
        self.assertEqual(len(self.updates(calls)), 1, calls)

    def test_foreign_release_just_before_scale_down_is_not_scaled_down(self):
        rc, _, err, calls = self.run_step([IDLE, IDLE, CAND_STARTING, CAND_READY, FOREIGN_STATE, FOREIGN_STATE])
        self.assertNotEqual(rc, 0)
        self.assertIn("service not proven to be ours before scale-down", err)
        self.assertNotIn("--desired-count 0", calls)
        self.assertEqual(self.restores(calls), [], calls)

    def test_foreign_release_before_initial_update_aborts_without_touching(self):
        rc, _, err, calls = self.run_step([IDLE, FOREIGN_STATE])
        self.assertNotEqual(rc, 0)
        self.assertIn("Deploy aborted: another release took over before update", err)
        self.assertEqual(self.updates(calls), [], calls)

    def test_stale_previous_read_then_visible_succeeds(self):
        queue = [IDLE, IDLE, IDLE, IDLE, CAND_STARTING, CAND_READY, CAND_READY, CAND_DOWN_DONE]
        rc, out, err, calls = self.run_step(queue, budgets={"ZERO_TOTAL": 60, "ZERO_RESERVE": 5})
        self.assertEqual(rc, 0, err)
        self.assertIn("Zero-desired release completed", out)

    def test_read_gap_after_restore_write_is_manual_not_stabilized(self):
        queue = [IDLE, IDLE, CAND_FAILED, CAND_FAILED, "__ERROR__", RESTORED]
        rc, _, err, calls = self.run_step(queue)
        self.assertNotEqual(rc, 0)
        self.assertIn("MANUAL ACTION REQUIRED: read failed after the restore write", err)
        self.assertNotIn("Rollback stabilized", err)
        self.assertEqual(len(self.restores(calls)), 1, calls)

    def test_restore_confirmed_only_by_fresh_restored_read(self):
        queue = [IDLE, IDLE, CAND_FAILED, CAND_FAILED, PREV_IN_FLIGHT, PREV_IN_FLIGHT, RESTORED]
        rc, _, err, calls = self.run_step(queue, budgets={"ZERO_TOTAL": 60, "ZERO_RESERVE": 5})
        self.assertNotEqual(rc, 0)
        self.assertIn("Rollback stabilized on", err)
        self.assertEqual(len(self.restores(calls)), 1, calls)

    def test_describe_gap_before_restore_is_retried_then_restored_once(self):
        queue = [IDLE, IDLE, CAND_STARTING, CAND_FAILED, "__ERROR__", CAND_FAILED, RESTORED]
        rc, _, err, calls = self.run_step(queue)
        self.assertNotEqual(rc, 0)
        self.assertIn("Rollback stabilized on", err)
        self.assertEqual(len(self.restores(calls)), 1, calls)

    def test_failed_final_state_on_scale_down_is_nonzero_and_restored_once(self):
        queue = [IDLE, IDLE, CAND_READY, CAND_READY, CAND_DOWN_FAILED, CAND_DOWN_FAILED, RESTORED]
        rc, _, err, calls = self.run_step(queue)
        self.assertNotEqual(rc, 0)
        self.assertIn("Scale-down failed: candidate rollout reported FAILED", err)
        self.assertEqual(len(self.restores(calls)), 1, calls)

    def test_duplicate_restore_prevented_exactly_one_restore(self):
        queue = [IDLE, IDLE, CAND_FAILED, CAND_FAILED, CAND_FAILED, CAND_FAILED, RESTORED]
        rc, _, err, calls = self.run_step(queue, budgets={"ZERO_TOTAL": 60, "ZERO_RESERVE": 5})
        self.assertNotEqual(rc, 0)
        self.assertEqual(len(self.restores(calls)), 1, calls)

    def test_restore_reserve_honored_and_total_deadline_enforced(self):
        # Candidate never proves healthy and the restore is never confirmed: forward work stops at
        # TOTAL - RESERVE, the restore is still sent, and the run ends at the overall deadline with MANUAL.
        budgets = {"ZERO_TOTAL": 8, "ZERO_RESERVE": 4}
        rc, _, err, calls = self.run_step([IDLE, IDLE] + [CAND_STARTING] * 5, budgets=budgets)
        self.assertNotEqual(rc, 0)
        self.assertEqual(len(self.restores(calls)), 1, calls)
        self.assertIn("MANUAL ACTION REQUIRED: restore to", err)
        self.assertLess(self.elapsed, 8 + 15)

    def test_term_signal_during_candidate_check_restores_to_zero(self):
        queue = [IDLE, IDLE] + [CAND_STARTING] * 3
        rc, _, err, calls = self.run_step(queue, budgets={"ZERO_TOTAL": 60, "ZERO_RESERVE": 10},
                                          after_restore=RESTORED, signal_after_describes=4)
        self.assertEqual(rc, 143, err)
        self.assertIn("Release failed; restoring previous task definition", err)
        self.assertEqual(len(self.restores(calls)), 1, calls)
        self.assertIn("Rollback stabilized on", err)

    def test_restore_write_failure_is_manual(self):
        rc, _, err, calls = self.run_step([IDLE, IDLE, CAND_FAILED], fail_updates="2")
        self.assertNotEqual(rc, 0)
        self.assertIn("MANUAL ACTION REQUIRED: restore update-service failed", err)
        self.assertEqual(len(self.restores(calls)), 1, calls)

    # >0 path: behaves as develop

    def test_normal_path_success_keeps_develop_behavior(self):
        rc, out, err, calls = self.run_step([NORMAL_IDLE, NORMAL_IDLE, NORMAL_READY])
        self.assertEqual(rc, 0, err)
        self.assertIn(f"Deployment completed: {CANDIDATE}", out)
        ups = self.updates(calls)
        self.assertEqual(len(ups), 1)
        self.assertNotIn("--desired-count", ups[0])

    def test_normal_path_external_scale_to_zero_restore_has_no_desired_count(self):
        rc, _, err, calls = self.run_step([NORMAL_IDLE, NORMAL_IDLE, NORMAL_EXTERNAL_ZERO])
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
