# DEV ECS 비밀 Secrets Manager → SSM Parameter Store 전환 런북 (RPL-636)

## 목적

DEV ECS 서비스 4개(gateway, core, carelog-api, finance-api)가 읽는 일반 비밀값을 Secrets Manager에서 SSM Parameter Store Standard로 옮긴다. 이번 이전 뒤에도 아래 표에서 유지로 표시한 비밀은 Secrets Manager에 남는다. 목표는 Secrets Manager 비밀 보관료(비밀 1개당 월 약 0.40달러)를 줄이는 것이다.

이 런북은 적용 절차만 다룬다. Terraform은 비밀값을 만들거나 읽지 않는다. 값은 Owner가 `scripts/dev-ssm-secret-copy.sh`로 직접 옮긴다. 이 도구는 값을 화면에 내지 않는다.

## 원칙

- 파라미터 종류는 반드시 SecureString이다. String이나 StringList로 만들지 않는다.
- 파라미터 이름은 `/`로 시작한다. 예: `/ranikun/dev/shared/<이름>`, `/ranikun/dev/<서비스>/<이름>`. 서비스는 gateway, core, carelog, finance만 쓴다. 비밀별 이름은 아래 표를 따른다.
- 값을 옮기는 동안 값 자체를 바꾸지 않는다(회전하지 않는다). 옮김과 회전을 한 번에 하지 않는다.
- 값은 명령줄 인자, 채팅, PR, 이슈, Terraform state, 셸 기록에 남기지 않는다.
- 값이 같다는 확인을 통과한 뒤에만 참조를 바꾼다. 값을 바꾸지 않으므로 비밀을 옮기는 순서는 로그인에 영향을 주지 않는다. 단계의 순서는 아래 "전체 순서"를 지킨다.
- 이 절차는 값을 바꾸지 않는 이전에만 쓴다. 키 자체를 교체할 때는 이 절차를 쓰지 않는다.

## 현재 상태 (읽기 전용 조회 결과, 값 제외)

- ECS 참조 26개는 모두 Secrets Manager다. SSM을 쓰는 ECS 참조는 아직 없다.
- 서로 다른 비밀은 11개다. 이름 앞 `ranikun/dev/`는 생략한다.
- ECS 태스크 4개는 퍼블릭 IP 할당이 켜져 있다(실측).
- 실제 SSM 파라미터 등록 여부, 권한 상한(permissions boundary)의 실제 내용, 라이브 JSON 키 접미사는 이 저장소에서 확인할 수 없다. 이 런북의 해당 상태는 UNKNOWN이다.

### 비밀별 사용처와 마지막 전환 단계

단계 번호는 아래 "단계" 절의 RPL-636 0~7 번호다. 한 비밀은 마지막 사용처가 전환되는 단계에서 비로소 옛 비밀을 지울 수 있다.

| # | 비밀 (생략 접두사 기준) | 새 SSM 이름 | 사용 서비스·컨테이너 | 마지막 전환 단계 | 줄어드는 월 비용 |
| --- | --- | --- | --- | --- | --- |
| 1 | `carelog/enrollment-service` | `/ranikun/dev/shared/enrollment-service` | carelog-api(3), core(4) | 4 (Core·공용) | 0.40달러 |
| 2 | `shared-db-admin` | 없음(옮기지 않음) | finance-api가 지금 쓰는 작업 정의(2), carelog-api(3), core(4), release 작업 `finance-runtime-db-role`(`environments/dev/release/platform/finance-runtime-db-role.tf:48-53`은 Secrets Manager 주소만 받으므로 옛 비밀을 유지한다) | 옛 비밀 유지가 기본이다. finance는 전용 DB 계정(RPL-343)으로 참조를 없앤 뒤, core(4)·carelog-api(3)·release 작업이 모두 바뀌어야 지울 수 있다. Aurora 관리자 비밀 후보라 최종 유지 여부는 Owner가 정한다 | 0달러 (이번 이전에서는 줄지 않음) |
| 3 | `shared-identity/jwt` | 두 개를 만든다(아래 "jwt 비밀은 두 개로 옮긴다"). ① `/ranikun/dev/shared/jwt/signing_key` (JSON 키 `signing_key`) ② `/ranikun/dev/shared/jwt/finance_reference_key` (JSON 키 없이 비밀 원문 전체) | ① carelog-api(3), core(4), gateway(5) ② core(4), gateway(5) | 5 (Gateway·공용) | 0.40달러 |
| 4 | `shared-identity/product-claims` | `/ranikun/dev/shared/product-claims` | carelog-api(3), core(4) | 4 (Core·공용) | 0.40달러 |
| 5 | `shared-identity/redis` | `/ranikun/dev/shared/redis/password` (JSON 키 `password`) | carelog-api(3), core(4), gateway(5) | 5 (Gateway·공용) | 0.40달러 |
| 6 | `shared-identity/gateway-internal` | `/ranikun/dev/shared/gateway-internal` | carelog-api(3), gateway(5) | 5 (Gateway·공용) | 0.40달러 |
| 7 | `carelog/enrollment-tls/server-bundle` | `/ranikun/dev/carelog/enrollment-tls/server-bundle` | carelog-api의 tls-proxy 컨테이너(3) | 3 (Carelog). 크기 확인 필요(아래 참고) | 0.40달러 |
| 8 | `finance/trusted-context` | `/ranikun/dev/shared/trusted-context` | finance-api(2), gateway(5) | 5 (Gateway·공용) | 0.40달러 |
| 9 | `cloudflare/tunnel-token` | `/ranikun/dev/gateway/tunnel-token` | gateway의 cloudflared 컨테이너(5) | 5 (Gateway·공용) | 0.40달러 |
| 10 | `finance/db-runtime` | 이번에는 옮기지 않음. 옮길 때는 `/ranikun/dev/finance/db-runtime/<키>` | finance-api의 다른 작업 정의(등록만 되고 서비스는 가리키지 않음), release 작업 `finance-runtime-db-role`(`:48-53`, Secrets Manager 주소만 받는다) | 옛 비밀 유지. Finance 서비스가 SSM으로 옮겨진 뒤, 등록 리비전 정리와 release 작업의 주소 전환까지 끝나야 예약한다 | 0달러 (이번 이전에서는 줄지 않음) |
| 11 | `carelog/migrate-db` | 이번에는 옮기지 않음. 옮길 때는 `/ranikun/dev/carelog/migrate-db/<키>` | carelog migrate 작업(일회성 release 작업, ECS 서비스 아님) | 별도 release 작업 전환 후(3 Carelog 범위 밖, Owner 확인) | 0.40달러 |

새 이름 규칙:
- 두 서비스 이상이 읽는 비밀은 반드시 `/ranikun/dev/shared/` 아래에 둔다. 실행 역할의 새 권한 상한은 shared와 자기 서비스 경로만 받으므로, 다른 서비스 경로에 두면 읽지 못한다.
- 한 서비스만 읽는 비밀은 그 서비스 경로에 둔다.
- JSON 키로 읽는 비밀은 키마다 파라미터를 하나씩 만든다. 이름은 `<비밀 이름>/<키>`로 한다. 같은 비밀을 통째로도 읽으면 원문용 파라미터를 따로 만든다(jwt만 해당).
- 옮기기 전에 서비스마다 현재 작업 정의의 참조에 JSON 키가 붙어 있는지 확인한다. 같은 비밀이라도 키로 읽는 값과 통째로 읽는 값은 서로 다르다. 표와 다르면 멈추고 Owner에게 묻는다.

#### jwt 비밀은 두 개로 옮긴다

`shared-identity/jwt`는 두 방식으로 읽힌다. 하나로 합쳐 옮기면 Finance 참조 토큰의 서명·검증 키가 바뀐다.

| 읽는 방식 | 환경 변수 | 새 SSM 이름 | 도구 옵션 |
| --- | --- | --- | --- |
| ① `signing_key` 필드만 | `JWT_SECRET_KEY`(carelog-api), `PLATFORM_IDENTITY_JWT_SECRET_KEY`(core), `PLATFORM_GATEWAY_JWT_VERIFICATION_SECRET`(gateway) | `/ranikun/dev/shared/jwt/signing_key` | `--json-key signing_key` |
| ② 비밀 전체(JSON 원문) | `PLATFORM_IDENTITY_FINANCE_REFERENCE_JWT_SIGNING_KEY`(core), `PLATFORM_GATEWAY_FINANCE_REFERENCE_JWT_VERIFICATION_KEY`(gateway) | `/ranikun/dev/shared/jwt/finance_reference_key` | `--json-key`를 주지 않는다 |

- ②는 JSON 원문 자체가 키다. 공백, 줄바꿈, 필드 순서, 이스케이프 중 1바이트라도 다르면 core가 서명한 토큰을 gateway가 검증하지 못한다. 보기 좋게 다시 정리하거나 콘솔에 붙여 넣지 말고 도구로만 옮긴다.
- core와 gateway를 차례로 바꾸는 동안 한쪽은 옛 비밀을, 다른 쪽은 새 파라미터를 읽는다. 둘의 원문이 같아야 안전하다. ①도 같다. 되돌리면 다시 옛 비밀을 읽는다. 그래서 값을 옮긴 뒤로는, 옛 비밀을 읽는 곳이 하나라도 남아 있거나 h 단계(삭제 예약) 전이면 옛 비밀도 새 파라미터도 고치지 않는다. 서비스를 바꿀 때마다 ①과 ②를 모두 `compare`로 다시 확인한다.
- platform 루트에서는 `dev_dual_auth.jwt_signing_key_secret_arn` 하나를 core와 gateway가 함께 쓴다(②). 이 값을 바꾸면 두 서비스의 설정이 같이 바뀐다. 그래서 ②는 5단계 gateway의 d에서 core와 함께 한 번에 바꾼다(한 번에 한 서비스만 바꾸는 원칙의 예외). core와 gateway가 모두 c 단계를 통과한 뒤에 한다. 4단계 core의 d에서는 ①만 바꾼다. e의 기동 확인은 두 서비스 모두에서 하고, 되돌릴 때도 이 값 하나를 되돌려 두 서비스를 함께 되돌린다.
- core는 4단계가 끝나도 ②로 옛 비밀을 계속 읽는다. core의 옛 jwt 읽기 권한은 5단계에서 ②까지 바꾼 뒤에 뺀다(f).
- 상한 입력(`ssm_parameter_names`)에는 core와 gateway는 ①과 ②를, carelog는 ①만 넣는다.
- 키 교체와 두 방식을 하나로 합치는 일은 이번 범위가 아니다.

#### 비용

- 비용은 비밀 1개가 삭제 예약까지 끝난 뒤에만 줄어든다. 삭제 예약 기간(최소 7일)에도 보관료가 나간다.
- 현재 비용 절감은 0이다. 이 PR 자체로는 아무 비밀도 옮기지 않는다.
- 공식 가격 확인: SSM Standard 파라미터 요금과 Secrets Manager 비밀당 요금은 공식 가격 페이지에서 이 세션에 확인하지 못했다(UNKNOWN). 0.40달러는 Owner가 제시한 값이다.

## 읽기 주체 조사와 암호화 키 선택 (0단계 멈출 조건)

SecureString 값은 기본 키(AWS 관리형 `aws/ssm`)로 암호화하면 계정 안에서 SSM을 거쳐 복호화할 수 있는 주체가 넓어질 수 있다. 읽기 전용 관리형 정책도 `ssm:Get*`를 포함할 수 있다. 그래서 값을 넣기 전에 다음을 확인한다.

1. 조사: 계정 안에서 다음 액션 권한을 가진 역할과 사용자를 모두 찾는다(IAM 정책 목록과 정책 시뮬레이션). 대상 액션은 `ssm:GetParameter`, `ssm:GetParameters`, `ssm:GetParametersByPath`, `ssm:GetParameterHistory`와 `ssm:Get*` 전체다. 필요한 실행 역할은 조사 결과에서 제외한다.
2. 거부 적용: 1에서 찾은 주체 중 이 경로를 읽을 필요가 없는 주체에 대해 `parameter/ranikun/dev/*` 자원의 위 액션을 명시적 거부(Deny)로 적용하고, 정책 시뮬레이션으로 적용됐는지 확인한다. 필요한 실행 역할은 거부 대상에서 제외한다.
   - `GetParametersByPath`의 자원 단위(경로 ARN인지 파라미터 ARN인지)는 이 세션에서 확인하지 못했다(UNKNOWN). 확인 전에는 경로 전체와 파라미터 ARN 두 형태를 모두 거부 대상에 넣는다.
3. 전용 키: 2를 확인할 수 없으면 고객 관리형 KMS 키를 쓴다. 키 정책은 해당 실행 역할과 Owner만 허용하고, 키 ARN은 서비스의 `execution_kms_key_arns`에 넣는다. 값을 옮길 때와 비교할 때 모두 `--kms-key-id <키 ID>`를 준다. `copy`에서 빠뜨리면 기본 키로 저장된다. 다중 리전 키(`mrk-`로 시작)는 새 상한의 입력 검사와 이 도구가 모두 거부한다. 키 ID는 소문자로 적는다. 여기서는 키 정책이 적용됐는지 확인한다. 저장된 파라미터의 키가 맞는지는 도구가 확인한다.

- 추천: 기본 키 + 읽기 주체 정리(2). 추가 비용이 없다.
- 고객 관리형 키(3): 키당 월 요금이 든다. 제시된 값은 1달러/월이며 공식 가격 페이지 확인은 UNKNOWN이다. 읽기 주체를 정리할 수 없을 때만 쓴다.
- 멈출 조건: 조사 완료만으로는 통과하지 않는다. (1 조사 완료 그리고 2 불필요한 주체의 거부 적용 확인) 또는 (1 조사 완료 그리고 3 전용 키 적용 확인) 둘 중 하나가 확인되기 전에는 값을 넣지 않는다. 도구의 `--readers-confirmed`는 이 확인을 마쳤다는 표시다. 도구가 대신 조사하지는 않는다.
- 되돌리기: 해당 없음(값을 넣기 전이다).

## 크기 확인 (SSM Standard 값은 1개당 4KB까지)

- `carelog/enrollment-tls/server-bundle`은 인증서와 키 묶음이라 4KB를 넘을 수 있다. carelog-api만 읽으므로 새 이름은 `/ranikun/dev/carelog/` 아래에 둔다. 둘로 나눠도 같다.
- jwt의 ②는 필드 하나가 아니라 원문 전체의 크기로 잰다.
- 따로 재지 않아도 된다. `copy`가 쓰기 전에 크기를 재고, 4096바이트를 넘으면 크기만 알리고 아무것도 쓰지 않는다.
- 4KB를 넘으면 Owner가 고른다: 인증서와 키를 파라미터 둘로 나누고 tls-proxy 설정을 바꾸거나, 이 비밀만 Secrets Manager에 남긴다(그러면 보관료는 남는다).

## 값 옮기기와 비교 (값을 출력하지 않는다)

`aws` 명령을 직접 이어 붙이지 않고 `scripts/dev-ssm-secret-copy.sh`만 쓴다. 직접 이어 붙이면 양쪽 읽기가 모두 실패해도 "같음"이 나오거나, 없는 JSON 키가 `null`로 저장될 수 있다.

```bash
# --new 이름은 "비밀별 사용처" 표의 새 SSM 이름을 그대로 쓴다. jwt는 아래 두 번을 모두 실행한다.
# 기대 계정 번호는 실행자가 준다. 저장소에 적지 않는다.
export DEV_AWS_ACCOUNT_ID=<DEV 계정 번호>

# jwt ① signing_key 필드만
scripts/dev-ssm-secret-copy.sh copy --old ranikun/dev/shared-identity/jwt --new /ranikun/dev/shared/jwt/signing_key --json-key signing_key --readers-confirmed

# jwt ② 비밀 원문 전체. --json-key를 주지 않는다
scripts/dev-ssm-secret-copy.sh copy --old ranikun/dev/shared-identity/jwt --new /ranikun/dev/shared/jwt/finance_reference_key --readers-confirmed

# 옮기기(일반형): 저장한 뒤 자동으로 비교한다
scripts/dev-ssm-secret-copy.sh copy --old ranikun/dev/<옛 이름> --new /ranikun/dev/<서비스 또는 shared>/<새 이름> --json-key <키> --readers-confirmed

# 전용 키를 선택했으면 키 ID를 함께 준다
scripts/dev-ssm-secret-copy.sh copy --old ranikun/dev/<옛 이름> --new /ranikun/dev/<서비스 또는 shared>/<새 이름> --json-key <키> --kms-key-id <키 ID> --readers-confirmed

# 비교만 다시 하기
scripts/dev-ssm-secret-copy.sh compare --old ranikun/dev/<옛 이름> --new /ranikun/dev/<서비스 또는 shared>/<새 이름> --json-key <키>

# 전용 키를 선택했으면 비교에도 같은 키 ID를 준다
scripts/dev-ssm-secret-copy.sh compare --old ranikun/dev/<옛 이름> --new /ranikun/dev/<서비스 또는 shared>/<새 이름> --json-key <키> --kms-key-id <키 ID>
```

- 필요한 것: aws CLI 2.13 이상, jq. 실행자 권한은 옛 비밀 읽기, 새 파라미터 쓰기와 읽기, `ssm:DescribeParameters`(키 확인용, 값은 나오지 않음), 전용 키를 쓰면 그 키의 암호화와 복호화다.
- 암호화 키 비교: `--kms-key-id`를 빼면 기본 키(`alias/aws/ssm`)여야 한다. 전용 키는 키 ID나 이 계정·리전의 키 ARN으로 준다. 둘은 같은 키로 본다. 별칭은 가리키는 키가 바뀔 수 있어 받지 않는다. 파라미터가 별칭으로 저장돼 있으면 비교할 수 없으므로 확인 실패(3)다.
- JSON 키로 읽는 비밀은 키마다 한 번씩 실행한다. JSON 키 없이 통째로 읽는 비밀은 `--json-key`를 뺀다.
- 결과와 종료 코드:

| 종료 코드 | 화면 | 뜻 | 다음 행동 |
| --- | --- | --- | --- |
| 0 | 같음 | 양쪽을 모두 읽었고 값이 정확히 같다. 암호화 키도 기대한 키다 | 다음 단계로 간다 |
| 1 | 다름 | 암호화 키는 맞지만 값이 다르다 | 멈춘다 |
| 2 | (거부 이유) | 이름, 계정, 확인 표시, 크기, 키 표기, aws CLI 버전 등이 맞지 않아 쓰지 않았다 | 이유를 고친다 |
| 3 | 확인 실패 | 한쪽이라도 읽지 못했거나, JSON 키가 없거나, 빈 값이다. 또는 암호화 키를 읽지 못했거나 기대한 키가 아니다. "같음"이 아니다 | 화면의 이유를 보고 권한, 이름, 암호화 키를 확인한다. 암호화 키가 다르면 멈추고 a 단계 되돌리기를 따른다. "아무것도 쓰지 않았다"가 나왔으면 `copy`를, 그 밖에는 `compare`를 다시 한다 |
| 4 | (쓰기 실패 이유) | 이미 있는 이름이거나, 저장됐는지 알 수 없다 | `compare`로 확인한다 |

- 도구가 막는 것: `finance_reference_key`로 끝나는 새 이름에 `--json-key`를 준 경우, 허용 경로 밖 이름, 공용 DB 관리자 비밀, 기대와 다른 계정, 문자열이 아닌 값, 4096바이트 초과, NUL이나 CR(윈도 줄바꿈)이 있는 값, 기대와 다른 암호화 키, 2.13 미만 aws CLI, 이미 있는 이름 덮어쓰기, `set -x`, aws CLI의 `cli_history` 기록.
- 도구가 막지 못하는 것: 관리자 비밀의 내용이 다른 이름의 비밀에 들어 있는 경우. 이름으로만 판단한다.
- 끝 줄바꿈도 값의 일부로 그대로 옮기고 비교한다.
- 이전 중 값 교체 금지: 비교가 맞지 않는다고 값을 새로 발급하거나 회전하지 않는다.
- 도구는 가짜 `aws`로만 시험했다(`scripts/tests/test_dev_ssm_secret_copy.py`). 실제 AWS에서는 아직 실행하지 않았다(NOT_RUN).

## 단계 (RPL-636 0~7)

각 단계 안의 서비스 절차는 아래 공통 절차 a~h를 따른다. 공통 절차에 멈출 조건과 되돌리기를 붙였다. 한 번에 한 서비스만 바꾼다. 예외는 jwt의 ② 하나다(위 "jwt 비밀은 두 개로 옮긴다").

### 전체 순서

상한 절차서는 `docs/runbooks/dev-ecs-execution-boundary.md`(PR 182, dev에 병합됨)다. 병합은 AWS 적용이 아니다. 실제 적용 여부는 순서 1에서 확인한다. 상한의 내용, 입력값, 비교 방법은 그 문서가 정본이며 여기에 복사하지 않는다. 단계마다 별도 Owner 승인을 받는다.

| 순서 | 할 일 | 상한 절차서 | 이 절차서 |
| --- | --- | --- | --- |
| 1 | 새 상한 생성 | 가 | - |
| 2 | 현재 상한과 비교, 시뮬레이터 보조 확인 | 나, 다 | - |
| 3 | 첫 파라미터 생성(도구가 값과 키를 자동 비교) | 라 | a |
| 4 | 새 상한을 붙인 일회성 작업으로 SSM 읽기 확인 | 마 | c-1 |
| 5 | 서비스 하나에 새 상한 연결, 기존 비밀로 정상 기동 확인 | 바 | c-2 |
| 6 | 값을 다시 비교하고, 서비스 설정을 SSM 참조로 전환하고 기동 확인 | 사 | b, d, e |
| 7 | 옛 권한 제거와 관찰 | 아 | f, g |
| 8 | 옛 비밀 삭제 예약 | 아 | h |

- 1과 2가 끝나고 0단계의 멈출 조건(읽기 주체 정리 또는 전용 키)을 통과하기 전에는 3을 하지 않는다.
- Finance는 상한 절차서의 범위 밖이다. 1, 2, 4, 5의 상한은 "2. Finance"에 적은 Finance 상한으로 바꿔 읽고, 순서와 멈출 조건은 같게 지킨다.

### 공통 절차 (서비스마다 반복)
- a. 값 옮기기: 새 상한의 생성과 비교(순서 1, 2), 위 원칙과 읽기 주체 조사를 먼저 통과한 뒤 Owner가 도구의 `copy`를 실행한다. 멈출 조건: 종료 코드가 0이 아니다. 같은 이름이 이미 있으면(4) `compare`를 실행하고, "같음"일 때만 이어 간다. 전용 키를 선택했으면 `compare`에도 `--kms-key-id`를 준다. 덮어쓰지 않는다. 되돌리기: 이번에 새로 만든 파라미터만 아래 "확인용 자원 정리"대로 지운다. 전부터 있던 파라미터의 값이나 키가 다르면 지우지 말고 Owner에게 묻는다. 옛 비밀은 그대로다.
  - a를 하기 전에 옛 비밀마다 자동 교체가 꺼져 있는지 확인한다. 켜져 있으면 전환 중에 옛 값만 바뀐다. 아래 명령은 교체 여부만 보여 주고 값과 ARN은 출력하지 않는다. 오류 문구에는 계정 정보가 섞일 수 있으니 PR이나 채팅에 붙이지 않는다.

    ```bash
    aws secretsmanager describe-secret --secret-id ranikun/dev/<옛 이름> --region ap-northeast-2 --query RotationEnabled --output json
    ```

  - `false`나 `null`이면 꺼져 있다. `true`이거나 명령이 실패하면 멈추고 Owner에게 묻는다. 교체 설정을 이 절차에서 바꾸지 않는다. 실제 설정은 아직 확인하지 못했다(UNKNOWN).
- b. 값 비교: d 단계 직전에 도구의 `compare`를 다시 실행한다(전용 키면 `--kms-key-id` 포함). 값과 암호화 키를 함께 확인한다. 처음 실행 때는 `describe-parameters`의 `KeyId`가 어떤 표기로 나오는지 확인한다(값은 나오지 않는다). 도구는 기본 키를 `alias/aws/ssm`으로 기대하며, 실제 표기는 아직 확인하지 못했다(UNKNOWN). 표기가 달라 "확인 실패"가 나오면 넘어가지 말고 도구를 먼저 고친다. 멈출 조건: "같음"(종료 코드 0)이 아니다. "확인 실패"도 멈춘다. 되돌리기: 이번에 새로 만든 파라미터만 아래 "확인용 자원 정리"대로 지우고 a부터 다시 한다. 옛 비밀은 고치지 않는다. 서비스 설정은 아직 바뀌지 않았다.
- c. 권한 상한 확인: 상한이 SSM 읽기를 막으면 서비스 기동이 실패한다. 그래서 서비스를 건드리기 전에 일회성 작업으로 먼저 확인한다. 자세한 방법은 상한 절차서의 마, 바 단계를 따른다.
  - c-1. 일회성 읽기 확인: 새 상한을 붙인 일회성 작업이 첫 파라미터 하나만 읽어 성공하는지 본다. 일회성 작업과 그 역할을 만드는 것도 별도 Owner 승인을 받는다. 값은 로그에 찍지 않는다. 정책 시뮬레이터 결과만으로 통과시키지 않는다. 멈출 조건: 권한 거부 또는 KMS 거부. 되돌리기: 아래 "확인용 자원 정리"를 따른다. 서비스는 아직 바뀌지 않았다.
  - c-2. 새 상한 연결: c-1이 성공한 뒤 서비스 하나에만 새 상한을 연결한다. 비밀은 아직 Secrets Manager에서 읽는다. 정상 시작, 헬스 체크, 로그인과 인증을 확인한다. 멈출 조건: 기동 실패, 권한 거부 로그, 인증 실패. 되돌리기: 역할의 상한을 옛 상한으로 되돌리고 새 배포를 낸다.
  - c-1과 c-2가 모두 성공하기 전에는 d로 가지 않는다.
- d. 서비스 설정 전환: `secrets` 값을 옛 Secrets Manager 주소에서 SSM 주소로 바꾸고, 같은 PR에서 실행 역할 목록(`execution_secret_arns`)에도 같은 주소를 넣는다. JSON 키 접미사가 있던 참조는 키마다 만든 파라미터를, 접미사가 없던 참조는 원문 파라미터를 가리키게 한다. jwt의 ②는 4단계 core가 아니라 5단계 gateway에서 바꾼다. 멈출 조건: plan에 서비스 설정 외의 변화가 있다. 되돌리기: 옛 주소로 되돌리고 새 배포를 낸다. 옛 주소 형식은 모듈이 계속 받는다.
- e. 기동 확인: 서버를 켜서 정상 시작, 헬스 체크, 로그인과 인증(토큰 발급과 검증)을 확인한다. 멈출 조건: 기동 실패, 권한 거부 로그, 인증 실패. 되돌리기: d와 같다.
- f. 옛 권한 제거: 서비스가 안정되면 옛 Secrets Manager 주소를 실행 역할 목록에서 뺀다. 멈출 조건: 같은 비밀을 아직 쓰는 서비스가 남아 있다. 되돌리기: 목록에 옛 주소를 다시 넣는다.
- g. 관찰: Owner가 기간을 정한다. 권장 기준은 정상 로그인과 인증이 여러 번 확인된 뒤 7일 이상이다. 멈출 조건: 관찰 중 오류가 난다.
- h. 옛 비밀 삭제 예약(별도 Owner 승인): 아래 "삭제 예약 전 확인"을 모두 통과한 뒤, 최소 7일 복구 기간을 둔 예약만 한다. 즉시 삭제는 하지 않는다. 되돌리기: 예약 기간 안에 취소한다.

### 확인용 자원 정리

- 일회성 작업과 역할: c-1이 끝나면 성공이든 실패든 지운다. 실패했으면 원인을 기록한 뒤 지운다.
  1. 실행 중인 일회성 작업이 없는지 확인한다.
  2. 이번 확인용으로 만든 작업 정의 리비전을 등록 해제하고, 역할과 그 역할의 정책을 지운다. 서비스가 쓰는 작업 정의와 역할은 지우지 않는다.
  3. 새 상한 정책은 지우지 않는다.
- 첫 파라미터: c-1이 성공하면 그대로 서비스 전환에 쓴다. 지우지 않는다.
- 첫 파라미터를 지우는 경우는 되돌릴 때뿐이다. 아래를 모두 확인하고 별도 Owner 승인을 받은 뒤, 정확한 이름 하나만 지운다. 경로 단위로 한꺼번에 지우지 않는다.
  1. 이번에 `copy`가 새로 만든 파라미터다. 종료 코드 4로 끝나 누가 만들었는지 모르면 지우지 않고 Owner에게 묻는다.
  2. 그 이름을 가리키는 서비스 설정과 활성 작업 정의가 없다.
  3. 옛 비밀이 Secrets Manager에 그대로 있다.

### 0. Finance 계정 확인과 선행 조건
- 확인: 대상 계정과 리전이 DEV인지 확인한다. 이번 전환은 DEV 계정에서만 한다.
- 선행 조건: Finance의 `shared-db-admin` 참조는 RPL-343 Finance 전용 DB 계정(`finance/db-runtime`)으로 바꿔 없앤다. SSM으로 옮기지 않는다. 이 전환이 끝나기 전에는 Finance 단계로 넘어가지 않는다.
- 0단계의 "읽기 주체 조사"(위 절)가 통과해야 값을 넣을 수 있다.
- 멈출 조건: 계정이나 리전이 다르다.
- 되돌리기: 해당 없음.

### 1. 미사용·DART 비밀 확인
- 확인: 위 표에서 사용처가 없는 비밀과 DART 관련 비밀이 있는지 본다. 있으면 Owner가 삭제 여부를 따로 정한다.
- 멈출 조건: 사용처를 모르는 비밀이 있다.
- 되돌리기: 해당 없음(조사 단계다).

### 2. Finance
- `shared-db-admin`은 SSM으로 옮기지 않는다. Finance의 참조는 별도 작업인 RPL-343 Finance 전용 DB 계정(`finance/db-runtime`) 전환으로 없앤다. 이 작업이 끝나기 전에는 Finance 단계로 넘어가지 않는다.
- 다른 이름의 SSM 파라미터로 `shared-db-admin` 내용을 복제해 만들지 않는다.
- `environments/dev/finance/variables.tf:77-79, 100`의 차단 규칙은 그대로 둔다.
- 사용처가 모두 없어지기 전에는 `shared-db-admin`을 Secrets Manager에 유지한다.
- 공통 절차 a~h는 finance-api의 #8 `finance/trusted-context` 전환에 적용한다(단계 5의 gateway 전환까지 끝나야 옛 비밀을 지운다).
- finance 상한: `environments/dev/finance-bootstrap/main.tf:71-76`에 `ssm:GetParameters` 문장이 있다(PR 152, 기본 빈 목록). dev 브랜치에 병합되어 있다. 라이브 상한에 적용되었는지는 확인 필요(UNKNOWN). 적용 여부를 확인하기 전에는 finance에 SSM 주소를 넣지 않는다.
- #10 `finance/db-runtime`은 RPL-343이 끝나면 Finance 서비스가 실제로 쓰는 비밀이 된다. 그래서 Finance 서비스가 SSM으로 옮겨진 뒤, 옛 주소를 가리키는 작업 정의 리비전(지금은 등록만 돼 있다)을 정리하고, release 작업 `finance-runtime-db-role`(`environments/dev/release/platform/finance-runtime-db-role.tf:48-53`)이 옛 주소를 받지 않게 한 뒤에만 옛 비밀을 예약한다.

### 3. Carelog
- 공통 절차 a~h를 carelog-api에 적용한다. 대상 비밀은 #1, #3, #4, #5, #6, #7이다. #2 `shared-db-admin`은 여기서 옮기지 않는다. 단, #7 `server-bundle`은 크기 확인이 끝나야 한다.
- #11 `carelog/migrate-db`는 일회성 release 작업이라 이 단계의 범위 밖이다(Owner 확인).

### 4. Core·공용
- 공통 절차 a~h를 core에 적용한다. 대상 비밀은 #1, #3, #4, #5다. #3 jwt는 ①만 바꾼다. #2 `shared-db-admin`은 여기서 옮기지 않는다.
- #2 `shared-db-admin`은 어느 서비스에서도 SSM으로 옮기지 않는다. 서비스별 전용 DB 계정으로 바꿔 참조를 없애는 별도 작업이 끝나고 release 작업 `finance-runtime-db-role`도 바뀐 뒤에만 옛 비밀을 지울 수 있다. 그 전까지 Secrets Manager에 유지한다. Aurora 관리자 비밀 후보이므로 최종 유지 여부는 Owner가 정한다.

### 5. Gateway·공용
- 공통 절차 a~h를 gateway에 적용한다. 대상 비밀은 #3, #5, #6, #8, #9다. #3 jwt는 ①과 ②를 바꾸며, ②는 core와 함께 한 번에 바뀐다. cloudflared 토큰(#9)은 Tunnel 연결을 확인한다.
- 이 단계가 끝나야 #3, #5, #6, #8, #9의 옛 비밀을 지울 수 있다.

### 6. 깨우기
- ecs-wake 경로가 옛 비밀을 읽는지 확인한다. 이 PR은 ecs-wake를 건드리지 않는다. 읽는 경로가 있으면 Owner가 따로 정한다.
- 멈출 조건: 깨우기 경로가 옛 비밀을 읽는데 전환 계획에 없다.

### 7. Dev AI
- Dev AI 로그인(identity-lambda)은 이 PR에서 건드리지 않는다. 이 단계는 확인만 한다. 옛 비밀을 읽는 경로가 남아 있으면 옛 비밀 삭제를 멈춘다.

## 삭제 예약 전 확인 (h 단계 전)

모두 통과해야 옛 비밀 삭제 예약을 한다.
- 저장소 전체 검색: 옛 주소가 Terraform, 작업 정의, 스크립트, 문서 어디에도 남아 있지 않은지 확인한다.
- 저장소에 없는 실제 설정값: 저장소 검색으로는 커밋하지 않은 tfvars를 찾지 못한다. `shared-identity/jwt`를 지우기 전에는 실제 `dev_dual_auth.jwt_signing_key_secret_arn` 값이 `/ranikun/dev/shared/jwt/finance_reference_key`의 SSM 주소인지 확인한다. 주소를 PR이나 채팅에 붙이지 않는다.
- 등록된 작업 정의: 리비전 목록에서 옛 주소를 가리키는 활성 리비전이 없는지 확인한다.
- 일회성 release 작업: `environments/dev/release/platform/finance-runtime-db-role.tf`, `environments/dev/release/carelog/migrate.tf` 등 JSON 키 참조를 쓰는 작업을 확인한다.
- CloudTrail: 옛 비밀에 대한 `GetSecretValue` 호출이 없는 기간을 확인한다. Owner가 기간을 정한다.
- 멈출 조건: 하나라도 남아 있다.

## 네트워크 (IPv6 없이 SSM에 닿는가)

- 실측: ECS 태스크 4개는 퍼블릭 IP 할당이 켜져 있다.
- 코드 근거: Finance 변수는 DEV에서 `preserve.assign_public_ip = true`를 요구한다. NAT와 VPC 엔드포인트가 없는 IGW 전용 서브넷이라 퍼블릭 IP가 있어야 Secrets Manager와 로그에 닿는다는 설명이 있다.
- 따라서 SSM도 같은 IPv4 송신 경로를 쓴다. 새로 필요한 경로는 없다고 본다.
- 확인하지 못한 것: ECS가 비밀을 주입할 때 태스크 네트워크를 거치는지 공식 문서는 이 세션에서 확인하지 못했다(NOT_RUN). 실제 확인은 e 단계 기동 확인으로 한다.

## 범위 밖

- `release/platform/finance-runtime-db-role`과 `release/carelog/migrate`의 JSON 키 참조는 별도 릴리스 작업이다. 이 PR은 ECS 서비스 4개만 다룬다.
- PR 151(IPv6)과 PR 154는 건드리지 않는다.
- Dev AI 로그인(identity-lambda)과 ecs-wake는 건드리지 않는다.
