"""Guard: every job that can get AWS credentials (id-token: write) runs only on main.

Why: DEV AWS trust binds the GitHub OIDC `sub` to environments, not to branches (see
docs/decisions/0001 and 0002). So a job on a PR or dev branch that is not gated would get the
admin role. The `if:` gate on each AWS job is the only thing keeping dev and PR runs off AWS.

Rules:
- A job with effective `id-token: write` (its own permissions, or inherited from the workflow) must
  have an `if:` that contains `refs/heads/main`.
- A reusable job (workflow_call) may instead be covered by its callers in this repo: every caller
  job that `uses:` the file must be gated. A workflow_call job with no in-repo caller is a violation
  unless it is listed in EXEMPT_JOBS with a reason.

Run: python3 -B -m unittest discover -s .github/scripts -p 'test_aws_jobs_main_only.py' -v
No AWS, Terraform, or network access. Uses PyYAML when installed. Otherwise it uses a small
indentation parser that covers the block-mapping shapes used in this repo. Both parsers are run
against the synthetic cases, so the fallback cannot silently pass.
"""

import re
import shutil
import tempfile
import unittest
from pathlib import Path

try:
    import yaml
except ImportError:  # PyYAML is optional in CI; the fallback parser covers this repo's shapes.
    yaml = None

HERE = Path(__file__).resolve().parent
REPO = HERE.parents[1]
WORKFLOWS = REPO / ".github" / "workflows"
GATE = "refs/heads/main"

# (workflow file, job id) -> reason. Only workflow_call jobs may be listed.
EXEMPT_JOBS = {
    ("dev-ecs-release.yml", "publish"): (
        "Reusable release job. No caller exists in this repo, so the main gate cannot be checked here. "
        "Its callers may live in other repos (NOT_VERIFIED from this repo). Access relies on the "
        "dev-<service>-publish environment and the OIDC sub binding, not on a branch gate. Tracked as residual risk."
    ),
    ("dev-ecs-release.yml", "deploy"): (
        "Same as publish: no in-repo caller, deploy gated only by inputs.deploy_enabled. "
        "Residual risk; see publish."
    ),
}


# ---------- parsing ----------

def _yaml_load(text):
    return yaml.safe_load(text)


_KEY = re.compile(r"^(?P<key>[A-Za-z0-9_][A-Za-z0-9_.\-]*|'[^']*'|\"[^\"]*\"):(?:\s+(?P<val>.*))?$")


def _indent(line):
    return len(line) - len(line.lstrip(" "))


def _skip_deeper(lines, i, indent):
    while i < len(lines):
        s = lines[i].strip()
        if s and not s.startswith("#") and _indent(lines[i]) <= indent:
            break
        i += 1
    return i


def _block(lines, i, indent):
    out = {}
    while i < len(lines):
        raw = lines[i]
        s = raw.strip()
        if not s or s.startswith("#"):
            i += 1
            continue
        cur = _indent(raw)
        if cur < indent:
            break
        if cur > indent:  # stray deeper line, only reachable inside opaque blocks
            i += 1
            continue
        if s == "-" or s.startswith("- "):  # list: opaque, we do not need list contents
            i = _skip_deeper(lines, i + 1, cur)
            continue
        m = _KEY.match(s)
        if not m:
            i += 1
            continue
        key = m.group("key").strip("'\"")
        val = (m.group("val") or "").strip()
        if val.startswith("#"):
            val = ""
        if val in ("|", ">", "|-", ">-", "|+", ">+"):
            out[key] = val
            i = _skip_deeper(lines, i + 1, cur)
            continue
        if val == "":
            j = i + 1
            while j < len(lines) and (not lines[j].strip() or lines[j].strip().startswith("#")):
                j += 1
            if j < len(lines) and _indent(lines[j]) > cur:
                child, i = _block(lines, j, _indent(lines[j]))
                out[key] = child
            else:
                out[key] = None  # includes "key:" followed by a list at the same indent
                i = j
            continue
        out[key] = {} if val == "{}" else val.strip("'\"")
        i += 1
    return out, i


def _mini_parse(text):
    doc, _ = _block(text.splitlines(), 0, 0)
    return doc


LOADERS = {"fallback": _mini_parse}
if yaml is not None:
    LOADERS["pyyaml"] = _yaml_load


# ---------- rules ----------

def _jobs(doc):
    jobs = doc.get("jobs") if isinstance(doc, dict) else None
    if not isinstance(jobs, dict):
        return {}
    return {k: (v if isinstance(v, dict) else {}) for k, v in jobs.items()}


def _is_workflow_call(doc):
    on = doc.get("on", doc.get(True)) if isinstance(doc, dict) else None
    return isinstance(on, dict) and "workflow_call" in on


def _has_aws_credentials(job, workflow_perms):
    perms = job["permissions"] if "permissions" in job else workflow_perms
    if perms == "write-all":
        return True
    return isinstance(perms, dict) and perms.get("id-token") == "write"


def _gated(job):
    return GATE in str(job.get("if", ""))


def _callers_of(name, docs):
    target = f"./.github/workflows/{name}"
    return [
        (caller_file, job_id, job)
        for caller_file, cdoc in docs.items()
        for job_id, job in _jobs(cdoc).items()
        if job.get("uses") == target
    ]


def violations(name, doc, docs):
    """Return violation strings for one workflow. docs maps every repo workflow name to its parsed doc."""
    out = []
    workflow_perms = doc.get("permissions") if isinstance(doc, dict) else None
    for job_id, job in _jobs(doc).items():
        if not _has_aws_credentials(job, workflow_perms):
            continue
        if _gated(job):
            continue
        if _is_workflow_call(doc):
            if (name, job_id) in EXEMPT_JOBS:
                continue
            callers = _callers_of(name, docs)
            if callers and all(_gated(cjob) for _, _, cjob in callers):
                continue
            where = "no in-repo caller" if not callers else "ungated in-repo caller(s)"
            out.append(f"{name}:{job_id}: AWS-capable reusable job without main gate ({where})")
        else:
            out.append(f"{name}:{job_id}: id-token: write without '{GATE}' in if:")
    return out


def aws_jobs(docs):
    """Set of (file, job) pairs with effective id-token: write. Used to prove the scanner sees real jobs."""
    found = set()
    for name, doc in docs.items():
        wp = doc.get("permissions") if isinstance(doc, dict) else None
        for job_id, job in _jobs(doc).items():
            if _has_aws_credentials(job, wp):
                found.add((name, job_id))
    return found


def scan_dir(path, loader):
    files = sorted(list(Path(path).glob("*.yml")) + list(Path(path).glob("*.yaml")))
    docs = {p.name: loader(p.read_text(encoding="utf-8")) for p in files}
    result = []
    for name, doc in docs.items():
        result += violations(name, doc, docs)
    return result, docs


# ---------- tests ----------

class RepoWorkflowsTest(unittest.TestCase):
    def test_every_aws_capable_job_is_main_gated(self):
        for label, loader in LOADERS.items():
            with self.subTest(parser=label):
                found, _ = scan_dir(WORKFLOWS, loader)
                self.assertEqual(found, [], "AWS-capable jobs must be gated on refs/heads/main")

    def test_scanner_sees_the_known_aws_jobs(self):
        # Guards against a vacuous pass: if parsing breaks, no AWS job is found and the test above passes.
        expected = {
            ("dev-platform-plan.yml", "plan"),
            ("dev-platform-plan.yml", "apply"),
            ("dev-shared-plan.yml", "diagnostics"),
            ("dev-shared-plan.yml", "plan"),
            ("dev-shared-plan.yml", "apply"),
            ("dev-terraform-apply.yml", "apply"),
            ("dev-github-settings-plan.yml", "plan"),
            ("dev-github-settings-apply.yml", "plan"),
            ("dev-github-settings-apply.yml", "apply"),
            ("dev-ecs-release.yml", "publish"),
            ("dev-ecs-release.yml", "deploy"),
        }
        for label, loader in LOADERS.items():
            with self.subTest(parser=label):
                _, docs = scan_dir(WORKFLOWS, loader)
                self.assertTrue(expected <= aws_jobs(docs), f"missing: {expected - aws_jobs(docs)}")

    def test_pull_request_workflows_do_not_reach_aws_jobs(self):
        # ADR 0001: PR runs get no AWS. dev-github-settings-plan.yml is PR-triggered, so its AWS job
        # must stay limited to workflow_dispatch on main. Pin that condition so a PR path cannot be added silently.
        _, docs = scan_dir(WORKFLOWS, _mini_parse)
        for name, doc in docs.items():
            on = doc.get("on", doc.get(True)) if isinstance(doc, dict) else None
            if not (isinstance(on, dict) and "pull_request" in on):
                continue
            wp = doc.get("permissions") if isinstance(doc, dict) else None
            for job_id, job in _jobs(doc).items():
                if _has_aws_credentials(job, wp):
                    cond = str(job.get("if", ""))
                    self.assertIn("github.event_name == 'workflow_dispatch'", cond, f"{name}:{job_id}")
                    self.assertNotIn("pull_request", cond, f"{name}:{job_id}")

    def test_exemptions_point_to_real_reusable_jobs(self):
        for label, loader in LOADERS.items():
            with self.subTest(parser=label):
                _, docs = scan_dir(WORKFLOWS, loader)
                for (name, job_id), reason in EXEMPT_JOBS.items():
                    self.assertTrue(reason.strip(), f"{name}:{job_id} exemption needs a reason")
                    self.assertIn(name, docs, f"stale exemption: {name} no longer exists")
                    self.assertTrue(_is_workflow_call(docs[name]), f"{name} is not workflow_call")
                    self.assertIn(job_id, _jobs(docs[name]), f"stale exemption: {name}:{job_id}")

    def test_exempt_release_file_has_no_in_repo_caller(self):
        # If an in-repo caller appears, the exemption must be removed and the caller's gate checked instead.
        _, docs = scan_dir(WORKFLOWS, _mini_parse)
        self.assertEqual(_callers_of("dev-ecs-release.yml", docs), [])


class SyntheticYamlTest(unittest.TestCase):
    """Each case runs with every available parser."""

    def check(self, text, name="wf.yml", docs_extra=None):
        results = {}
        for label, loader in LOADERS.items():
            docs = {name: loader(text)}
            for extra_name, extra_text in (docs_extra or {}).items():
                docs[extra_name] = loader(extra_text)
            results[label] = violations(name, docs[name], docs)
        return results

    def assert_clean(self, text, **kw):
        for label, v in self.check(text, **kw).items():
            self.assertEqual(v, [], f"[{label}] expected no violations")

    def assert_flagged(self, text, needle, **kw):
        for label, v in self.check(text, **kw).items():
            self.assertTrue(any(needle in x for x in v), f"[{label}] expected '{needle}' in {v}")

    def test_ungated_push_job_with_id_token_fails(self):
        text = """
name: x
on:
  push:
    branches: [main, dev]
jobs:
  plan:
    if: ${{ github.event_name == 'push' }}
    runs-on: ubuntu-latest
    environment: dev-plan
    permissions:
      contents: read
      id-token: write
    steps:
      - run: echo hi
"""
        self.assert_flagged(text, "wf.yml:plan")

    def test_gated_push_job_with_id_token_passes(self):
        text = """
name: x
on:
  push:
jobs:
  plan:
    if: ${{ github.event_name == 'push' && github.ref == 'refs/heads/main' }}
    runs-on: ubuntu-latest
    permissions:
      id-token: write
    steps:
      - run: echo hi
"""
        self.assert_clean(text)

    def test_workflow_level_id_token_is_inherited_by_jobs(self):
        text = """
name: x
on:
  push:
permissions:
  contents: read
  id-token: write
jobs:
  deploy:
    runs-on: ubuntu-latest
    steps:
      - run: echo hi
"""
        self.assert_flagged(text, "wf.yml:deploy")

    def test_job_level_permissions_override_without_id_token_passes(self):
        text = """
name: x
on:
  push:
permissions:
  contents: read
  id-token: write
jobs:
  lint:
    permissions:
      contents: read
    runs-on: ubuntu-latest
    steps:
      - run: echo hi
"""
        self.assert_clean(text)

    def test_workflow_call_job_without_gate_or_caller_fails(self):
        text = """
name: callee
on:
  workflow_call:
jobs:
  publish:
    permissions:
      id-token: write
    runs-on: ubuntu-latest
    steps:
      - run: echo hi
"""
        self.assert_flagged(text, "no in-repo caller", name="callee.yml")

    def test_workflow_call_job_with_ungated_caller_fails(self):
        callee = """
name: callee
on:
  workflow_call:
jobs:
  publish:
    permissions:
      id-token: write
    runs-on: ubuntu-latest
    steps:
      - run: echo hi
"""
        caller = """
name: caller
on:
  push:
jobs:
  go:
    uses: ./.github/workflows/callee.yml
"""
        self.assert_flagged(callee, "ungated in-repo caller", name="callee.yml", docs_extra={"caller.yml": caller})

    def test_workflow_call_job_with_gated_caller_passes(self):
        callee = """
name: callee
on:
  workflow_call:
jobs:
  apply:
    permissions:
      id-token: write
    runs-on: ubuntu-latest
    steps:
      - run: echo hi
"""
        caller = """
name: caller
on:
  push:
jobs:
  go:
    if: ${{ github.ref == 'refs/heads/main' }}
    uses: ./.github/workflows/callee.yml
"""
        self.assert_clean(callee, name="callee.yml", docs_extra={"caller.yml": caller})

    def test_fallback_parser_reads_block_scalars_and_lists(self):
        text = """
name: x
on:
  push:
jobs:
  plan:
    runs-on: ubuntu-latest
    steps:
      - name: script
        run: |
          if: nope
          permissions:
            id-token: write
    permissions:
      contents: read
"""
        docs = _mini_parse(text)
        job = docs["jobs"]["plan"]
        self.assertEqual(job["permissions"], {"contents": "read"})
        self.assertNotIn("if", job)
        self.assertFalse(_has_aws_credentials(job, None))


class CounterexampleCopyTest(unittest.TestCase):
    """Copy the real workflows to a tmp dir, remove the main gate from one plan workflow, and expect a failure."""

    def test_removed_gate_in_copied_workflow_is_detected(self):
        for label, loader in LOADERS.items():
            with self.subTest(parser=label):
                with tempfile.TemporaryDirectory() as tmp:
                    tmp_path = Path(tmp)
                    for src in WORKFLOWS.glob("*.yml"):
                        shutil.copy(src, tmp_path / src.name)
                    clean, _ = scan_dir(tmp_path, loader)
                    self.assertEqual(clean, [], "copy must start clean")

                    target = tmp_path / "dev-platform-plan.yml"
                    text = target.read_text(encoding="utf-8")
                    mutated = text.replace(f" && github.ref == '{GATE}'", "")
                    self.assertNotEqual(mutated, text, "mutation must change the file")
                    target.write_text(mutated, encoding="utf-8")

                    found, _ = scan_dir(tmp_path, loader)
                    self.assertTrue(
                        any(v.startswith("dev-platform-plan.yml:plan") for v in found),
                        f"gate removal must fail the scan, got {found}",
                    )


if __name__ == "__main__":
    unittest.main()
