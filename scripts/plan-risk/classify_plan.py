#!/usr/bin/env python3
"""Terraform plan 위험 분류기 (RPL-473, 결정 docs/decisions/0003).

⚠ 실행 연결 없음(NOT WIRED): 이 스크립트는 어떤 workflow에서도 호출되지 않는다.
자동 Apply 활성화는 0003의 단계 1(서버 강제 게이트)·단계 2(IAM 역할 분리)가 끝나고
Owner가 승인한 뒤에만 별도 PR로 연결한다. 그 전까지 자동 Apply는 꺼져 있다.

입력: `terraform show -json <planfile>` 출력 (파일 경로 또는 stdin).
옵션:
  --changed-paths FILE  마지막 승인 Apply 이후 바뀐 repo 경로 목록(줄 단위).
                        없으면 high다("changed-paths 미제공").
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
    "aws_api_gateway_authorizer",
    "aws_lambda_permission",
    "aws_lambda_function_url",
    "aws_cognito_",
    "aws_s3_bucket_policy",
    "aws_sns_topic_policy",
    "aws_sqs_queue_policy",
    "aws_ssoadmin_",
    "github_",
    "cloudflare_",
)
# 접두사 규칙과 별개로 정확히 일치할 때만 high인 타입 (SecureString 여부는 별도 검사).
SSM_PARAMETER_TYPE = "aws_ssm_parameter"
SSM_SAFE_VALUE_TYPES = ("String", "StringList")

# 자원 변경으로 인정하는 action 집합. 그 밖(read, forget, 알 수 없는 값)은 high다.
CLASSIFIABLE_ACTIONS = {"no-op", "create", "update"}

# 보호 경로: 끝의 /가 없어도 같은 이름이면(예: ".github", "scripts") 보호 대상이다.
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
    """changed-paths 파일을 읽는다. 인용(") 표기나 제어 문자가 있으면 형식을 판정할 수 없어 입력 오류로 본다."""
    try:
        text = Path(path).read_text(encoding="utf-8")
    except (OSError, UnicodeDecodeError) as exc:
        raise InputError(f"changed-paths 읽기 실패: {exc}") from exc
    for ch in text:
        if (ord(ch) < 0x20 and ch not in "\n\r") or ord(ch) == 0x7F:
            raise InputError("changed-paths에 제어 문자(탭 포함)가 있다. 경로 형식을 판정할 수 없다")
    paths = []
    for raw_line in text.split("\n"):
        line = raw_line.rstrip("\r")
        if not line.strip():
            continue
        if line.lstrip().startswith('"'):
            raise InputError(f"changed-paths에 인용 표기 줄이 있다(형식 판정 불가): {line!r}")
        norm = _normalize_path(line)
        if norm:
            paths.append(norm)
    return paths


def _is_protected(path, protected_exact):
    for prefix in PROTECTED_PREFIXES:
        if path == prefix.rstrip("/") or path.startswith(prefix):
            return True
    return path in protected_exact


def protected_path_reasons(changed_paths, allowlist_path):
    """보호 경로가 바뀌었는지 검사한다. 허용 목록 경로는 인자로 받은 경로도 포함한다."""
    protected_exact = set(PROTECTED_EXACT)
    if allowlist_path:
        protected_exact.add(_normalize_path(allowlist_path))
    reasons = []
    for path in changed_paths:
        if _is_protected(path, protected_exact):
            reasons.append(f"보호 경로 변경: {path}")
        elif path.startswith("../") or path == "..":
            reasons.append(f"repo 밖 경로 변경: {path}")
    return reasons


def _is_high_risk_type(rtype):
    return rtype.startswith(HIGH_RISK_PREFIXES)


def _has_sensitive_true(node):
    if node is True:
        return True
    if isinstance(node, dict):
        return any(_has_sensitive_true(v) for v in node.values())
    if isinstance(node, list):
        return any(_has_sensitive_true(v) for v in node)
    return False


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
    if not isinstance(entry, dict):
        reasons.append("resource 항목이 객체가 아님")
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
    if isinstance(change, dict):
        if _has_sensitive_true(change.get("before_sensitive")) or _has_sensitive_true(change.get("after_sensitive")):
            reasons.append("sensitive 값 포함 변경")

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


def classify(plan, allowed_types, changed_paths, allowlist_path):
    if not isinstance(plan, dict):
        raise InputError("plan JSON 최상위는 객체여야 한다")

    global_reasons = []
    errored = plan.get("errored")
    if not isinstance(errored, bool):
        global_reasons.append("plan errored 값이 bool이 아님")
    elif errored:
        global_reasons.append("plan errored=true")
    if plan.get("complete") is not True:
        global_reasons.append("plan complete가 true가 아님 (불완전 plan)")
    # terraform은 변경이 없는 plan을 applyable=false로 낸다(실물 1.10.5 확인). 그 경우만 무변경으로 허용한다.
    noop_plan = False
    if plan.get("applyable") is not True:
        if _is_noop_plan(plan):
            noop_plan = True
        else:
            global_reasons.append("plan applyable이 true가 아님")
    if plan.get("deferred_changes"):
        global_reasons.append("deferred_changes가 비어 있지 않음")

    if "resource_changes" not in plan:
        raise InputError("plan JSON에 resource_changes가 없다")
    changes = plan["resource_changes"]
    if not isinstance(changes, list):
        raise InputError("resource_changes는 목록이어야 한다")

    outputs = plan.get("output_changes")
    if outputs is None:
        outputs = {}
    if not isinstance(outputs, dict):
        raise InputError("output_changes는 객체여야 한다")
    for output_name, out in outputs.items():
        if not isinstance(out, dict):
            raise InputError(f"output 변경 형식 오류: {output_name}")
        if _has_sensitive_true(out.get("before_sensitive")) or _has_sensitive_true(out.get("after_sensitive")):
            global_reasons.append(f"sensitive output 변경: {output_name}")

    resources = [classify_resource(entry, allowed_types) for entry in changes]
    for res in resources:
        if res["tier"] == "high":
            global_reasons.append(f"{res['address']}: {res['reason']}")

    if changed_paths is None:
        global_reasons.append("changed-paths 미제공 (변경 경로를 확인할 수 없어 high)")
    else:
        global_reasons.extend(protected_path_reasons(changed_paths, allowlist_path))

    if global_reasons:
        return {"tier": "high", "reasons": global_reasons, "resources": resources}
    reasons = []
    if noop_plan:
        reasons.append("무변경 plan: applyable=false이지만 모든 변경이 no-op이고 complete·errored·deferred 조건을 만족")
    return {"tier": "low", "reasons": reasons, "resources": resources}


def _all_noop(entries):
    """entries의 모든 항목 actions가 정확히 ["no-op"]인지 본다. 빈 목록은 True다."""
    for entry in entries:
        change = entry.get("change") if isinstance(entry, dict) else None
        if not isinstance(change, dict) or change.get("actions") != ["no-op"]:
            return False
    return True


def _is_noop_plan(plan):
    """applyable이 false여도 무변경인 plan만 True다. 하나라도 애매하면 False(high 유지)."""
    if plan.get("complete") is not True or plan.get("errored") is not False:
        return False
    if plan.get("deferred_changes"):
        return False
    changes = plan.get("resource_changes")
    if not isinstance(changes, list) or not _all_noop(changes):
        return False
    outputs = plan.get("output_changes")
    if outputs is None:
        return True
    if not isinstance(outputs, dict):
        return False
    # output 변경 항목은 change 래퍼 없이 actions를 바로 가진다.
    return all(isinstance(o, dict) and o.get("actions") == ["no-op"] for o in outputs.values())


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
    except Exception as exc:  # fail closed: 예상 밖 오류도 high로 보고한다.
        sys.stderr.write(f"classify_plan: 예상 밖 오류: {type(exc).__name__}\n")
        return _emit(_error_result(f"예상 밖 오류 {type(exc).__name__}"), EXIT_ERROR)

    return _emit(result, EXIT_LOW if result["tier"] == "low" else EXIT_HIGH)


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
