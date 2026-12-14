#!/usr/bin/env python3
"""RPL-499 G5 read-only checks for the admin role ranikun-dev-terraform-ci.

Prints only fixed check texts, counts and PASS/FAIL/NO_EVIDENCE/UNKNOWN. Never prints ARNs, account IDs or subjects.

The DEV account ID is not in the repository (variables.tf has no default). The operator supplies it privately:
  EXPECTED_AWS_ACCOUNT_ID=<12-digit DEV account ID>   (set in the private shell, never echoed, never in argv)
Missing or malformed value: UNKNOWN (exit 3).

  caller:     stdin = output of `aws sts get-caller-identity --output json`
              PASS when Account equals EXPECTED_AWS_ACCOUNT_ID. FAIL (exit 1) on mismatch. UNKNOWN if Account is missing.
  trust:      stdin = output of
              aws iam get-role --role-name ranikun-dev-terraform-ci --query Role.AssumeRolePolicyDocument --output json
              Validated against the exact contract in environments/dev/github-terraform-apply/main.tf (ci_trust):
              one Allow statement, Principal.Federated exactly the OIDC provider of EXPECTED_AWS_ACCOUNT_ID,
              Action sts:AssumeRoleWithWebIdentity, StringEquals aud sts.amazonaws.com, and sub exactly the
              dev-infra-apply subject. No wildcard, no extra statement, no dev-plan.
              PASS (exit 0) or FAIL (exit 1).
  cloudtrail: stdin = output of
              aws cloudtrail lookup-events --lookup-attributes AttributeKey=EventName,AttributeValue=AssumeRoleWithWebIdentity \
                --start-time <G5 time> --output json
              Counts only events whose requestParameters.roleArn is exactly
              arn:aws:iam::<EXPECTED_AWS_ACCOUNT_ID>:role/ranikun-dev-terraform-ci and whose subject is exactly the
              dev-plan subject of this repository. Events of other accounts or roles are ignored.
              FAIL (exit 1): any counted event without errorCode AccessDenied.
              UNKNOWN (exit 3): an AssumeRoleWithWebIdentity event with missing fields or an unparseable subject,
              or unparseable input. Not a pass.
              NO_EVIDENCE (exit 2): no counted event. Not a pass.
              PASS (exit 0): at least one counted event, all AccessDenied, and no unknown event.

The subject constants below must match github_repository_owner_id and github_repository_id in
environments/dev/github-terraform-apply/variables.tf.
"""
import json
import os
import re
import sys

ADMIN_ROLE = "ranikun-dev-terraform-ci"
EVENT = "AssumeRoleWithWebIdentity"
ACTION = "sts:AssumeRoleWithWebIdentity"
AUD_KEY = "token.actions.githubusercontent.com:aud"
SUB_KEY = "token.actions.githubusercontent.com:sub"
AUD = "sts.amazonaws.com"
SUB_PREFIX = "repo:ranikun-labs@211108135/platform-infra@1416285118:environment:"
APPLY_SUB = SUB_PREFIX + "dev-infra-apply"
PLAN_SUB = SUB_PREFIX + "dev-plan"
# Shape of any GitHub OIDC subject with immutable IDs: repo:<owner>@<id>/<repo>@<id>:environment:<name>
SUB_SHAPE_RE = re.compile(r"^repo:[A-Za-z0-9_.-]+@[0-9]+/[A-Za-z0-9_.-]+@[0-9]+:environment:[A-Za-z0-9_.-]+$")
ACCOUNT_RE = re.compile(r"^[0-9]{12}$")
EXPECTED_ACCOUNT_ENV = "EXPECTED_AWS_ACCOUNT_ID"
EXIT = {"PASS": 0, "FAIL": 1, "NO_EVIDENCE": 2, "UNKNOWN": 3}


def expected_account():
    value = os.environ.get(EXPECTED_ACCOUNT_ENV, "")
    return value if ACCOUNT_RE.match(value) else None


def provider_arn(account):
    return f"arn:aws:iam::{account}:oidc-provider/token.actions.githubusercontent.com"


def admin_role_arn(account):
    return f"arn:aws:iam::{account}:role/{ADMIN_ROLE}"


def trust_failures(doc, account):
    """Return fixed reason texts. An empty list means the trust matches the exact contract."""
    if not isinstance(doc, dict):
        return ["policy document is not an object"]
    text = json.dumps(doc)
    if "*" in text or "?" in text:
        return ["wildcard character in policy"]
    statements = doc.get("Statement")
    if isinstance(statements, dict):
        statements = [statements]
    if not isinstance(statements, list) or len(statements) != 1 or not isinstance(statements[0], dict):
        return ["statement count is not exactly one"]
    st = statements[0]
    fails = []
    if st.get("Effect") != "Allow":
        fails.append("Effect is not Allow")
    if st.get("Action") not in (ACTION, [ACTION]):
        fails.append("Action is not exactly sts:AssumeRoleWithWebIdentity")
    principal = st.get("Principal")
    if not (isinstance(principal, dict) and set(principal) == {"Federated"}
            and principal["Federated"] == provider_arn(account)):
        fails.append("Principal is not the GitHub OIDC provider of the expected DEV account")
    cond = st.get("Condition")
    if not (isinstance(cond, dict) and set(cond) == {"StringEquals"}
            and isinstance(cond["StringEquals"], dict)
            and set(cond["StringEquals"]) == {AUD_KEY, SUB_KEY}):
        fails.append("Condition is not exactly StringEquals with aud and sub")
        return fails
    eq = cond["StringEquals"]
    if eq[AUD_KEY] not in (AUD, [AUD]):
        fails.append("aud is not sts.amazonaws.com")
    subs = eq[SUB_KEY]
    subs = [subs] if isinstance(subs, str) else subs
    if not isinstance(subs, list) or PLAN_SUB in subs:
        fails.append("dev-plan subject is still trusted or sub is malformed")
    elif subs != [APPLY_SUB]:
        fails.append("sub is not exactly the dev-infra-apply subject")
    return fails


def check_caller(identity, account):
    """Return (result, reason). The caller account must be the expected DEV account."""
    if not isinstance(identity, dict) or not isinstance(identity.get("Account"), str):
        return "UNKNOWN", "caller identity has no Account field"
    if identity["Account"] != account:
        return "FAIL", "caller account is not the expected DEV account"
    return "PASS", ""


def _parse_event(item):
    raw = item.get("CloudTrailEvent") if isinstance(item, dict) else None
    if isinstance(raw, str):
        raw = json.loads(raw)
    return raw if isinstance(raw, dict) else None


def check_cloudtrail(lookup, account):
    """Return (result, count_of_counted_events). Unknown structure is never PASS."""
    events = lookup.get("Events") if isinstance(lookup, dict) else None
    if not isinstance(events, list):
        return "UNKNOWN", 0
    counted = 0
    all_denied = True
    unknown = False
    for item in events:
        try:
            ev = _parse_event(item)
        except ValueError:
            ev = None
        if ev is None or "eventName" not in ev:
            unknown = True
            continue
        if ev["eventName"] != EVENT:
            continue
        req = ev.get("requestParameters")
        ident = ev.get("userIdentity")
        if not (isinstance(req, dict) and isinstance(req.get("roleArn"), str)
                and isinstance(ident, dict) and isinstance(ident.get("userName"), str)):
            unknown = True
            continue
        if not SUB_SHAPE_RE.match(ident["userName"]):
            unknown = True
            continue
        if req["roleArn"] != admin_role_arn(account) or ident["userName"] != PLAN_SUB:
            continue
        counted += 1
        if ev.get("errorCode") != "AccessDenied":
            all_denied = False
    if counted and not all_denied:
        return "FAIL", counted
    if unknown:
        return "UNKNOWN", counted
    if not counted:
        return "NO_EVIDENCE", 0
    return "PASS", counted


def main(argv):
    if len(argv) != 2 or argv[1] not in ("caller", "trust", "cloudtrail"):
        print("usage: check_g5_admin_trust.py caller|trust|cloudtrail < json", file=sys.stderr)
        return 64
    account = expected_account()
    if account is None:
        print(f"{EXPECTED_ACCOUNT_ENV} is not set to a 12-digit account ID")
        print("UNKNOWN")
        return EXIT["UNKNOWN"]
    try:
        data = json.load(sys.stdin)
    except ValueError:
        print("input is not valid JSON")
        print("UNKNOWN")
        return EXIT["UNKNOWN"]
    if argv[1] == "caller":
        result, reason = check_caller(data, account)
        if reason:
            print("check failed: " + reason)
        print(result)
        return EXIT[result]
    if argv[1] == "trust":
        fails = trust_failures(data, account)
        for reason in fails:
            print("check failed: " + reason)
        result = "PASS" if not fails else "FAIL"
        print(result)
        return EXIT[result]
    result, count = check_cloudtrail(data, account)
    print(f"admin-role dev-plan {EVENT} events counted: {count}")
    print(result)
    return EXIT[result]


if __name__ == "__main__":
    sys.exit(main(sys.argv))
