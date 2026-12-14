"""Trust-boundary tests for the reviewed GitHub settings plan (dev-github-settings-apply.yml, runbook).

The S3 objects (tfplan, .txt, .json) share one write boundary, so no S3-stored digest may be a reference.
The only trusted digests are the plan job outputs (Job Summary). The apply verification step runs here
under bash with a stub aws that copies from a fake bucket directory.
Run: python3 -m unittest scripts/tests/test_dev_github_settings_plan_trust.py
"""

import hashlib
import os
import re
import subprocess
import tempfile
import unittest
from pathlib import Path

REPO = Path(__file__).resolve().parents[2]
WORKFLOW = REPO / ".github" / "workflows" / "dev-github-settings-apply.yml"
RUNBOOK = REPO / "docs" / "runbooks" / "github-repo-settings.md"
VERIFY_STEP = "Download the reviewed plan from the state bucket and verify its SHA-256"


def _step_run(text, name_prefix):
    lines = text.splitlines()
    for i, line in enumerate(lines):
        if re.match(r"\s*- name: " + re.escape(name_prefix), line):
            for j in range(i + 1, len(lines)):
                m = re.match(r"(\s*)run: \|\s*$", lines[j])
                if m:
                    body, indent = [], None
                    for k in range(j + 1, len(lines)):
                        cur = lines[k]
                        if cur.strip() == "":
                            body.append("")
                            continue
                        ind = len(cur) - len(cur.lstrip())
                        if indent is None:
                            indent = ind
                        if ind < indent:
                            break
                        body.append(cur[indent:])
                    return "\n".join(body) + "\n"
    raise AssertionError(f"step not found: {name_prefix}")


def _sha(b):
    return hashlib.sha256(b).hexdigest()


class ManifestNotTrustedTest(unittest.TestCase):
    def test_workflow_has_no_manifest_reference_instruction(self):
        text = WORKFLOW.read_text(encoding="utf-8")
        self.assertNotIn("sha256sum -c plan.sha256", text)
        self.assertNotRegex(text, r"\$\{prefix\}\.sha256")
        self.assertNotIn("plan.sha256", text)

    def test_runbook_has_no_manifest_object(self):
        text = RUNBOOK.read_text(encoding="utf-8")
        self.assertNotRegex(text, r"\|sha256\)")
        self.assertNotIn("sha256sum -c plan.sha256", text)

    def test_apply_expected_digests_come_only_from_plan_job_outputs(self):
        text = WORKFLOW.read_text(encoding="utf-8")
        for var, out in [("EXPECTED_PLAN_SHA256", "plan_sha256"),
                         ("EXPECTED_PLAN_DETAIL_SHA256", "plan_detail_sha256"),
                         ("EXPECTED_PLAN_JSON_SHA256", "plan_json_sha256")]:
            self.assertRegex(text, rf"\n\s+{var}: \$\{{\{{ needs\.plan\.outputs\.{out} \}}\}}\n")
            self.assertEqual(len(re.findall(rf"^\s+{var}:", text, re.M)), 1, var)
        run = _step_run(text, VERIFY_STEP)
        self.assertNotIn(".sha256", run)
        self.assertNotRegex(run, r"EXPECTED_\w+=")  # never reassigned from downloaded data

    def test_runbook_approval_compares_against_job_summary_digest(self):
        text = RUNBOOK.read_text(encoding="utf-8")
        step3 = next(l for l in text.splitlines() if l.startswith("3. 2번 조건"))
        self.assertIn("Job Summary", step3)
        self.assertIn("SHA-256(상세 .txt)", step3)
        self.assertIn("SHA-256(plan .json)", step3)


class VerifyStepBehaviorTest(unittest.TestCase):
    RUN_ID, ATTEMPT = "4242", "1"

    def _run(self, objects, expected):
        run = _step_run(WORKFLOW.read_text(encoding="utf-8"), VERIFY_STEP)
        with tempfile.TemporaryDirectory() as tmp:
            tmp = Path(tmp)
            bucket, binp, rt = tmp / "bucket", tmp / "bin", tmp / "rt"
            for d in (bucket, binp, rt):
                d.mkdir()
            for key, data in objects.items():
                (bucket / key).parent.mkdir(parents=True, exist_ok=True)
                (bucket / key).write_bytes(data)
            aws = binp / "aws"
            aws.write_text('#!/bin/bash\nset -e\nsrc="${@: -2:1}"; dst="${@: -1}"\n'
                           'cp -- "$FAKE_BUCKET/${src#s3://*/}" "$dst"\n')
            aws.chmod(0o755)
            env = dict(os.environ, PATH=f"{binp}:{os.environ['PATH']}", FAKE_BUCKET=str(bucket),
                       RUNNER_TEMP=str(rt), GITHUB_RUN_ID=self.RUN_ID, STATE_BUCKET="example-bucket",
                       EXPECTED_PLAN_ATTEMPT=self.ATTEMPT, **expected)
            return subprocess.run(["bash", "-c", run], env=env, capture_output=True, text=True)

    def _fixture(self):
        prefix = f"plans/github-settings/{self.RUN_ID}-{self.ATTEMPT}"
        tf, txt, js = b"tfplan-bytes", b"reviewed detail\n", b'{"reviewed":true}'
        objects = {f"{prefix}.tfplan": tf, f"{prefix}.txt": txt, f"{prefix}.json": js}
        expected = {"EXPECTED_PLAN_KEY": f"{prefix}.tfplan", "EXPECTED_PLAN_SHA256": _sha(tf),
                    "EXPECTED_PLAN_DETAIL_SHA256": _sha(txt), "EXPECTED_PLAN_JSON_SHA256": _sha(js)}
        return prefix, objects, expected

    def test_untampered_objects_pass(self):
        _, objects, expected = self._fixture()
        r = self._run(objects, expected)
        self.assertEqual(r.returncode, 0, r.stderr)

    def test_tampered_detail_with_consistent_manifest_is_rejected(self):
        prefix, objects, expected = self._fixture()
        evil_txt, evil_json = b"tampered detail\n", b'{"tampered":true}'
        objects[f"{prefix}.txt"] = evil_txt
        objects[f"{prefix}.json"] = evil_json
        # attacker also rewrites a manifest so it agrees with the tampered files
        objects[f"{prefix}.sha256"] = (f"{_sha(objects[prefix + '.tfplan'])}  plan.tfplan\n"
                                       f"{_sha(evil_txt)}  plan.txt\n{_sha(evil_json)}  plan.json\n").encode()
        r = self._run(objects, expected)
        self.assertNotEqual(r.returncode, 0)
        self.assertIn("detail digest does not match", r.stderr)


if __name__ == "__main__":
    unittest.main()
