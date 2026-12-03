"""Tests for filter_apply_log.sh: what a DEV apply log shows, and what it hides.

Samples are real terraform 1.10.5 output (-no-color) from a local S3 stub, plus a boxed variant. The value
"hunter2-probe" is a test sentinel standing in for an output value. The filter must never print it.

Run: python3 -I -m unittest discover -s .github/scripts -p 'test_apply_log_filter.py' -v
"""

import subprocess
import tempfile
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent
FILTER = HERE / "filter_apply_log.sh"
SENTINEL = "hunter2-probe"

SUCCESS_LOG = """terraform_data.probe: Creating...
terraform_data.probe: Creation complete after 0s [id=70097603-3629-0ca4-53f1-90404051ccef]

Apply complete! Resources: 1 added, 0 changed, 0 destroyed.

Outputs:

probe_value = "hunter2-probe"
"""

LOCK_ERROR_LOG = """terraform_data.probe: Creating...

Error: Error acquiring the state lock

Error message: operation error S3: PutObject, https response error
StatusCode: 412, RequestID: , HostID: , api error PreconditionFailed: exists
Lock Info:
  ID:
  Path:
  Operation:
  Who:
  Version:
  Created:   0001-01-01 00:00:00 +0000 UTC
  Info:


Terraform acquires a state lock to protect the state from being written
by multiple users at the same time. Please resolve the issue above and try
again. For most commands, you can disable locking with the "-lock=false"
flag, but this is not recommended.
"""

BOXED_ERROR_WITH_OUTPUTS = """╷
│ Error: Error acquiring the state lock
│
│ Error message: operation error S3: PutObject, https response error
│ StatusCode: 412, api error PreconditionFailed: exists
│ Lock Info:
│   Who:       ci-runner
│   Info:
╵

Outputs:

probe_value = "hunter2-probe"
"""


def run_filter(log_text, status):
    with tempfile.TemporaryDirectory() as d:
        log = Path(d) / "apply.log"
        log.write_text(log_text)
        result = subprocess.run(
            ["bash", str(FILTER), str(log), str(status)], capture_output=True, text=True
        )
    return result


class SuccessTest(unittest.TestCase):
    def test_prints_only_the_summary_and_hides_outputs(self):
        result = run_filter(SUCCESS_LOG, 0)
        self.assertEqual(result.returncode, 0)
        self.assertEqual(result.stdout, "Apply complete! Resources: 1 added, 0 changed, 0 destroyed.\n")
        self.assertNotIn(SENTINEL, result.stdout)
        self.assertNotIn("Outputs:", result.stdout)


class FailureTest(unittest.TestCase):
    def test_lock_conflict_body_is_printed(self):
        result = run_filter(LOCK_ERROR_LOG, 1)
        self.assertEqual(result.returncode, 0)
        self.assertIn("Error: Error acquiring the state lock", result.stdout)
        self.assertIn("StatusCode: 412", result.stdout)
        self.assertIn("Lock Info:", result.stdout)
        self.assertIn("disable locking", result.stdout)
        self.assertNotIn("creation complete", result.stdout.lower())

    def test_outputs_after_an_error_are_hidden(self):
        result = run_filter(BOXED_ERROR_WITH_OUTPUTS, 1)
        self.assertIn("│ Error: Error acquiring the state lock", result.stdout)
        self.assertIn("Who:       ci-runner", result.stdout)
        self.assertNotIn("Outputs:", result.stdout)
        self.assertNotIn(SENTINEL, result.stdout)

    def test_plain_error_followed_by_outputs_hides_the_values(self):
        log = LOCK_ERROR_LOG + '\nOutputs:\n\nprobe_value = "hunter2-probe"\n'
        result = run_filter(log, 1)
        self.assertIn("Error: Error acquiring the state lock", result.stdout)
        self.assertNotIn("Outputs:", result.stdout)
        self.assertNotIn(SENTINEL, result.stdout)

    def test_non_error_lines_before_the_error_are_not_printed(self):
        result = run_filter("terraform_data.probe: id = secret-looking-id\n" + LOCK_ERROR_LOG, 1)
        self.assertNotIn("secret-looking-id", result.stdout)
        self.assertNotIn("Creating...", result.stdout)


if __name__ == "__main__":
    unittest.main()
