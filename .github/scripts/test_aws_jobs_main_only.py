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

Event rule: the AWS job's if needs an exact top-level event conjunct, unless the workflow's triggers are limited to push, workflow_dispatch and workflow_call. In that case a ref-only gate is enough. The old conjunct text follows: `github.event_name == 'push'` or
`github.event_name == 'workflow_dispatch'`. A workflow with a pull_request_target or workflow_run trigger is a
violation for any AWS-capable job. A ref check alone is not enough, because pull_request_target can see refs/heads/main.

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


class ParseError(Exception):
    """The fallback parser met a structure it does not model. It fails closed instead of guessing."""


def _strip_inline_comment(val):
    """Remove a trailing ` # comment` from a plain scalar, or cut a quoted scalar at its closing quote."""
    if val[:1] in ("'", '"'):
        end = val.find(val[0], 1)
        if end == -1:
            raise ParseError(f"unterminated quoted scalar: {val!r}")
        return val[: end + 1]
    m = re.search(r"\s#", val)
    return val[: m.start()].rstrip() if m else val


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
        val = _strip_inline_comment((m.group("val") or "").strip())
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
        if key == "id-token" and val not in ("read", "write", "none"):
            raise ParseError(f"unknown id-token value: {val!r}")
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


EVENT_ATOMS = {"github.event_name == 'push'", "github.event_name == 'workflow_dispatch'"}
UNSAFE_TRIGGERS = {"pull_request_target", "workflow_run"}


def _conjuncts(job):
    """Return the && conjuncts of a strict ${{ }} if, or None if the form is not accepted.

    Rejects: missing ${{ }} wrapper, non-string if, unbalanced brackets or quotes, a top-level ||, and any
    negation touching github.ref. Other conjuncts may contain parentheses (for example an OR on needs results).
    """
    raw = job.get("if")
    if not isinstance(raw, str):
        return None
    m = re.fullmatch(r"\$\{\{(.*)\}\}", raw.strip(), re.S)
    if not m:
        return None
    expr = m.group(1).strip()
    if "${{" in expr or "}}" in expr:
        return None
    top_or = _split_top(expr, "||")
    conj = _split_top(expr, "&&")
    if top_or is None or conj is None or len(top_or) > 1:
        return None
    if any(_NEG_REF.search(c) for c in conj):
        return None
    return [" ".join(c.split()) for c in conj]


SAFE_TRIGGERS = {"push", "workflow_dispatch", "workflow_call"}


def _triggers_limited(doc):
    """True only when every trigger is in SAFE_TRIGGERS. Such a workflow cannot run for a pull_request event."""
    on = doc.get("on", doc.get(True)) if isinstance(doc, dict) else None
    if not isinstance(on, dict) or not on:
        return False
    return set(on) <= SAFE_TRIGGERS


def _gated(job, doc):
    """Strict gate: exact ref conjunct, and either an exact event conjunct (push or workflow_dispatch)
    or a workflow whose triggers are all in SAFE_TRIGGERS.

    The event conjunct, or the trigger limit, is what blocks pull_request_target, where github.ref can still be
    refs/heads/main. pull_request_target itself is rejected separately in violations().
    """
    conj = _conjuncts(job)
    if conj is None or GATE_ATOM not in conj:
        return False
    return any(c in EVENT_ATOMS for c in conj) or _triggers_limited(doc)


def _unsafe_triggers(doc):
    """Triggers that must not reach an AWS job. An unparseable `on:` form returns a marker (fail closed)."""
    on = doc.get("on", doc.get(True)) if isinstance(doc, dict) else None
    if isinstance(on, dict):
        names = set(on)
    elif isinstance(on, list):
        names = {str(x) for x in on}
    elif isinstance(on, str) and re.fullmatch(r"[a-z_]+", on):
        names = {on}
    else:
        return {"<unparsed on:>"}
    return {n for n in names if n in UNSAFE_TRIGGERS or n == "<unparsed on:>"}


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
    unsafe = _unsafe_triggers(doc)
    for job_id, job in _jobs(doc).items():
        if not _has_aws_credentials(job, workflow_perms):
            continue
        if unsafe:
            out.append(f"{name}:{job_id}: AWS-capable job in a workflow with trigger(s) {sorted(unsafe)}")
            continue
        if _gated(job, doc):
            continue
        if _is_workflow_call(doc):
            if (name, job_id) in EXEMPT_JOBS:
                continue
            callers = _callers_of(name, docs)
            if callers and all(_gated(cjob, docs[cf]) for cf, _, cjob in callers):
                continue
            where = "no in-repo caller" if not callers else "ungated in-repo caller(s)"
            out.append(f"{name}:{job_id}: AWS-capable reusable job without main gate ({where})")
        else:
            out.append(f"{name}:{job_id}: id-token: write without strict main + push/dispatch gate")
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


RELEASE_FILE = "dev-ecs-release.yml"
RELEASE_ROLES = ["${{ vars.DEV_PUBLISHER_ROLE_ARN }}", "${{ vars.DEV_DEPLOYER_ROLE_ARN }}"]
RELEASE_ENVS = ["dev-${{ inputs.service }}-publish", "dev-${{ inputs.service }}-deploy"]


def release_boundary_violations(text):
    """The exemption for dev-ecs-release holds only while triggers, role inputs and environment names stay as pinned."""
    out = []
    on = _mini_parse(text).get("on")
    keys = set(on) if isinstance(on, dict) else {"<unparsed on:>"}
    if keys != {"workflow_call"}:
        out.append(f"triggers must be only workflow_call, got {sorted(keys)}")
    roles = re.findall(r"role-to-assume:\s*(.+?)\s*$", text, re.M)
    if roles != RELEASE_ROLES:
        out.append(f"role inputs changed: {roles}")
    envs = re.findall(r"^\s+environment:\s*(.+?)\s*$", text, re.M)
    if envs != RELEASE_ENVS:
        out.append(f"environment names changed: {envs}")
    return out


# ---------- tests ----------

class DiagnosticsSemanticsTest(unittest.TestCase):
    """dev-shared-plan diagnostics must run for push and workflow_dispatch on main (its old semantics)."""

    PATH = WORKFLOWS / "dev-shared-plan.yml"

    def test_diagnostics_runs_for_push_and_dispatch_on_main(self):
        text = self.PATH.read_text(encoding="utf-8")
        for label, loader in LOADERS.items():
            with self.subTest(parser=label):
                doc = loader(text)
                on = doc.get("on", doc.get(True))
                self.assertEqual(set(on), {"push", "workflow_dispatch"})
                self.assertIn("main", str(on["push"].get("branches")))
                conj = _conjuncts(_jobs(doc)["diagnostics"])
                self.assertIsNotNone(conj)
                self.assertIn(GATE_ATOM, conj)
                self.assertFalse(any("event_name" in c for c in conj), conj)
                self.assertTrue(_gated(_jobs(doc)["diagnostics"], doc))

    def test_pull_request_trigger_added_to_diagnostics_fails(self):
        text = self.PATH.read_text(encoding="utf-8").replace("on:\n  push:\n", "on:\n  push:\n  pull_request:\n", 1)
        for label, loader in LOADERS.items():
            with self.subTest(parser=label):
                doc = loader(text)
                v = violations("dev-shared-plan.yml", doc, {"dev-shared-plan.yml": doc})
                self.assertTrue(any("diagnostics" in x for x in v), v)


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
    if: ${{ github.event_name == 'push' && github.ref == 'refs/heads/main' }}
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


PR_DOC = {"on": {"push": None, "pull_request": None}}
PUSH_DISPATCH_DOC = {"on": {"push": None, "workflow_dispatch": None}}


class GateExpressionTest(unittest.TestCase):
    def test_ref_only_gate_accepted_only_when_triggers_are_limited(self):
        expr = {"if": "${{ github.ref == 'refs/heads/main' }}"}
        self.assertTrue(_gated(expr, PUSH_DISPATCH_DOC))
        self.assertFalse(_gated(expr, PR_DOC))

    def test_pull_request_target_event_never_passes(self):
        expr = {"if": "${{ github.event_name == 'pull_request_target' && github.ref == 'refs/heads/main' }}"}
        self.assertFalse(_gated(expr, {"on": {"pull_request_target": None}}))
        self.assertFalse(_gated(expr, PR_DOC))

    """Unit cases for the strict gate. Accepted forms are the ones the repo uses; everything else must fail."""

    ACCEPT = [
        "${{ github.event_name == 'workflow_dispatch' && github.ref == 'refs/heads/main' }}",
        "${{ github.event_name == 'push' && github.ref == 'refs/heads/main' }}",
        "${{ github.event_name == 'push' && github.repository == 'o/r' && github.ref == 'refs/heads/main' && needs.plan.outputs.has_changes == 'true' }}",
        "${{ always() && (needs.d.result == 'success' || needs.d.result == 'skipped') && github.event_name == 'push' && github.ref == 'refs/heads/main' }}",
    ]
    REJECT = [
        "${{ github.ref == 'refs/heads/main' }}",                    # ref gate without an event conjunct
        "${{ github.event_name == 'pull_request_target' && github.ref == 'refs/heads/main' }}",  # PR target event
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
                self.assertTrue(_gated({"if": expr}, PR_DOC))

    def test_rejected_forms(self):
        for expr in self.REJECT:
            with self.subTest(expr=expr):
                self.assertFalse(_gated({"if": expr}, PR_DOC))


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


class TriggerAndParserCounterexampleTest(unittest.TestCase):
    """Counterexamples for the event rule, unsafe triggers, inline-comment permissions, and the release boundary."""

    def _violations(self, text, name="wf.yml"):
        out = {}
        for label, loader in LOADERS.items():
            docs = {name: loader(text)}
            out[label] = violations(name, docs[name], docs)
        return out

    def test_pull_request_target_with_main_gated_job_fails(self):
        text = """
name: x
on:
  pull_request_target:
jobs:
  plan:
    if: ${{ github.event_name == 'pull_request_target' && github.ref == 'refs/heads/main' }}
    permissions:
      id-token: write
    runs-on: ubuntu-latest
"""
        for label, v in self._violations(text).items():
            with self.subTest(parser=label):
                self.assertTrue(any("wf.yml:plan" in x for x in v), v)

    def test_ref_only_gate_on_workflow_with_push_and_pull_request_target_fails(self):
        text = """
name: x
on:
  push:
  pull_request_target:
jobs:
  plan:
    if: ${{ github.event_name == 'push' && github.ref == 'refs/heads/main' }}
    permissions:
      id-token: write
    runs-on: ubuntu-latest
"""
        for label, v in self._violations(text).items():
            with self.subTest(parser=label):
                self.assertTrue(any("pull_request_target" in x for x in v), v)

    def test_ref_only_gate_with_pull_request_trigger_fails(self):
        text = """
name: x
on:
  push:
  pull_request:
jobs:
  plan:
    if: ${{ github.ref == 'refs/heads/main' }}
    permissions:
      id-token: write
    runs-on: ubuntu-latest
"""
        for label, v in self._violations(text).items():
            with self.subTest(parser=label):
                self.assertTrue(any("wf.yml:plan" in x for x in v), v)

    def test_inline_comment_write_is_detected(self):
        text = """
name: x
on:
  push:
jobs:
  deploy:
    permissions:
      id-token: write # needs AWS for deploy
    runs-on: ubuntu-latest
"""
        for label, v in self._violations(text).items():
            with self.subTest(parser=label):
                self.assertTrue(any("wf.yml:deploy" in x for x in v), v)

    def test_inline_comment_with_bad_value_raises_in_fallback(self):
        text = """
name: x
on:
  push:
jobs:
  deploy:
    permissions:
      id-token: wrte # typo
    runs-on: ubuntu-latest
"""
        with self.assertRaises(ParseError):
            _mini_parse(text)

    def test_inline_comment_on_gated_job_passes(self):
        text = """
name: x
on:
  push:
jobs:
  deploy:
    if: ${{ github.event_name == 'push' && github.ref == 'refs/heads/main' }} # main only
    permissions:
      id-token: write # deploy
    runs-on: ubuntu-latest
"""
        for label, v in self._violations(text).items():
            with self.subTest(parser=label):
                self.assertEqual(v, [])


class ReleaseBoundaryPinTest(unittest.TestCase):
    """The dev-ecs-release exemption is pinned to its current boundary. Mutations must fail."""

    def setUp(self):
        self.text = (WORKFLOWS / RELEASE_FILE).read_text(encoding="utf-8")

    def test_real_release_file_matches_pins(self):
        self.assertEqual(release_boundary_violations(self.text), [])

    def test_added_pull_request_trigger_fails(self):
        mutated = self.text.replace("on:\n  workflow_call:", "on:\n  pull_request:\n  workflow_call:", 1)
        self.assertNotEqual(mutated, self.text)
        self.assertTrue(any("triggers" in x for x in release_boundary_violations(mutated)))

    def test_changed_role_input_fails(self):
        mutated = self.text.replace("vars.DEV_DEPLOYER_ROLE_ARN", "vars.DEV_ADMIN_ROLE_ARN", 1)
        self.assertNotEqual(mutated, self.text)
        self.assertTrue(any("role inputs" in x for x in release_boundary_violations(mutated)))

    def test_changed_environment_name_fails(self):
        mutated = self.text.replace("environment: dev-${{ inputs.service }}-deploy", "environment: prod-${{ inputs.service }}-deploy", 1)
        self.assertNotEqual(mutated, self.text)
        self.assertTrue(any("environment names" in x for x in release_boundary_violations(mutated)))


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
