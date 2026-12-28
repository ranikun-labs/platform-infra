"""Deploy outcome of the reusable DEV ECS release workflow (RPL-249).

A DB migration block must end as a failed job, not as a success. A superseded run, a publish-only run and a
successful deploy must not fail. The outcome job runs the same shell logic as the workflow, with the needs results
passed in as environment variables.

Run: python3 -m unittest discover -s scripts/tests -p 'test_dev_ecs_release_outcome.py' -v
"""

import os
import re
import subprocess
import unittest
from pathlib import Path

import yaml

REPO = Path(__file__).resolve().parents[2]
WORKFLOW = REPO / ".github" / "workflows" / "dev-ecs-release.yml"


def load():
    return yaml.safe_load(WORKFLOW.read_text(encoding="utf-8"))


def outcome_script():
    job = load()["jobs"]["outcome"]
    step = next(s for s in job["steps"] if s.get("id") == "outcome")
    return step["run"]


def run_outcome(publish, deploy_result, deploy_outcome):
    env = {
        "PATH": os.environ["PATH"],
        "GITHUB_OUTPUT": "",  # replaced below
        "PUBLISH_RESULT": publish,
        "DEPLOY_RESULT": deploy_result,
        "DEPLOY_OUTCOME": deploy_outcome,
    }
    import tempfile

    with tempfile.TemporaryDirectory() as tmp:
        out = Path(tmp) / "out.txt"
        out.write_text("", encoding="utf-8")
        env["GITHUB_OUTPUT"] = str(out)
        proc = subprocess.run(["bash", "-c", outcome_script()], env=env, capture_output=True, text=True, timeout=60)
        emitted = dict(l.split("=", 1) for l in out.read_text(encoding="utf-8").splitlines() if "=" in l)
    return proc.returncode, emitted.get("deploy_outcome"), proc.stdout + proc.stderr


class OutcomeJobStructureTest(unittest.TestCase):
    def test_outcome_job_runs_after_publish_and_deploy_always(self):
        job = load()["jobs"]["outcome"]
        self.assertEqual(sorted(job["needs"]), ["deploy", "publish"])
        self.assertEqual(job["if"], "${{ always() }}")

    def test_outcome_job_has_no_environment_and_no_permissions(self):
        job = load()["jobs"]["outcome"]
        self.assertNotIn("environment", job)
        self.assertEqual(job["permissions"], {})

    def test_deploy_and_publish_environments_are_unchanged(self):
        jobs = load()["jobs"]
        self.assertEqual(jobs["publish"]["environment"], "dev-${{ inputs.service }}-publish")
        self.assertEqual(jobs["deploy"]["environment"], "dev-${{ inputs.service }}-deploy")
        self.assertEqual(jobs["deploy"]["needs"], "publish")

    def test_workflow_output_points_at_outcome_job(self):
        outputs = load()[True]["workflow_call"]["outputs"]
        self.assertEqual(outputs["deploy_outcome"]["value"], "${{ jobs.outcome.outputs.deploy_outcome }}")
        self.assertEqual(outputs["deploy_mode"]["value"], "${{ jobs.deploy.outputs.deploy_mode }}")

    def test_every_emit_mode_call_gives_exactly_two_arguments(self):
        text = WORKFLOW.read_text(encoding="utf-8")
        # Every call site, including any call that is not a plain two-word line. The definition line "emit_mode() {"
        # is not a call and is skipped.
        calls = [m.group(1).split() for m in re.finditer(r"^\s*emit_mode(?! *\(\))(.*)$", text, re.M)]
        self.assertEqual(len(calls), 6, calls)
        self.assertTrue(all(len(args) == 2 for args in calls), calls)
        self.assertEqual({args[1] for args in calls},
                         {"superseded", "blocked_migration", "registered", "woken_unverified", "deployed"})


class OutcomeLogicTest(unittest.TestCase):
    def test_migration_block_fails_the_job_with_a_clear_error(self):
        code, outcome, text = run_outcome("success", "success", "blocked_migration")
        self.assertEqual(code, 1, text)
        self.assertEqual(outcome, "blocked_migration")
        self.assertIn("Deploy blocked by DB migration", text)

    def test_superseded_and_publish_only_do_not_fail(self):
        code, outcome, _ = run_outcome("success", "success", "superseded")
        self.assertEqual((code, outcome), (0, "superseded"))
        code, outcome, _ = run_outcome("success", "skipped", "")
        self.assertEqual((code, outcome), (0, "publish_only"))

    def test_successful_modes_do_not_fail(self):
        for mode in ("deployed", "registered"):
            with self.subTest(mode=mode):
                code, outcome, _ = run_outcome("success", "success", mode)
                self.assertEqual((code, outcome), (0, mode))

    def test_woken_unverified_fails_with_re_run_guidance(self):
        code, outcome, text = run_outcome("success", "success", "woken_unverified")
        self.assertEqual((code, outcome), (1, "woken_unverified"), text)
        self.assertIn("not verified", text)

    def test_unlisted_outcome_value_is_unknown_and_fails(self):
        code, outcome, text = run_outcome("success", "success", "something_new")
        self.assertEqual((code, outcome), (1, "unknown"), text)

    def test_failed_deploy_or_publish_is_failed_without_a_migration_claim(self):
        code, outcome, _ = run_outcome("success", "failure", "")
        self.assertEqual((code, outcome), (0, "failed"))
        code, outcome, _ = run_outcome("failure", "skipped", "")
        self.assertEqual((code, outcome), (0, "failed"))

    def test_success_without_outcome_is_unknown_and_fails(self):
        code, outcome, text = run_outcome("success", "success", "")
        self.assertEqual((code, outcome), (1, "unknown"), text)

    def test_cancelled_publish_or_deploy_is_recorded_as_cancelled(self):
        code, outcome, _ = run_outcome("cancelled", "skipped", "")
        self.assertEqual((code, outcome), (0, "cancelled"))
        code, outcome, _ = run_outcome("success", "cancelled", "")
        self.assertEqual((code, outcome), (0, "cancelled"))

    def test_migration_block_message_says_to_re_run_all_jobs(self):
        _, _, text = run_outcome("success", "success", "blocked_migration")
        self.assertIn("Re-run all jobs", text)


if __name__ == "__main__":
    unittest.main()
