#!/usr/bin/env python3
"""RPL-499 G5 read-only checks for the admin role ranikun-dev-terraform-ci.

Prints only fixed check texts, counts and PASS/FAIL/NO_EVIDENCE/UNKNOWN. Never prints ARNs, account IDs or subjects.

  trust:      stdin = output of
              aws iam get-role --role-name ranikun-dev-terraform-ci --query Role.AssumeRolePolicyDocument --output json
              Validated against the exact contract in environments/dev/github-terraform-apply/main.tf (ci_trust):
              one Allow statement, GitHub OIDC provider, Action sts:AssumeRoleWithWebIdentity, StringEquals aud
              sts.amazonaws.com, and sub exactly the dev-infra-apply subject. No wildcard, no extra statement, no dev-plan.
              PASS (exit 0) or FAIL (exit 1).
  cloudtrail: stdin = output of
              aws cloudtrail lookup-events --lookup-attributes AttributeKey=EventName,AttributeValue=AssumeRoleWithWebIdentity \
                --start-time <G5 time> --output json
              Counts only events whose requestParameters.roleArn ends with :role/ranikun-dev-terraform-ci exactly and whose
              subject is exactly the dev-plan subject of this repository.
              FAIL (exit 1): any counted event without errorCode AccessDenied.
              UNKNOWN (exit 3): an AssumeRoleWithWebIdentity event or the input is missing fields. Not a pass.
              NO_EVIDENCE (exit 2): no counted event. Not a pass.
              PASS (exit 0): at least one counted event, all AccessDenied, and no unknown event.

The subject constants below must match github_repository_owner_id and github_repository_id in
environments/dev/github-terraform-apply/variables.tf.
"""
import json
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
PROVIDER_RE = re.compile(r"^arn:aws:iam::\d{12}:oidc-provider/token\.actions\.githubusercontent\.com$")
ADMIN_ROLE_RE = re.compile(r"^arn:aws:iam::\d{12}:role/" + re.escape(ADMIN_ROLE) + r"$")
EXIT = {"PASS": 0, "FAIL": 1, "NO_EVIDENCE": 2, "UNKNOWN": 3}


def trust_failures(doc):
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
    provider = principal.get("Federated") if isinstance(principal, dict) else None
    if not (isinstance(principal, dict) and set(principal) == {"Federated"}
            and isinstance(provider, str) and PROVIDER_RE.match(provider)):
        fails.append("Principal is not the GitHub OIDC provider")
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


def check_trust(doc):
    fails = trust_failures(doc)
    return ("PASS" if not fails else "FAIL"), fails


def _parse_event(item):
    raw = item.get("CloudTrailEvent") if isinstance(item, dict) else None
    if isinstance(raw, str):
        raw = json.loads(raw)
    return raw if isinstance(raw, dict) else None


def check_cloudtrail(lookup):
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
        if not ADMIN_ROLE_RE.match(req["roleArn"]) or ident["userName"] != PLAN_SUB:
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
    if len(argv) != 2 or argv[1] not in ("trust", "cloudtrail"):
        print("usage: check_g5_admin_trust.py trust|cloudtrail < json", file=sys.stderr)
        return 64
    try:
        data = json.load(sys.stdin)
    except ValueError:
        print("input is not valid JSON")
        print("UNKNOWN")
        return EXIT["UNKNOWN"]
    if argv[1] == "trust":
        result, fails = check_trust(data)
        for reason in fails:
            print("check failed: " + reason)
        print(result)
        return EXIT[result]
    result, count = check_cloudtrail(data)
    print(f"admin-role dev-plan {EVENT} events counted: {count}")
    print(result)
    return EXIT[result]


if __name__ == "__main__":
    sys.exit(main(sys.argv))
