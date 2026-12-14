#!/usr/bin/env python3
"""RPL-499 G5 read-only checks for the admin role ranikun-dev-terraform-ci.

Prints only GitHub environment names and PASS/FAIL. Never prints ARNs, account IDs or the subject prefix.

  trust:      stdin = output of
              aws iam get-role --role-name ranikun-dev-terraform-ci --query Role.AssumeRolePolicyDocument --output json
              PASS: dev-infra-apply present and dev-plan absent. Otherwise FAIL (exit 1).
  cloudtrail: stdin = output of
              aws cloudtrail lookup-events --lookup-attributes AttributeKey=EventName,AttributeValue=AssumeRoleWithWebIdentity \
                --start-time <G5 time> --output json
              Only events whose requestParameters.roleArn is the admin role and whose subject is environment dev-plan count.
              PASS: at least one such event, all with errorCode AccessDenied. FAIL: any such event without AccessDenied.
              NO_EVIDENCE (exit 2): no such event; this is not a pass.
"""
import json
import sys

ADMIN_ROLE = "ranikun-dev-terraform-ci"
SUB_KEY = "token.actions.githubusercontent.com:sub"
EVENT = "AssumeRoleWithWebIdentity"


def _env(subject):
    marker = ":environment:"
    return subject.split(marker, 1)[1] if marker in subject else "<non-environment subject>"


def trust_environments(doc):
    statements = doc.get("Statement", [])
    if isinstance(statements, dict):
        statements = [statements]
    envs = set()
    for st in statements:
        if st.get("Effect") != "Allow":
            continue
        actions = st.get("Action", [])
        actions = [actions] if isinstance(actions, str) else actions
        if "sts:AssumeRoleWithWebIdentity" not in actions:
            continue
        for op, cond in (st.get("Condition") or {}).items():
            values = cond.get(SUB_KEY)
            if values is None:
                continue
            for v in [values] if isinstance(values, str) else values:
                envs.add(_env(v))
    return sorted(envs)


def check_trust(doc):
    envs = trust_environments(doc)
    ok = "dev-infra-apply" in envs and "dev-plan" not in envs
    return ("PASS" if ok else "FAIL"), envs


def _is_admin_role_arn(arn):
    return isinstance(arn, str) and arn.startswith("arn:aws:iam::") and arn.endswith(":role/" + ADMIN_ROLE)


def admin_dev_plan_events(lookup):
    out = []
    for item in lookup.get("Events", []):
        raw = item.get("CloudTrailEvent")
        ev = json.loads(raw) if isinstance(raw, str) else (raw or {})
        if ev.get("eventName") != EVENT:
            continue
        if not _is_admin_role_arn((ev.get("requestParameters") or {}).get("roleArn")):
            continue
        subject = (ev.get("userIdentity") or {}).get("userName", "")
        if _env(subject) != "dev-plan":
            continue
        out.append(ev)
    return out


def check_cloudtrail(lookup):
    events = admin_dev_plan_events(lookup)
    if not events:
        return "NO_EVIDENCE", 0
    denied = all(ev.get("errorCode") == "AccessDenied" for ev in events)
    return ("PASS" if denied else "FAIL"), len(events)


def main(argv):
    if len(argv) != 2 or argv[1] not in ("trust", "cloudtrail"):
        print("usage: check_g5_admin_trust.py trust|cloudtrail < json", file=sys.stderr)
        return 64
    data = json.load(sys.stdin)
    if argv[1] == "trust":
        result, envs = check_trust(data)
        print("admin trust environments: " + ", ".join(envs))
        print(result)
        return 0 if result == "PASS" else 1
    result, count = check_cloudtrail(data)
    print(f"admin-role dev-plan {EVENT} events: {count}")
    print(result)
    return {"PASS": 0, "FAIL": 1, "NO_EVIDENCE": 2}[result]


if __name__ == "__main__":
    sys.exit(main(sys.argv))
