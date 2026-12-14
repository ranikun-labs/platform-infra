"""RPL-426 guard: the DEV platform root must not define any SNS resource (M-20 forbids new SNS).

Static check on the root's own .tf files. Terraform's mocked tests cannot enumerate every resource type.
"""

import pathlib
import re
import unittest

ROOT = pathlib.Path(__file__).resolve().parents[2] / "environments" / "dev" / "platform"
SNS_RESOURCE = re.compile(r'^\s*resource\s+"aws_sns_[a-z_]+"', re.MULTILINE)


class PlatformRootHasNoSnsTest(unittest.TestCase):
    def test_root_defines_no_aws_sns_resources(self):
        tf_files = sorted(ROOT.glob("*.tf"))
        self.assertTrue(tf_files, f"no .tf files found under {ROOT}")
        hits = []
        for path in tf_files:
            for match in SNS_RESOURCE.finditer(path.read_text(encoding="utf-8")):
                hits.append(f"{path.name}: {match.group(0).strip()}")
        self.assertEqual(hits, [], "aws_sns_* resources are not allowed in the platform root")


if __name__ == "__main__":
    unittest.main()
