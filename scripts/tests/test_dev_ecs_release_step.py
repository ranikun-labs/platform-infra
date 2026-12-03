"""Contract and behavior tests for the "Register and deploy image" step in .github/workflows/dev-ecs-release.yml.

- Contract: the step equals develop's step (pinned in fixtures/dev-ecs-release-develop-step.sh) except for
  "Deploy blocked:" message additions and one early gate that fails when desiredCount is 0. The zero-desired
  deploy path is not implemented; the gate prevents any write for that state.
- Behavior: the step runs under bash with a stub aws. jq runs for real.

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
FIXTURE = REPO / "scripts" / "tests" / "fixtures" / "dev-ecs-release-develop-step.sh"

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
SERVICE_ARN = f"arn:aws:ecs:{REGION}:{ACCOUNT}:service/{CLUSTER}/{SERVICE}"

ZERO_GATE = (  # as it appears in step_text(), which strips the 10-space YAML indent of the run block
    'if [[ "$(jq -r \'.services[0].desiredCount\' <<<"$initial")" == 0 ]]; then\n'
    '  echo "Deploy blocked: service $SERVICE is scaled to 0 (DEV idle). Zero-desired deploy is not supported by this workflow; switch the task definition manually or wake the service first." >&2\n'
    '  exit 1\n'
    'fi\n'
)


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


def normalize(text: str) -> list:
    out = []
    for raw in text.splitlines():
        s = raw.strip()
        if not s or s == "fi":
            continue
        s = re.sub(r'\s*\|\|\s*\{ echo "Deploy.*$', "", s)
        if s.startswith('{ echo "Deploy'):
            continue
        s = re.sub(r"\s*\|\|$", "", s)
        out.append(s)
    return out


def dep(dep_id, td, rollout="COMPLETED", status="PRIMARY"):
    return {"id": dep_id, "status": status, "taskDefinition": td, "rolloutState": rollout}


def svc(desired, td, running, pending, deployments):
    return {"failures": [], "services": [{
        "status": "ACTIVE", "serviceArn": SERVICE_ARN, "taskDefinition": td, "desiredCount": desired,
        "runningCount": running, "pendingCount": pending, "deployments": deployments}]}


IDLE_ZERO = svc(0, PREVIOUS, 0, 0, [dep("dep-0", PREVIOUS)])
IDLE = svc(2, PREVIOUS, 2, 0, [dep("dep-0", PREVIOUS)])
READY = svc(2, CANDIDATE, 2, 0, [dep("dep-1", CANDIDATE)])
CAND_FAILED = svc(2, CANDIDATE, 0, 1, [dep("dep-1", CANDIDATE, "FAILED")])
EXTERNAL_ZERO = svc(0, CANDIDATE, 0, 0, [dep("dep-1", CANDIDATE, "IN_PROGRESS")])
RESTORED = svc(2, PREVIOUS, 2, 0, [dep("dep-2", PREVIOUS)])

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
    lines = open(os.path.join(d, "calls.log")).read().splitlines()
    restored_write = any(l.startswith("ecs update-service") and f"--task-definition {os.environ['FAKE_PREVIOUS']}" in l
                         and "--desired-count" not in l for l in lines)
    after = os.path.join(d, "after_restore.json")
    if restored_write and os.path.exists(after):
        print(open(after).read())
    else:
        queue = json.load(open(os.path.join(d, "describe.json")))
        print(json.dumps(queue[min(n, len(queue) - 1)]))
elif args[:2] == ["ecs", "describe-task-definition"]:
    print(open(os.path.join(d, "task.json")).read())
elif args[:2] == ["ecs", "register-task-definition"]:
    print(os.environ["FAKE_CANDIDATE"])
elif args[:2] == ["ecs", "update-service"]:
    n = bump("update.count") + 1
    print(json.dumps({"service": {"deployments": [{"id": f"dep-{n}", "status": "PRIMARY"}]}}))
else:
    sys.exit(1)
"""


@unittest.skipIf(shutil.which("jq") is None, "jq is required")
class ReleaseStepTest(unittest.TestCase):
    # ---- contract --------------------------------------------------------------------------------------------------

    def test_step_is_develop_except_reason_messages_and_zero_gate(self):
        new = step_text()
        self.assertEqual(new.count(ZERO_GATE), 1)
        self.assertEqual(normalize(FIXTURE.read_text(encoding="utf-8")),
                         normalize(new.replace(ZERO_GATE, "")))

    def test_zero_gate_runs_before_any_write(self):
        text = step_text()
        gate = text.index(ZERO_GATE)
        self.assertGreater(gate, text.index("initial=$(describe_service)"))  # the gate needs the initial read
        for write in ("aws ecs register-task-definition", "aws ecs update-service"):
            self.assertLess(gate, text.index(write), write)

    def test_no_zero_path_or_timeout_wrapper_remains(self):
        text = step_text()
        for forbidden in ("ZERO_", "zero_", "timeout \"", "EXIT", "30 )) || left=30"):
            self.assertNotIn(forbidden, text, forbidden)

    def test_job_timeout_is_develop_and_no_step_timeout(self):
        wf = WORKFLOW.read_text(encoding="utf-8")
        self.assertIsNone(re.search(r"- name: Register and deploy image\n\s+timeout-minutes:", wf))
        job_timeout = re.search(r"deploy:\n(?:.*\n)*?    timeout-minutes: (\d+)\n", wf).group(1)
        self.assertEqual(job_timeout, "40")

    # ---- behavior --------------------------------------------------------------------------------------------------

    def run_step(self, queue, *, after_restore=None, fail_updates_unused=None):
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
        (fake / "task.json").write_text(json.dumps({"taskDefinition": {
            "family": FAMILY,
            "containerDefinitions": [{
                "name": CONTAINER,
                "image": f"{ACCOUNT}.dkr.ecr.{REGION}.amazonaws.com/{REPOSITORY}:old",
                "environment": [{"name": "SPRING_FLYWAY_ENABLED", "value": "false"}],
            }],
        }}), encoding="utf-8")
        script = tmp / "step.sh"
        script.write_text(step_text(), encoding="utf-8")
        env = {
            "PATH": f"{bin_dir}:{os.environ['PATH']}",
            "FAKE_DIR": str(fake), "FAKE_CANDIDATE": CANDIDATE, "FAKE_PREVIOUS": PREVIOUS,
            "RUNNER_TEMP": str(tmp),
            "ACCOUNT": ACCOUNT, "REGION": REGION, "REPOSITORY": REPOSITORY, "WORKLOAD": "core",
            "CLUSTER": CLUSTER, "SERVICE": SERVICE, "CONTAINER": CONTAINER, "FAMILY": FAMILY, "IMAGE": IMAGE,
        }
        proc = subprocess.run(["bash", str(script)], env=env, capture_output=True, text=True, timeout=120)
        calls = (fake / "calls.log").read_text(encoding="utf-8") if (fake / "calls.log").exists() else ""
        return proc.returncode, proc.stdout, proc.stderr, calls

    @staticmethod
    def updates(calls):
        return [line for line in calls.splitlines() if line.startswith("ecs update-service")]

    def test_zero_desired_is_blocked_with_no_write(self):
        rc, out, err, calls = self.run_step([IDLE_ZERO])
        self.assertNotEqual(rc, 0)
        self.assertIn(f"Deploy blocked: service {SERVICE} is scaled to 0 (DEV idle). Zero-desired deploy is not supported", err)
        self.assertEqual(self.updates(calls), [], calls)
        self.assertFalse([l for l in calls.splitlines() if l.startswith("ecs register-task-definition")], calls)

    def test_running_not_equal_desired_is_blocked_with_reason(self):
        rc, _, err, calls = self.run_step([svc(2, PREVIOUS, 1, 0, [dep("dep-0", PREVIOUS)])])
        self.assertNotEqual(rc, 0)
        self.assertIn("Deploy blocked: service must be ACTIVE with desiredCount > 0", err)
        self.assertEqual(self.updates(calls), [], calls)

    def test_success_updates_once_to_candidate_without_desired_count(self):
        rc, out, err, calls = self.run_step([IDLE, IDLE, READY])
        self.assertEqual(rc, 0, err)
        self.assertIn(f"Deployment completed: {CANDIDATE}", out)
        ups = self.updates(calls)
        self.assertEqual(ups, [f"ecs update-service --cluster {CLUSTER} --service {SERVICE} --task-definition {CANDIDATE}"], calls)

    def test_external_scale_to_zero_during_release_skips_restore(self):
        rc, _, err, calls = self.run_step([IDLE, IDLE, EXTERNAL_ZERO])
        self.assertNotEqual(rc, 0)
        self.assertIn("service changed externally, so rollback was skipped", err)
        self.assertEqual(len(self.updates(calls)), 1, calls)

    def test_failed_candidate_restores_previous_without_desired_count_once(self):
        rc, _, err, calls = self.run_step([IDLE, IDLE, CAND_FAILED], after_restore=RESTORED)
        self.assertNotEqual(rc, 0)
        self.assertIn("Deploy blocked: candidate", err)
        self.assertIn("Rollback stabilized on " + PREVIOUS, err)
        restores = [u for u in self.updates(calls) if f"--task-definition {PREVIOUS}" in u]
        self.assertEqual(restores, [f"ecs update-service --cluster {CLUSTER} --service {SERVICE} --task-definition {PREVIOUS}"], calls)


if __name__ == "__main__":
    unittest.main()
