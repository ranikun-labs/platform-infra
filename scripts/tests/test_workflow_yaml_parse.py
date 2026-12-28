"""모든 GitHub Actions 워크플로와 composite action 파일이 YAML로 파싱되는지 확인한다 (RPL-249 재발 방지).

평문 스칼라 안에 `: `(콜론+공백)이나 ` #`가 들어가면 YAML 파서가 워크플로를 잘못 읽는다.
GitHub는 그 파일을 job 0개로 조용히 실패시키므로, 실패 시 파일과 위치(줄·열)를 바로 보여준다.
같은 매핑 안의 중복 키도 거부한다. 기본 로더는 마지막 값만 남기고 조용히 넘어간다.

Run: python3 -m unittest discover -s scripts/tests -p 'test_workflow_yaml_parse.py' -v
"""

import unittest
from pathlib import Path

REPO = Path(__file__).resolve().parents[2]
WORKFLOW_DIR = REPO / ".github" / "workflows"
ACTIONS_DIR = REPO / ".github" / "actions"


def _parse_error_location(exc):
    mark = getattr(exc, "problem_mark", None)
    if mark is None:
        return "위치 정보 없음"
    return f"{mark.line + 1}행 {mark.column + 1}열"


def _strict_loader():
    import yaml

    class StrictLoader(yaml.SafeLoader):
        """같은 매핑 안에 같은 키가 두 번 나오면 실패시킨다."""

        def construct_mapping(self, node, deep=False):
            if isinstance(node, yaml.MappingNode):
                seen = set()
                for key_node, _ in node.value:
                    key = self.construct_object(key_node, deep=True)
                    if key in seen:
                        raise yaml.constructor.ConstructorError(
                            "while constructing a mapping", node.start_mark,
                            f"중복 키 {key!r}", key_node.start_mark)
                    seen.add(key)
            return super().construct_mapping(node, deep=deep)

    return StrictLoader


def _target_files():
    """워크플로 파일(.github/workflows)과 composite action 파일(.github/actions 아래 action.yml/.yaml)."""
    files = [p for p in WORKFLOW_DIR.iterdir() if p.suffix in (".yml", ".yaml")]
    for pattern in ("action.yml", "action.yaml"):
        files.extend(ACTIONS_DIR.rglob(pattern))
    return sorted(files)


class WorkflowYamlParseTest(unittest.TestCase):
    def test_every_workflow_and_action_file_parses_as_yaml(self):
        import yaml

        loader = _strict_loader()
        files = _target_files()
        self.assertTrue(any(p.parent == WORKFLOW_DIR for p in files), "워크플로 파일을 하나도 찾지 못했다")

        failures = []
        for path in files:
            rel = path.relative_to(REPO)
            try:
                parsed = yaml.load(path.read_text(encoding="utf-8"), Loader=loader)
            except yaml.YAMLError as exc:
                failures.append(
                    f"{rel}: {_parse_error_location(exc)}: {exc.problem or exc}"
                )
                continue
            if not isinstance(parsed, dict):
                failures.append(f"{rel}: 최상위가 매핑이 아니다")
                continue
            if path.parent == WORKFLOW_DIR and "jobs" not in parsed:
                failures.append(f"{rel}: 워크플로인데 jobs 키가 없다")
            if path.parent != WORKFLOW_DIR and "runs" not in parsed:
                failures.append(f"{rel}: action인데 runs 키가 없다")

        self.assertEqual(
            failures,
            [],
            "YAML로 읽히지 않거나 구조가 빠진 파일이 있다. 평문 값에 ': ' 또는 ' #'가 있으면 작은따옴표로 감싼다:\n"
            + "\n".join(failures),
        )

    def test_real_composite_action_is_in_the_checked_set(self):
        # The dev-terraform-plan action is a real file. The check must read it, not skip it.
        action = ACTIONS_DIR / "dev-terraform-plan" / "action.yml"
        self.assertTrue(action.is_file(), f"{action} is missing")
        self.assertIn(action, _target_files())

    def test_error_reporting_points_at_the_bad_line(self):
        # 실패 보고 경로 자체가 위치를 내는지 고정한다. 실제 워크플로와 무관한 합성 입력이다.
        import yaml

        bad = "on:\n  workflow_call:\n    inputs:\n      x:\n        description: a: b\n"
        with self.assertRaises(yaml.YAMLError) as ctx:
            yaml.safe_load(bad)
        self.assertEqual(_parse_error_location(ctx.exception), "5행 23열")

    def test_strict_loader_rejects_duplicate_keys(self):
        import yaml

        with self.assertRaises(yaml.YAMLError):
            yaml.load("jobs: 1\njobs: 2\n", Loader=_strict_loader())

    def test_strict_loader_accepts_normal_workflow_text(self):
        import yaml

        doc = yaml.load("on: push\njobs:\n  a:\n    runs-on: x\n", Loader=_strict_loader())
        self.assertIn("jobs", doc)


if __name__ == "__main__":
    unittest.main()
