"""RPL-426 guard: the DEV platform root must not define any SNS resource or SNS destination (M-20 forbids new SNS).

Static check on the root's own .tf files. Terraform's mocked tests cannot enumerate every resource type, and an
SES event destination can send to SNS through an sns_destination block, not only through an aws_sns_* resource.
"""

import pathlib
import re
import unittest

ROOT = pathlib.Path(__file__).resolve().parents[2] / "environments" / "dev" / "platform"
SNS_RESOURCE = re.compile(r'^\s*resource\s+"aws_sns_[a-z_]+"', re.MULTILINE)
SNS_DESTINATION = re.compile(r"\bsns_destination\b")


def find_sns_hits(text, name):
    hits = []
    for match in SNS_RESOURCE.finditer(text):
        hits.append(f"{name}: {match.group(0).strip()}")
    for match in SNS_DESTINATION.finditer(text):
        line = text.count("\n", 0, match.start()) + 1
        hits.append(f"{name}:{line}: sns_destination")
    return hits


class PlatformRootHasNoSnsTest(unittest.TestCase):
    def test_root_defines_no_aws_sns_resources_or_sns_destinations(self):
        tf_files = sorted(ROOT.glob("*.tf"))
        self.assertTrue(tf_files, f"no .tf files found under {ROOT}")
        hits = []
        for path in tf_files:
            hits.extend(find_sns_hits(path.read_text(encoding="utf-8"), path.name))
        self.assertEqual(hits, [], "SNS resources or sns_destination blocks are not allowed in the platform root")


class SnsDetectionSelfTest(unittest.TestCase):
    """The detector must catch both forms; otherwise the root-level check above proves nothing."""

    def test_detects_aws_sns_resource(self):
        self.assertEqual(len(find_sns_hits('resource "aws_sns_topic" "t" {}\n', "x.tf")), 1)

    def test_detects_sns_destination_in_ses_event_destination(self):
        text = 'event_destination {\n  sns_destination {\n    topic_arn = "x"\n  }\n}\n'
        self.assertEqual(len(find_sns_hits(text, "x.tf")), 1)

    def test_ignores_cloudwatch_only_event_destination(self):
        text = 'event_destination {\n  cloud_watch_destination {\n  }\n}\n'
        self.assertEqual(find_sns_hits(text, "x.tf"), [])


if __name__ == "__main__":
    unittest.main()
