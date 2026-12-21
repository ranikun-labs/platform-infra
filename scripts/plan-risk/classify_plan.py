#!/usr/bin/env python3
"""Terraform plan 위험 분류기 (RPL-473, 결정 docs/decisions/0003).

⚠ 실행 연결 없음(NOT WIRED): 이 스크립트는 어떤 workflow에서도 호출되지 않는다.
자동 Apply 활성화는 0003의 단계 1(서버 강제 게이트)·단계 2(IAM 역할 분리)가 끝나고
Owner가 승인한 뒤에만 별도 PR로 연결한다. 그 전까지 자동 Apply는 꺼져 있다.

입력: `terraform show -json <planfile>` 출력 (파일 경로 또는 stdin).
옵션:
  --changed-paths FILE  마지막 승인 Apply 이후 바뀐 repo 경로 목록(줄 단위).
  --allowlist FILE      허용 목록 JSON. 생략하면 config/auto-apply-allowlist.json.

출력(stdout): {"tier": "low"|"high", "reasons": [...], "resources": [...]}
종료 코드: 0 = low, 10 = high, 2 = 입력·파싱 오류 (출력 tier는 high, fail closed).

판정 원칙: 하나라도 애매하면 high다. 허용 목록(allowlist)에 든 타입의 생성·수정·no-op만
low가 될 수 있다. 분류기·허용 목록·.github/·scripts/ 경로가 바뀌었으면 입력 plan과
무관하게 high다.
"""

import json
import posixpath
import sys
from pathlib import Path

EXIT_LOW = 0
EXIT_HIGH = 10
EXIT_ERROR = 2

REPO_ROOT = Path(__file__).resolve().parents[2]
DEFAULT_ALLOWLIST = "config/auto-apply-allowlist.json"
SELF_PATH = "scripts/plan-risk/classify_plan.py"

# 위험 계열 접두사. 하나라도 맞으면 허용 목록과 무관하게 high다.
HIGH_RISK_PREFIXES = (
    "aws_iam_",
    "aws_organizations_",
    "aws_kms_",
    "aws_secretsmanager_",
    "aws_security_group",
    "aws_vpc_security_group_",
    "aws_network_acl",
    "aws_route",
    "aws_vpc",
    "aws_subnet",
    "aws_internet_gateway",
    "aws_nat_gateway",
    "aws_lb_listener",
    "aws_apigatewayv2_authorizer",
    "aws_lambda_permission",
    "aws_cognito_",
    "github_",
    "cloudflare_",
)
# 접두사 규칙과 별개로 정확히 일치할 때만 high인 타입 (SecureString 여부는 별도 검사).
SSM_PARAMETER_TYPE = "aws_ssm_parameter"
SSM_SAFE_VALUE_TYPES = ("String", "StringList")

# 자원 변경으로 인정하는 action 집합. 그 밖(read, forget, 알 수 없는 값)은 high다.
CLASSIFIABLE_ACTIONS = {"no-op", "create", "update"}

# 보호 경로: 이 경로 아래(또는 정확히 일치)가 바뀌면 high다.
PROTECTED_PREFIXES = (".github/", "scripts/")
PROTECTED_EXACT = (SELF_PATH, DEFAULT_ALLOWLIST)


class InputError(Exception):
    """입력이 잘못되어 판정할 수 없는 경우 (exit 2)."""


def _normalize_path(raw):
    path = raw.strip().replace("\\", "/")
    if not path:
        return ""
    norm = posixpath.normpath(path)
    if norm.startswith("./"):
        norm = norm[2:]
    return norm.lstrip("/")


def load_allowlist(path):
    try:
        text = Path(path).read_text(encoding="utf-8")
        data = json.loads(text)
    except (OSError, UnicodeDecodeError, json.JSONDecodeError) as exc:
        raise InputError(f"allowlist 읽기/파싱 실패: {exc}") from exc
    if not isinstance(data, dict):
        raise InputError("allowlist 최상위는 객체여야 한다")
    types = data.get("allowed_types")
    if not isinstance(types, list) or not all(isinstance(t, str) and t for t in types):
        raise InputError("allowlist.allowed_types는 비어 있지 않은 문자열 목록이어야 한다")
    return set(types)


def load_changed_paths(path):
    try:
        text = Path(path).read_text(encoding="utf-8")
    except (OSError, UnicodeDecodeError) as exc:
        raise InputError(f"changed-paths 읽기 실패: {exc}") from exc
    paths = []
    for line in text.splitlines():
        norm = _normalize_path(line)
        if norm:
            paths.append(norm)
    return paths


def protected_path_reasons(changed_paths, allowlist_path):
    """보호 경로가 바뀌었는지 검사한다. 허용 목록 경로는 인자로 받은 경로도 포함한다."""
    protected_exact = set(PROTECTED_EXACT)
    if allowlist_path:
        protected_exact.add(_normalize_path(allowlist_path))
    reasons = []
    for path in changed_paths:
        if path.startswith(PROTECTED_PREFIXES) or path in protected_exact:
            reasons.append(f"보호 경로 변경: {path}")
        elif path.startswith("../") or path == "..":
            reasons.append(f"repo 밖 경로 변경: {path}")
    return reasons


def _is_high_risk_type(rtype):
    return rtype.startswith(HIGH_RISK_PREFIXES)


def classify_resource(entry, allowed_types):
    """resource_changes 항목 하나를 판정한다. 파싱 불가 항목은 high로 본다."""
    address = entry.get("address") if isinstance(entry, dict) else None
    rtype = entry.get("type") if isinstance(entry, dict) else None
    change = entry.get("change") if isinstance(entry, dict) else None
    actions = change.get("actions") if isinstance(change, dict) else None

    address_s = address if isinstance(address, str) else "<unknown-address>"
    type_s = rtype if isinstance(rtype, str) else "<unknown-type>"
    actions_s = actions if isinstance(actions, list) else []

    reasons = []
    if not isinstance(address, str) or not isinstance(rtype, str):
        reasons.append("resource address/type 누락 또는 형식 오류")
    if not isinstance(actions, list) or not actions or not all(isinstance(a, str) for a in actions):
        reasons.append("change.actions 누락 또는 형식 오류")
    else:
        if "delete" in actions:
            if actions in (["delete", "create"], ["create", "delete"]):
                reasons.append("교체(replace)")
            else:
                reasons.append("삭제(delete)")
        unknown_actions = [a for a in actions if a not in CLASSIFIABLE_ACTIONS and a != "delete"]
        if unknown_actions:
            reasons.append(f"분류 불가 action: {', '.join(unknown_actions)}")
    if isinstance(entry, dict) and "importing" in entry:
        reasons.append("import 대상 (분류 모호)")

    if isinstance(rtype, str):
        if _is_high_risk_type(rtype):
            reasons.append(f"고위험 계열 타입: {rtype}")
        if rtype == SSM_PARAMETER_TYPE:
            values = []
            if isinstance(change, dict):
                for key in ("after", "before"):
                    obj = change.get(key)
                    if isinstance(obj, dict):
                        values.append(obj.get("type"))
            if any(v not in SSM_SAFE_VALUE_TYPES for v in values) or not values:
                reasons.append("aws_ssm_parameter: SecureString 또는 알 수 없는 type")
        if rtype not in allowed_types:
            reasons.append(f"허용 목록에 없는 타입: {rtype}")

    tier = "low" if not reasons else "high"
    reason = "; ".join(reasons) if reasons else "허용 목록 타입의 생성·수정·no-op"
    return {
        "address": address_s,
        "type": type_s,
        "actions": actions_s,
        "tier": tier,
        "reason": reason,
    }


def _has_sensitive_true(node):
    if node is True:
        return True
    if isinstance(node, dict):
        return any(_has_sensitive_true(v) for v in node.values())
    if isinstance(node, list):
        return any(_has_sensitive_true(v) for v in node)
    return False


def classify(plan, allowed_types, changed_paths, allowlist_path):
    if not isinstance(plan, dict):
        raise InputError("plan JSON 최상위는 객체여야 한다")

    global_reasons = []
    if plan.get("errored") is True:
        global_reasons.append("plan errored=true")

    if "resource_changes" not in plan:
        raise InputError("plan JSON에 resource_changes가 없다")
    changes = plan["resource_changes"]
    if not isinstance(changes, list):
        raise InputError("resource_changes는 목록이어야 한다")

    for output_name, out in (plan.get("output_changes") or {}).items():
        if isinstance(out, dict) and (out.get("before_sensitive") is True or out.get("after_sensitive") is True):
            global_reasons.append(f"sensitive output 변경: {output_name}")
        elif not isinstance(out, dict):
            global_reasons.append(f"output 변경 형식 오류: {output_name}")

    resources = [classify_resource(entry, allowed_types) for entry in changes]
    for res in resources:
        if res["tier"] == "high":
            global_reasons.append(f"{res['address']}: {res['reason']}")

    if changed_paths is not None:
        global_reasons.extend(protected_path_reasons(changed_paths, allowlist_path))

    tier = "high" if global_reasons else "low"
    return {"tier": tier, "reasons": global_reasons, "resources": resources}


def _emit(result, code):
    sys.stdout.write(json.dumps(result, ensure_ascii=False, indent=2) + "\n")
    return code


def _error_result(message):
    return {"tier": "high", "reasons": [f"입력 오류 (fail closed): {message}"], "resources": []}


def main(argv):
    args = list(argv)
    changed_file = None
    allowlist_file = None
    plan_arg = None
    try:
        while args:
            tok = args.pop(0)
            if tok == "--changed-paths":
                if not args:
                    raise InputError("--changed-paths 값이 없다")
                changed_file = args.pop(0)
            elif tok == "--allowlist":
                if not args:
                    raise InputError("--allowlist 값이 없다")
                allowlist_file = args.pop(0)
            elif tok.startswith("--"):
                raise InputError(f"알 수 없는 옵션: {tok}")
            elif plan_arg is None:
                plan_arg = tok
            else:
                raise InputError(f"인자가 많다: {tok}")

        if plan_arg is None or plan_arg == "-":
            raw = sys.stdin.read()
        else:
            raw = Path(plan_arg).read_text(encoding="utf-8")
        try:
            plan = json.loads(raw)
        except json.JSONDecodeError as exc:
            raise InputError(f"plan JSON 파싱 실패: {exc}") from exc

        allowlist_path = allowlist_file or str(REPO_ROOT / DEFAULT_ALLOWLIST)
        allowed = load_allowlist(allowlist_path)
        changed_paths = load_changed_paths(changed_file) if changed_file else None
        # 보호 경로 비교에는 repo 기준 상대 경로를 쓴다. 외부 절대 경로면 그대로 넘겨 비교만 한다.
        protected_allowlist = allowlist_file or DEFAULT_ALLOWLIST

        result = classify(plan, allowed, changed_paths, protected_allowlist)
    except InputError as exc:
        sys.stderr.write(f"classify_plan: {exc}\n")
        return _emit(_error_result(str(exc)), EXIT_ERROR)

    return _emit(result, EXIT_LOW if result["tier"] == "low" else EXIT_HIGH)


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
