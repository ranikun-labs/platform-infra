"""Guard: every job that can get AWS credentials (id-token: write) runs only on main.

Why: DEV AWS trust binds the GitHub OIDC `sub` to environments, not to branches (see
docs/decisions/0001). So a job on a PR or any non-main branch that is not gated would get the
admin role. The `if:` gate on each AWS job is the only thing keeping non-main and PR runs off AWS.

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

# (workflow file, job id) -> reason. These jobs get an id-token in environment dev-plan but assume no AWS role.
# A test pins that their text has no role-to-assume or configure-aws-credentials step.
NO_AWS_ROLE_JOBS = {
    ("dev-shared-plan.yml", "diagnostics"): (
        "Prints filtered OIDC metadata only (oidc_claim_diagnostics.py). No role-to-assume. Its if: uses "
        "`(event_name != workflow_dispatch || ref == main)`, which the strict gate rejects. Triggers are push on main "
        "and workflow_dispatch limited to main by the same if:. A future AWS step here must fail the pinning test."
    ),
}


# ---------- parsing ----------

def _yaml_load(text):
    return yaml.safe_load(text)


_KEY = re.compile(r"^(?P<key>[A-Za-z0-9_][A-Za-z0-9_.\-]*|'[^']*'|\"[^\"]*\"):(?:\s+(?P<val>.*))?$")


class ParseError(Exception):
    """The fallback parser met a structure it does not model. It fails closed instead of guessing."""


def _indent(line):
    if "\t" in line[: len(line) - len(line.lstrip(" \t"))]:
        raise ParseError(f"tab indentation: {line!r}")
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
        if cur > indent:  # deeper line after a scalar or outside an opaque block: not modeled
            raise ParseError(f"unexpected deeper line: {raw!r}")
        if s == "-" or s.startswith("- "):  # list: opaque, we do not need list contents
            i = _skip_deeper(lines, i + 1, cur)
            continue
        m = _KEY.match(s)
        if not m:
            raise ParseError(f"unmodeled line: {raw!r}")
        key = m.group("key").strip("'\"")
        val = (m.group("val") or "").strip()
        if val.startswith("#"):
            val = ""
        if val[:1] in ("{", "&", "*", "!") and val != "{}":
            raise ParseError(f"unmodeled value for {key}: {val!r}")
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


GATE_ATOM = "github.ref == 'refs/heads/main'"
_NEG_REF = re.compile(r"github\.ref\s*!=|!\s*\(?\s*github\.ref\b")


def _split_top(expr, op):
    """Split expr on op at paren depth 0 and outside single quotes. None if brackets or quotes are unbalanced."""
    parts, buf, depth, quoted, i = [], [], 0, False, 0
    while i < len(expr):
        c = expr[i]
        if c == "'":
            quoted = not quoted
        elif not quoted:
            if c == "(":
                depth += 1
            elif c == ")":
                depth -= 1
                if depth < 0:
                    return None
            elif depth == 0 and expr.startswith(op, i):
                parts.append("".join(buf).strip())
                buf = []
                i += len(op)
                continue
        buf.append(c)
        i += 1
    if depth != 0 or quoted:
        return None
    parts.append("".join(buf).strip())
    return parts


def _gated(job):
    """Strict gate: the whole if is ${{ ... }}, with no top-level ||, and GATE_ATOM is one of its && conjuncts.

    Anything else fails closed: negation of github.ref, an OR at top level, a ref that appears only inside a
    string literal, a bare expression without the ${{ }} wrapper, or a non-string if. The gate is then not
    proven, so the job is a violation. Parentheses are allowed only inside other conjuncts (for example
    always() && (needs.x.result == 'success' || ...) && ... && GATE_ATOM).
    """
    raw = job.get("if")
    if not isinstance(raw, str):
        return False
    m = re.fullmatch(r"\$\{\{(.*)\}\}", raw.strip(), re.S)
    if not m:
        return False
    expr = m.group(1).strip()
    if "${{" in expr or "}}" in expr:
        return False
    top_or = _split_top(expr, "||")
    conj = _split_top(expr, "&&")
    if top_or is None or conj is None or len(top_or) > 1:
        return False
    if any(_NEG_REF.search(c) for c in conj):
        return False
    return GATE_ATOM in [" ".join(c.split()) for c in conj]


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
        if (name, job_id) in NO_AWS_ROLE_JOBS:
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

    def test_no_aws_role_exemptions_really_assume_no_role(self):
        # The exemption is only valid while the job has no AWS role step. Checked on the raw job text.
        for (name, job_id), reason in NO_AWS_ROLE_JOBS.items():
            with self.subTest(job=f"{name}:{job_id}"):
                self.assertTrue(reason.strip())
                text = (WORKFLOWS / name).read_text(encoding="utf-8")
                start = text.index(f"\n  {job_id}:\n") + 1
                nxt = re.search(r"\n  [A-Za-z0-9_-]+:\n", text[start + 1:])
                body = text[start: start + 1 + nxt.start()] if nxt else text[start:]
                self.assertNotIn("role-to-assume", body)
                self.assertNotIn("configure-aws-credentials", body)

    def test_fallback_parser_models_every_repo_workflow(self):
        # The fallback must parse the real files without ParseError, so the fallback case never silently skips.
        for path in WORKFLOWS.glob("*.yml"):
            with self.subTest(file=path.name):
                _mini_parse(path.read_text(encoding="utf-8"))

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


class GateExpressionTest(unittest.TestCase):
    """Unit cases for the strict gate. Accepted forms are the ones the repo uses; everything else must fail."""

    ACCEPT = [
        "${{ github.ref == 'refs/heads/main' }}",
        "${{ github.event_name == 'push' && github.ref == 'refs/heads/main' }}",
        "${{ github.event_name == 'push' && github.repository == 'o/r' && github.ref == 'refs/heads/main' && needs.plan.outputs.has_changes == 'true' }}",
        "${{ always() && (needs.d.result == 'success' || needs.d.result == 'skipped') && github.event_name == 'push' && github.ref == 'refs/heads/main' }}",
    ]
    REJECT = [
        "${{ github.ref != 'refs/heads/main' }}",                       # negation
        "${{ !(github.ref == 'refs/heads/main') }}",                    # negation of group
        "${{ !github.ref == 'refs/heads/main' }}",                      # negation, odd spacing
        "${{ github.ref == 'refs/heads/main' || github.event_name == 'push' }}",  # top-level OR
        "${{ github.event_name == 'push' || github.ref == 'refs/heads/main' }}",  # OR, ref on the right
        "${{ (github.ref == 'refs/heads/main' || true) }}",             # OR hidden in a group, still the only conjunct
        "${{ github.event_name == 'refs/heads/main' }}",                # ref only inside a string
        "${{ github.event_name == 'push' && 'refs/heads/main' == 'refs/heads/main' }}",  # string, not github.ref
        "github.ref == 'refs/heads/main'",                              # no ${{ }} wrapper
        "${{ github.ref == 'refs/heads/main' && github.ref != 'refs/heads/dev' }}",  # extra negated ref term
        "${{ github.ref == 'refs/heads/mainx' }}",                      # near-miss value
        "${{ github.ref == 'refs/heads/main' ",                         # unbalanced wrapper
        "${{ (github.ref == 'refs/heads/main' }}",                      # unbalanced parenthesis
        True,                                                           # non-string if
        None,                                                           # missing if
    ]

    def test_accepted_forms(self):
        for expr in self.ACCEPT:
            with self.subTest(expr=expr):
                self.assertTrue(_gated({"if": expr}))

    def test_rejected_forms(self):
        for expr in self.REJECT:
            with self.subTest(expr=expr):
                self.assertFalse(_gated({"if": expr}))


class GateCounterexampleTest(unittest.TestCase):
    """Synthetic workflows that must be flagged. Each runs on every available parser."""

    def _violations(self, text, name="wf.yml", extra=None):
        out = {}
        for label, loader in LOADERS.items():
            docs = {name: loader(text)}
            for k, v in (extra or {}).items():
                docs[k] = loader(v)
            out[label] = violations(name, docs[name], docs)
        return out

    def _flagged(self, text, needle, **kw):
        for label, v in self._violations(text, **kw).items():
            with self.subTest(parser=label):
                self.assertTrue(any(needle in x for x in v), f"expected '{needle}' in {v}")

    def test_negated_ref_gate_fails(self):
        text = """
name: x
on:
  push:
jobs:
  plan:
    if: ${{ github.event_name == 'push' && github.ref != 'refs/heads/main' }}
    permissions:
      id-token: write
    runs-on: ubuntu-latest
"""
        self._flagged(text, "wf.yml:plan")

    def test_or_gate_fails(self):
        text = """
name: x
on:
  push:
jobs:
  plan:
    if: ${{ github.ref == 'refs/heads/main' || github.event_name == 'push' }}
    permissions:
      id-token: write
    runs-on: ubuntu-latest
"""
        self._flagged(text, "wf.yml:plan")

    def test_bare_string_gate_fails(self):
        text = """
name: x
on:
  push:
jobs:
  plan:
    if: ${{ github.event_name == 'refs/heads/main' }}
    permissions:
      id-token: write
    runs-on: ubuntu-latest
"""
        self._flagged(text, "wf.yml:plan")

    def test_workflow_level_inheritance_with_negated_gate_fails(self):
        text = """
name: x
on:
  push:
permissions:
  id-token: write
jobs:
  deploy:
    if: ${{ github.ref != 'refs/heads/main' }}
    runs-on: ubuntu-latest
"""
        self._flagged(text, "wf.yml:deploy")

    def test_reusable_with_ungated_caller_fails(self):
        callee = """
name: callee
on:
  workflow_call:
jobs:
  apply:
    permissions:
      id-token: write
    runs-on: ubuntu-latest
"""
        caller = """
name: caller
on:
  push:
jobs:
  go:
    uses: ./.github/workflows/callee.yml
"""
        self._flagged(callee, "ungated in-repo caller", name="callee.yml", extra={"caller.yml": caller})

    def test_reusable_with_negated_caller_gate_fails(self):
        callee = """
name: callee
on:
  workflow_call:
jobs:
  apply:
    permissions:
      id-token: write
    runs-on: ubuntu-latest
"""
        caller = """
name: caller
on:
  push:
jobs:
  go:
    if: ${{ github.ref != 'refs/heads/main' }}
    uses: ./.github/workflows/callee.yml
"""
        self._flagged(callee, "ungated in-repo caller", name="callee.yml", extra={"caller.yml": caller})


class FailClosedParserTest(unittest.TestCase):
    """The fallback parser must raise on structure it does not model, so the scan fails instead of passing."""

    CASES = {
        "tab indentation": "name: x\njobs:\n\tplan:\n\t\truns-on: x\n",
        "flow permissions": "name: x\njobs:\n  plan:\n    permissions: {id-token: write}\n    runs-on: x\n",
        "anchor value": "name: x\njobs:\n  plan:\n    runs-on: &r x\n",
        "stray deeper line": "name: x\njobs:\n  plan:\n    runs-on: x\n      extra: y\n",
        "line without key": "name: x\njobs:\n  plan:\n    just words\n",
    }

    def test_unmodeled_structures_raise(self):
        for label, text in self.CASES.items():
            with self.subTest(case=label):
                with self.assertRaises(ParseError):
                    _mini_parse(text)

    def test_scan_of_unparseable_workflow_raises(self):
        with tempfile.TemporaryDirectory() as tmp:
            (Path(tmp) / "bad.yml").write_text(self.CASES["flow permissions"], encoding="utf-8")
            with self.assertRaises(ParseError):
                scan_dir(tmp, _mini_parse)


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
