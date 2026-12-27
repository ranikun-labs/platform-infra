"""모든 GitHub Actions 워크플로 파일이 YAML로 파싱되는지 확인한다 (RPL-249 재발 방지).

평문 스칼라 안에 `: `(콜론+공백)이나 ` #`가 들어가면 YAML 파서가 워크플로를 잘못 읽는다.
GitHub는 그 파일을 job 0개로 조용히 실패시키므로, 실패 시 파일과 위치(줄·열)를 바로 보여준다.

Run: python3 -m unittest discover -s scripts/tests -p 'test_workflow_yaml_parse.py' -v
"""

import unittest
from pathlib import Path

REPO = Path(__file__).resolve().parents[2]
WORKFLOW_DIR = REPO / ".github" / "workflows"


def _parse_error_location(exc):
    mark = getattr(exc, "problem_mark", None)
    if mark is None:
        return "위치 정보 없음"
    return f"{mark.line + 1}행 {mark.column + 1}열"


class WorkflowYamlParseTest(unittest.TestCase):
    def test_every_workflow_file_parses_as_yaml(self):
        import yaml

        files = sorted(
            p for p in WORKFLOW_DIR.iterdir() if p.suffix in (".yml", ".yaml")
        )
        self.assertTrue(files, "워크플로 파일을 하나도 찾지 못했다")

        failures = []
        for path in files:
            try:
                parsed = yaml.safe_load(path.read_text(encoding="utf-8"))
            except yaml.YAMLError as exc:
                failures.append(
                    f"{path.relative_to(REPO)}: {_parse_error_location(exc)}: {exc.problem or exc}"
                )
                continue
            if not isinstance(parsed, dict):
                failures.append(f"{path.relative_to(REPO)}: 최상위가 매핑이 아니다")

        self.assertEqual(
            failures,
            [],
            "YAML로 읽히지 않는 워크플로가 있다. 평문 값에 ': ' 또는 ' #'가 있으면 작은따옴표로 감싼다:\n"
            + "\n".join(failures),
        )

    def test_error_reporting_points_at_the_bad_line(self):
        # 실패 보고 경로 자체가 위치를 내는지 고정한다. 실제 워크플로와 무관한 합성 입력이다.
        import yaml

        bad = "on:\n  workflow_call:\n    inputs:\n      x:\n        description: a: b\n"
        with self.assertRaises(yaml.YAMLError) as ctx:
            yaml.safe_load(bad)
        self.assertEqual(_parse_error_location(ctx.exception), "5행 23열")


if __name__ == "__main__":
    unittest.main()
