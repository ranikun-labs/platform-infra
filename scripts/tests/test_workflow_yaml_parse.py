"""Every workflow and composite action under .github/ must parse as YAML with a real parser (RPL-249).

The other workflow tests read the files as text (regex and substring checks). Those cannot see a plain scalar that
breaks YAML, for example an unquoted description that contains ": ". GitHub then records a failed run with no jobs
on every push. This test loads each file with PyYAML, which the existing contract tests already use, and rejects
duplicate mapping keys, which the default loader merges silently.

Run: python3 -m unittest discover -s scripts/tests -p 'test_workflow_yaml_parse.py' -v
"""

import unittest
from pathlib import Path

import yaml

REPO = Path(__file__).resolve().parents[2]
GITHUB = REPO / ".github"


class StrictLoader(yaml.SafeLoader):
    """SafeLoader that fails on a repeated key in the same mapping instead of keeping the last value."""

    def construct_mapping(self, node, deep=False):
        if isinstance(node, yaml.MappingNode):
            seen = set()
            for key_node, _ in node.value:
                key = self.construct_object(key_node, deep=True)
                if key in seen:
                    raise yaml.constructor.ConstructorError(
                        "while constructing a mapping", node.start_mark,
                        f"duplicate key {key!r}", key_node.start_mark)
                seen.add(key)
        return super().construct_mapping(node, deep=deep)


def workflow_and_action_files():
    paths = set()
    for pattern in ("*.yml", "*.yaml"):
        paths.update(GITHUB.rglob(pattern))
    return sorted(paths)


def one_line(exc):
    return " ".join(str(exc).split())


class WorkflowYamlParseTest(unittest.TestCase):
    def test_loader_rejects_duplicate_keys(self):
        with self.assertRaises(yaml.YAMLError):
            yaml.load("jobs: 1\njobs: 2\n", Loader=StrictLoader)

    def test_workflow_and_action_files_are_found(self):
        names = {p.name for p in workflow_and_action_files()}
        self.assertIn("dev-ecs-release.yml", names)
        self.assertIn("terraform-validate.yml", names)

    def test_every_workflow_and_action_parses_as_a_mapping(self):
        failures = []
        for path in workflow_and_action_files():
            rel = path.relative_to(REPO).as_posix()
            try:
                doc = yaml.load(path.read_text(encoding="utf-8"), Loader=StrictLoader)
            except yaml.YAMLError as exc:
                failures.append(f"{rel}: {one_line(exc)}")
                continue
            if not isinstance(doc, dict):
                failures.append(f"{rel}: top level is not a mapping")
                continue
            is_workflow = path.parent == GITHUB / "workflows"
            if is_workflow and "jobs" not in doc:
                failures.append(f"{rel}: workflow has no jobs mapping")
            if not is_workflow and "runs" not in doc:
                failures.append(f"{rel}: action has no runs mapping")
        self.assertEqual(failures, [], "\n".join(failures))


if __name__ == "__main__":
    unittest.main()
