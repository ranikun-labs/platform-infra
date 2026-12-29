#!/usr/bin/env bash
# DEV 비밀값 하나를 Secrets Manager에서 SSM Parameter Store(SecureString)로 옮기고 같은지 비교한다 (RPL-636).
# 절차: docs/runbooks/dev-ssm-secret-migration.md. 시험: scripts/tests/test_dev_ssm_secret_copy.py.
#
# 값은 파이프와 이 셸의 (내보내지 않는) 변수로만 흐른다. 인자, 환경 변수, 파일, 화면, 로그에 남기지 않고 해시도 내지 않는다.
# 값은 셸 안에서 JSON 문자열로 들고 있다. 명령 치환이 끝 줄바꿈을 지우는 문제를 피하기 위해서다.
#
# 종료 코드: 0 값과 암호화 키가 모두 맞음 / 1 값이 다름 / 2 거부(쓰기 전) / 3 확인 실패(읽지 못했거나 키가 기대와 다름) / 4 쓰기 실패 또는 결과 불명
case $- in *x*) set +x; echo '거부: xtrace(set -x)가 켜져 있으면 값이 화면에 남는다. 끄고 다시 실행한다.' >&2; exit 2 ;; esac
# set -a 상태나 같은 이름의 환경 변수를 물려받으면 값이 자식 프로세스의 환경으로 새므로 먼저 지운다.
set +a
unset old_json new_json
set -euo pipefail

MAX_BYTES=4096 # SSM Standard 한도

usage() {
  cat >&2 <<'USAGE'
사용법:
  dev-ssm-secret-copy.sh copy    --old 이름 --new 이름 [--json-key 키] [--kms-key-id 키ID] --readers-confirmed [공통]
  dev-ssm-secret-copy.sh compare --old 이름 --new 이름 [--json-key 키] [--kms-key-id 키ID] [공통]
공통:
  --expected-account 12자리   기대 DEV 계정 번호 (또는 환경 변수 DEV_AWS_ACCOUNT_ID)
  --region 리전               (기본 ap-northeast-2)
이름:
  --old  ranikun/dev/...  (Secrets Manager, 앞에 / 없음)
  --new  /ranikun/dev/(shared|gateway|core|carelog|finance)/...  또는 정확히 /ranikun/dev/ecs-wake/hmac  (SSM)
--kms-key-id: 전용 키의 키 ID나 키 ARN(이 계정과 리전). 별칭과 다중 리전 키(mrk-)는 받지 않는다. 빼면 기본 키(alias/aws/ssm)여야 한다.
--readers-confirmed: 절차서 0단계(읽기 주체 정리 또는 전용 키 적용)를 확인했다는 표시
USAGE
  exit 2
}
refuse() { echo "거부: $1" >&2; exit 2; }

# aws의 stdout은 그대로 넘기고 stderr는 오류 종류만 남긴다(메시지에 값이 섞일 수 있다). 종료 코드는 pipefail로 aws의 것이 된다.
aws_report() {
  local text kind
  text=$(cat)
  [[ -n $text ]] || return 0
  kind=$(printf '%s\n' "$text" | sed -nE 's/^.*An error occurred \(([A-Za-z0-9.]{1,64})\) when calling the [A-Za-z]+ operation.*$/\1/p')
  echo "AWS 오류 종류: ${kind:-Unknown}" >&2
}
aws_call() {
  { aws "$@" --region "$region" --output json --no-cli-pager 2>&1 >&3 3>&- | aws_report 3>&-; } 3>&1
}

# 비어 있지 않은 문자열 하나만 통과시킨다. 없는 키, null, 숫자, 객체, 빈 응답은 모두 실패다. jq 오류문에는 값이 섞일 수 있어 버린다.
only_string() {
  jq -sace --arg k "$json_key" --argjson use_key "$1" '
    if length != 1 then error("shape") else .[0] end
    | if $use_key then (fromjson | if type == "object" and has($k) then .[$k] else error("key") end) else . end
    | if type == "string" and length > 0 then . else error("value") end' 2>/dev/null
}
read_old() {
  local use_key=false
  [[ -z $json_key ]] || use_key=true
  aws_call secretsmanager get-secret-value --secret-id "$old_name" --query SecretString | only_string "$use_key"
}
read_new() {
  # SecureString이 아니면 비교 대상으로 인정하지 않는다.
  aws_call ssm get-parameter --name "$new_name" --with-decryption --query 'Parameter.{Type:Type,Value:Value}' \
    | jq -ce 'if .Type == "SecureString" then .Value else error("type") end' 2>/dev/null | only_string false
}

# 키 ARN과 키 ID를 같은 표기(키 ID)로 맞춘다. 다른 계정이나 리전의 ARN은 그대로 남아 어떤 기대값과도 맞지 않는다.
plain_key() {
  local key=${1#"arn:aws:kms:$region:$expected_account:"}
  printf '%s' "${key#key/}"
}
# 저장된 파라미터의 키가 기대한 키인지 본다. describe-parameters는 값을 돌려주지 않는다. 키 표기에는 계정 번호가 있을 수 있어 찍지 않는다.
check_key() {
  local stored expected=alias/aws/ssm
  [[ -z $kms_key_id ]] || expected=$(plain_key "$kms_key_id")
  stored=$(aws_call ssm describe-parameters --parameter-filters "Key=Name,Option=Equals,Values=$new_name" \
    --query 'Parameters[].{Name:Name,KeyId:KeyId}' \
    | jq -ser --arg n "$new_name" 'if length == 1 and (.[0] | length) == 1 and .[0][0].Name == $n then .[0][0].KeyId | strings else empty end' 2>/dev/null) \
    && [[ -n $stored ]] || { echo '새 파라미터의 암호화 키를 읽지 못했다.' >&2; return 1; }
  [[ $(plain_key "$stored") == "$expected" ]] || { echo '새 파라미터의 암호화 키가 기대한 키가 아니거나 비교할 수 없는 표기다.' >&2; return 1; }
}

compare_values() {
  local ok=true
  # 옛 값은 copy가 이미 읽었어도 다시 읽는다. 옮기는 사이 값이 바뀐 경우를 잡는다.
  old_json=$(read_old) && [[ -n $old_json ]] || { echo '옛 비밀을 읽지 못했거나 키가 없거나 빈 값이다.' >&2; ok=false; }
  new_json=$(read_new) && [[ -n $new_json ]] || { echo '새 파라미터를 읽지 못했거나 SecureString이 아니거나 빈 값이다.' >&2; ok=false; }
  check_key || ok=false
  if [[ $ok != true ]]; then echo '확인 실패'; return 3; fi
  if [[ $old_json == "$new_json" ]]; then echo '같음'; return 0; fi
  echo '다름'
  return 1
}

copy_value() {
  local bytes unsafe response key_args=()
  old_json=$(read_old) && [[ -n $old_json ]] || {
    echo '옛 비밀을 읽지 못했거나 키가 없거나 빈 값이다. 아무것도 쓰지 않았다.' >&2
    echo '확인 실패'
    return 3
  }
  bytes=$(printf '%s' "$old_json" | jq 'utf8bytelength') && [[ $bytes =~ ^[0-9]+$ ]] || refuse '값의 크기를 잴 수 없다. 아무것도 쓰지 않았다.'
  ((bytes <= MAX_BYTES)) || refuse "값이 ${bytes}바이트라 SSM Standard 한도 ${MAX_BYTES}바이트를 넘는다. 아무것도 쓰지 않았다."
  # aws CLI가 file:// 입력을 텍스트로 읽으며 CR을 바꿀 수 있다. 다른 값이 저장되기 전에 멈춘다.
  # NUL도 그대로 저장된다고 보장할 수 없다. jq 1.6의 contains는 NUL 뒤를 보지 못하므로 글자 번호로 찾는다.
  unsafe=$(printf '%s' "$old_json" | jq 'explode | any(. == 0 or . == 13)') || refuse '값에 특수 문자가 있는지 확인할 수 없다. 아무것도 쓰지 않았다.'
  [[ $unsafe == false ]] || refuse '값에 NUL이나 CR(윈도 줄바꿈)이 있어 그대로 옮긴다고 보장할 수 없다. 아무것도 쓰지 않았다.'
  [[ -z $kms_key_id ]] || key_args=(--key-id "$kms_key_id")
  if ! response=$(printf '%s' "$old_json" | jq -j . \
    | aws_call ssm put-parameter --name "$new_name" --type SecureString --tier Standard --no-overwrite \
      ${key_args[@]+"${key_args[@]}"} --value file:///dev/stdin); then
    echo '쓰기 실패 또는 결과 불명. ParameterAlreadyExists면 이미 있는 이름이라 덮어쓰지 않았다. 그 밖에는 저장됐는지 알 수 없으니 compare로 확인한다.' >&2
    return 4
  fi
  # 덮어쓰지 않으므로 새 파라미터의 버전은 반드시 1이다.
  if ! printf '%s' "$response" | jq -se 'length == 1 and .[0].Version == 1 and .[0].Tier == "Standard"' >/dev/null 2>&1; then
    echo '쓰기 응답이 예상과 달라 성공으로 보지 않는다. compare로 확인한다.' >&2
    return 4
  fi
  echo '저장함. 비교한다.' >&2
  compare_values
}

[[ $# -ge 1 ]] || usage
operation=$1
shift
[[ $operation == copy || $operation == compare ]] || usage
old_name='' new_name='' json_key='' kms_key_id='' readers_confirmed=false
expected_account=${DEV_AWS_ACCOUNT_ID:-} region=ap-northeast-2
while [[ $# -gt 0 ]]; do
  case "$1" in
    --readers-confirmed) readers_confirmed=true; shift; continue ;;
    --old | --new | --json-key | --kms-key-id | --expected-account | --region) [[ $# -ge 2 && -n $2 ]] || usage ;;
    *) usage ;; # 잘못 붙여 넣은 값일 수 있어 내용을 되풀이해 찍지 않는다.
  esac
  case "$1" in
    --old) old_name=$2 ;;
    --new) new_name=$2 ;;
    --json-key) json_key=$2 ;;
    --kms-key-id) kms_key_id=$2 ;;
    --expected-account) expected_account=$2 ;;
    --region) region=$2 ;;
  esac
  shift 2
done

# 이름 조각 규칙은 environments/dev/*/variables.tf 와 modules/ecs-service/variables.tf 의 SSM 주소 검사와 같다.
segment='[A-Za-z0-9_-]+(\.[A-Za-z0-9_-]+)*'
new_pattern="^/ranikun/dev/((shared|gateway|core|carelog|finance)/($segment/)*$segment|ecs-wake/hmac)\$"
old_pattern="^ranikun/dev/($segment/)*$segment\$"
[[ $new_name =~ $new_pattern ]] || refuse '--new 이름이 허용 경로 /ranikun/dev/(shared|gateway|core|carelog|finance)/ 아래 또는 정확히 /ranikun/dev/ecs-wake/hmac 이 아니다.'
[[ $old_name =~ $old_pattern ]] || refuse '--old 이름이 ranikun/dev/ 아래의 비밀 이름이 아니다(주소가 아니라 이름을 준다).'
# 공용 DB 관리자 비밀은 어느 이름으로도 옮기지 않는다. 구분자와 대소문자를 바꾼 이름도 막는다.
for name in "$old_name" "$new_name"; do
  flat=$(printf '%s' "$name" | tr '[:upper:]' '[:lower:]' | tr -cd 'a-z0-9')
  [[ ! $flat =~ (db|database|aurora|rds)(admin|master) ]] || refuse '공용 DB 관리자 비밀은 이 도구로 옮기거나 비교하지 않는다.'
done
[[ -z $json_key || $json_key =~ ^[A-Za-z0-9_.-]+$ ]] || refuse '--json-key 형식이 잘못됐다.'
# 이 이름은 비밀 원문 전체용이다. 필드 하나를 넣으면 copy와 compare가 같은 실수로 "같음"이 된다.
[[ -z $json_key || $new_name != *finance_reference_key ]] || refuse 'finance_reference_key 는 비밀 원문 전체를 옮기는 이름이라 --json-key 를 줄 수 없다.'
[[ $region =~ ^[a-z]{2}(-[a-z]+)+-[0-9]$ ]] || refuse '--region 형식이 잘못됐다.'
[[ $expected_account =~ ^[0-9]{12}$ ]] || refuse '기대 계정 번호(--expected-account 또는 DEV_AWS_ACCOUNT_ID)가 필요하다.'
# 별칭은 가리키는 키가 바뀔 수 있고, 저장된 표기와 맞춰 볼 수 없어 받지 않는다.
# 다중 리전 키(mrk-)와 대문자 표기는 실행 역할 상한의 입력 검사(release-boundaries ssm_kms_key_arn)가 거부하므로 여기서도 막는다.
key_pattern='[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}'
[[ -z $kms_key_id || $kms_key_id =~ ^(arn:aws:kms:$region:$expected_account:key/)?$key_pattern$ ]] \
  || refuse '--kms-key-id 는 키 ID나 이 계정과 리전의 키 ARN이어야 한다(소문자 UUID. 별칭과 mrk- 키는 안 된다). 기본 키면 옵션을 뺀다.'
if [[ $operation == copy ]]; then
  [[ $readers_confirmed == true ]] || refuse '절차서 0단계(읽기 주체 정리 또는 전용 키 적용)를 확인한 뒤 --readers-confirmed 를 붙인다.'
else
  [[ $readers_confirmed == false ]] || refuse '--readers-confirmed 는 copy 에서만 쓴다.'
fi
command -v aws >/dev/null && command -v jq >/dev/null || refuse 'aws와 jq가 필요하다.'

# 2.13 미만은 아래 AWS_IGNORE_CONFIGURED_ENDPOINT_URLS를 조용히 무시한다. 첫 AWS 호출 전에 막는다.
cli_version=$(aws --version 2>/dev/null) || cli_version=''
[[ $cli_version =~ ^aws-cli/([0-9]{1,4})\.([0-9]{1,4})\. ]] || refuse 'aws CLI 버전을 확인하지 못했다. 2.13 이상이 필요하다.'
major=$((10#${BASH_REMATCH[1]})) minor=$((10#${BASH_REMATCH[2]}))
((major > 2 || (major == 2 && minor >= 13))) || refuse 'aws CLI 2.13 이상이 필요하다.'

# 설정이나 환경에 남은 다른 주소(endpoint_url)로 값이 가지 않게 하고, 입력은 UTF-8로 읽게 한다.
export AWS_IGNORE_CONFIGURED_ENDPOINT_URLS=true AWS_CLI_FILE_ENCODING=UTF-8
# cli_history가 켜져 있으면 aws CLI가 요청과 응답(값 포함)을 로컬 파일에 남긴다.
history_setting=$(aws configure get cli_history 2>/dev/null) || history_setting=''
[[ $history_setting != enabled ]] || refuse 'aws CLI 설정 cli_history가 켜져 있어 값이 로컬 파일에 남는다. 끄고 다시 실행한다.'

actual_account=$(aws_call sts get-caller-identity --query Account | jq -er 'strings' 2>/dev/null) || refuse '현재 AWS 계정을 확인하지 못했다.'
[[ $actual_account == "$expected_account" ]] || refuse '현재 AWS 계정이 기대한 DEV 계정과 다르다.'

status=0
if [[ $operation == copy ]]; then copy_value || status=$?; else compare_values || status=$?; fi
exit "$status"
