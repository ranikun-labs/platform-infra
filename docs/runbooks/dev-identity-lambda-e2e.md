# DEV Identity Lambda: 배포 준비와 E2E 실행 조건 (RPL-446, Draft)

목표: Dev AI Open Beta의 DEV E2E(가입, 이메일 인증, 로그인, OAuth 동의, MCP 도구 호출, 갱신, 로그아웃·회수)를 돌릴 수 있게 Identity Lambda의 DEV 인프라를 준비한다.

현재 상태: Terraform 후보 코드(`environments/dev/identity-lambda`)만 있다. Apply, Secret 값 주입, 배포, DB Cutover는 하지 않았다. 실제 E2E 성공 전까지 출시 판정은 BLOCKED다.

## 1. 이 루트가 하는 일, 하지 않는 일

| 구분 | 내용 |
|---|---|
| 재사용 (관리 안 함) | 계정 상태 테이블, handoff 테이블, DEV HTTP API(devai), SES 검증 신원, dev-boundary 정책 |
| 신규 (이 루트) | Lambda(java21, 1024MB, SnapStart PublishedVersions, alias `live`), 실행 역할, 관심사별 인라인 정책, 로그 그룹, Secret 껍데기 3개(서명 키, 이메일 HMAC 키), API 통합·경로·호출 권한 |
| identity 테이블 | `identity_table_name`(기본값 없음, Owner 확정). 재사용이면 Lambda에 항목 권한만 붙고, `create_identity_table=true`면 pk/sk·TTL·PITR·삭제 방지 테이블을 함께 만든다 |
| 도입 안 함 | NAT, ElastiCache, VPC 연결, 상시 실행 서버 |
| 기본값 | `identity_lambda_enabled=false`면 아무것도 계획하지 않는다 |

재사용 테이블 이름은 조사 결과(RPL-446 제안서)에서 가져왔고 이 저장소 코드에는 없다. plan 전에 실제 DEV 계정과 대조한다(UNKNOWN).

## 2. 시작 전 필요한 값 (Owner·운영 세션)

| 값 | 상태 |
|---|---|
| Lambda zip (`./gradlew -p platform-core :app:lambdaZip`)와 SHA-256(base64) | platform-services PR 107 병합 후 생성. 배포 경로(직접 zip 또는 S3)는 UNKNOWN |
| `account_status_clock_skew_seconds` | Owner 결정, 필수 입력, 10~30초. 토큰 회수 시각에 더하는 여유이기도 하다. 10 미만은 앱이 시작하지 않고, 30 초과는 상한 검사가 들어간 앱(RPL-559)부터 시작하지 않는다. 기본값(10)이 없는 앱 버전은 미설정이어도 시작하지 않으므로 항상 넣는다 |
| `api_id`, 스테이지 자동 배포 여부 | 기존 HTTP API 확인 필요 (UNKNOWN) |
| `permissions_boundary_arn` | 신규 상한 정책은 운영 세션이 만든다(DEC-085). 이 루트는 만들지 않는다 |
| `ses_identity_arn`, `ses_configuration_set_arn`, `ses_from_address` | 앱에 SES 발송 호출부가 있다(`SesVerificationCodeSender`, `sender=ses`일 때만 연결, SESv2 `SendEmail`). `sender=dev`(DEV 메모리 메일함)이면 비워 둔다. 발신 주소·신원은 DEV에서 검증된 값만 쓴다 |
| `dev_ai_auth` | Dev AI 설정 묶음. 기본 꺼짐. 켜려면 issuer, audience, 허용 Origin, sender, 시간·횟수 값, 동의 클라이언트가 Owner 값으로 필요하다. 코드·기본값에 추측 값은 없다 |
| `frontend_origins` | 실제 값 UNKNOWN. CORS는 API 소유자와 앱 설정 단계에서 적용 |
| Dev AI 서명 키·이메일 HMAC 키 값 | Owner가 Secret에 직접 주입. 코드·state·로그에 남기지 않는다 |
| 이메일 HMAC 키 | 이 루트가 Secret 껍데기 `ranikun/dev/identity/devai-email-hmac-key`를 만든다(이름은 Writer 제안, Owner 확정 전). 값은 Owner가 out-of-band로 주입하며 서명 키와 값이 달라야 한다 |
| Google OAuth 클라이언트 Secret (RPL-557) | `dev_ai_google.create_secret=true`일 때 껍데기 `ranikun/dev/identity/devai-google-oauth-client`를 만든다. 값은 Owner가 주입한다(SecretBinary 또는 Base64 SecretString, 디코드 후 32바이트 이상. 평문 SecretString은 앱 시작 실패). 실행 역할의 `secrets-read` 정책 리소스 목록에 이 ARN이 포함되어 `GetSecretValue`가 허용된다(코드 확인, RPL-450). 이 항목은 이전 런북에서 빠져 있었다 |
| 비밀값을 앱이 읽는 방식 | 앱은 Secrets Manager에서 첫 사용 시 값을 읽는다(`SecretsManagerSecretFetcher`). 환경값에는 Secret ID(이름 또는 ARN)만 넣는다. SnapStart 스냅샷에 값이 고정되지 않도록 하기 위해서다 |

## 3. 순서

1. 계약 발효(#119)와 platform-services #104·#106·#107 병합 확인. 미발효 계약에 의존하는 코드는 활성화하지 않는다.
2. 운영 세션: dev-boundary 정책 생성, (필요 시) 신규 테이블 허용 범위 확인.
3. 이 PR 병합 후 Terraform plan 실행(아래 명령). 결과를 Owner가 검토.
4. Owner Gate: Apply.
5. Owner Gate: Secret 값 주입(서명 키, 이메일 HMAC 키).
6. Lambda zip 업로드·새 버전 게시(SnapStart는 게시 버전에만 적용). alias가 새 버전을 가리키는지 확인.
7. SnapStart 복원 시험: 복원 후 `SecureRandom`·UUID·nonce가 요청마다 새로 생성되는지, DynamoDB 연결이 복원 후 정상인지 확인.
8. API 경로 스모크 시험 → E2E.

## 4. 수동 plan 절차 (실행하지 않았다)

실제 plan은 Owner가 승인한 DEV 자격 증명으로만 만든다. 이 문서는 절차만 적는다. 값(계정 번호, ARN, 버킷 이름, 해시)은 문서·Jira·로그에 쓰지 않는다.

**1. 입력은 환경 변수 이름으로만 준비한다.** `scripts/dev-terraform`이 읽는다. 값은 셸 세션 또는 비공개 위치에만 둔다.

| 이름 | 역할 |
|---|---|
| `DEV_AWS_ACCOUNT_ID` | DEV 계정 ID(12자리). 스크립트가 STS 신원과 대조한다 |
| `DEV_AWS_ROLE_NAME` | Owner가 승인한 DEV 역할 이름(세션 이름 아님) |
| `DEV_STATE_BUCKET`, `DEV_STATE_REGION` | 기존 DEV state 버킷과 리전. 이 루트는 backend 키(`dev/identity-lambda/terraform.tfstate`)를 `versions.tf`에 고정한다 |

**2. tfvars는 루트 안의 gitignore된 `terraform.tfvars`(`*.tfvars`는 `.gitignore`에 포함)나 `TF_VAR_*`로 준비한다. 값은 이 문서에 쓰지 않는다.** 항목 이름만 나열한다.

- 필수 또는 기능 스위치: `identity_lambda_enabled`, `lambda_filename`, `lambda_source_code_hash`, `api_id`, `permissions_boundary_arn`
- 테이블·저장소 이름: `identity_table_name`, `create_identity_table`, `account_status_table_name`, `handoff_table_name`
- 실행 설정: `lambda_memory_mb`, `lambda_timeout_seconds`, `lambda_reserved_concurrency`, `account_status_clock_skew_seconds`, `log_retention_days`
- 연동: `api_route_keys`, `frontend_origins`, `ses_identity_arn`, `ses_configuration_set_arn`, `ses_from_address`, `dev_ai_auth`, `dev_ai_signup_enabled`, `dev_ai_google`, `dev_ai_terms`, `dev_ai_privacy_notice_version`, `dev_ai_disconnect_audience`, `dev_ai_password_reset`, `disconnect_enabled`, `create_upstash_secret`, `extra_environment`, `tags`
- `aws_account_id`는 스크립트가 넣으므로 tfvars에 쓰지 않는다. `aws_region`은 tfvars에서 준다.

`permissions_boundary_arn`은 운영 세션이 상한 정책을 만든 뒤에만 넣을 수 있다(DEC-085). 정책이 없으면 plan하지 말고 먼저 운영 세션에 요청한다.

**3. plan을 만든다(스크립트가 backend 검사, plan context 기록, 삭제 차단을 한다).**

```bash
export DEV_AWS_ACCOUNT_ID=<dev-account-id> DEV_AWS_ROLE_NAME=<approved-role> \
  DEV_STATE_BUCKET=<dev-state-bucket> DEV_STATE_REGION=<region>
scripts/dev-terraform plan identity-lambda <repo 밖 비공개 경로>/identity.tfplan
```

- 스크립트는 `plan`마다 `show -json`으로 삭제(delete)·교체(replace)를 세고, 하나라도 있으면 plan 파일을 지우고 종료한다. 이 검사는 CI의 `plan_destroy_gate.sh`와 같다.
- plan 파일과 `.dev-context`는 저장소 밖 비공개 위치에만 둔다. 끝나면 삭제한다.

**4. 허용 목록 검사(사람이 확인한다).** 스크립트 출력의 `Resource actions:`와 `Destructive changes (delete or replace): 0`을 확인한다. 추가로 스크립트가 출력한 주소별 줄(`<address> | <action> | changed attributes: ...`)에서 주소 앞부분(리소스 타입)이 아래 목록 밖이면 중단한다. 값은 출력되지 않으므로 이 줄만 본다. 스크립트가 임시 디렉터리를 지우므로 `terraform show`를 따로 실행하지 않는다(init이 필요해 실패한다).

- 허용 타입(이 루트만): `aws_secretsmanager_secret`, `aws_cloudwatch_log_group`, `aws_dynamodb_table`, `aws_iam_role`, `aws_iam_role_policy`, `aws_lambda_function`, `aws_lambda_alias`, `aws_apigatewayv2_integration`, `aws_apigatewayv2_route`, `aws_lambda_permission`. 기타 타입이 있으면 중단한다.
- 허용 action: `create`, `update`. `delete`·`replace`(`delete,create`)는 0이어야 한다. 있으면 apply하지 않고 Owner에게 보고한다.
  - 예외 1건(RPL-450 한정, 9절): `aws_apigatewayv2_route`의 `delete` 1건 `ANY /api/v1/auth/dev-ai/{proxy+}`만 허용된다. 이 키가 정확 경로 목록으로 바뀌면서 제거된다. 이 외 delete·replace는 여전히 0이어야 한다. 스크립트의 삭제 차단이 이 delete에서 멈추므로 apply 전에 Owner가 예외를 명시 승인한다.
- 식별자(계정 번호, ARN, API ID, 버킷 이름)는 보고문에서 `<acct>` 같은 자리표시자로 바꾼다.

**5. 적용은 이 문서 범위 밖이다.** `scripts/dev-terraform apply`는 검토한 plan의 SHA-256을 Owner가 확인한 뒤에만 쓴다.

자격 증명이 없어 plan은 NOT_RUN이다. 로컬 검증은 `terraform fmt -check -recursive`, `init -backend=false`, `validate`, `test`(mock provider)까지다.

## 5. E2E 검증 단계 (배포 후)

| 단계 | 확인 | 합격 기준 |
|---|---|---|
| 가입 | 가입 API 호출 | 계정 생성, 중복 가입은 거부 |
| 이메일 인증 | DEV 인증 코드 발송 → 확인 | 이메일 평문이 로그·감사 기록에 남지 않음 |
| 로그인 | 로그인 API | Access Token(30분 수명), Refresh Token은 HttpOnly·Secure 쿠키 |
| OAuth 동의 | consent token → confirm | 동의 토큰 1회만 사용 가능 |
| MCP 도구 호출 | Bearer Access Token으로 호출 | Gateway 통과, 허용 도구만 성공 |
| 갱신 | Refresh 회전 | 이전 Refresh 재사용 시 Family 거부 |
| 로그아웃·회수 | 현재 Family 로그아웃, 계정 회수 | 이후 호출 거부 |
| 격리 | Finance·Carelog·MCP 세션 경로 | 변경 없음 (경로는 `/api/v1/auth/dev-ai/` 아래로 제한) |

경로는 PR 107 기준 값이다. 최종 경로는 발효된 계약을 따른다.

## 6. 롤백

- `identity_lambda_enabled=false` 후 apply(Owner Gate)는 Lambda·역할·정책·Secret 껍데기·API 통합을 제거한다.
- identity 테이블 항목 권한은 `dev_ai_auth.enabled`일 때만 붙는다. 이유: API 경로는 `/api/v1/auth/dev-ai/`로 제한되어 있어(변수 검증), Dev AI 기능이 꺼지면 이 테이블을 쓰는 경로로 요청이 도달하지 않는다. 최소 권한을 위해 꺼진 상태에서는 권한을 주지 않는다. 재사용 테이블이든 신규 테이블이든 기능을 켜면 같은 권한이 붙는다.
- 신규 identity 테이블은 Lambda 스위치와 분리되어 있다(`create_identity_table`). Lambda를 꺼도 테이블은 계획에서 삭제되지 않는다. 삭제 방지와 `prevent_destroy`가 걸려 있어 삭제는 별도 Owner Gate다.
- 테이블이 이미 있을 때의 롤백 순서:
  1. 먼저 `identity_lambda_enabled=false`만 바꾼다. `create_identity_table=true`는 유지한다(false로 바꾸면 테이블 삭제가 계획되어 `prevent_destroy`로 실패한다).
  2. plan에서 테이블 삭제가 없는지 확인한 뒤 apply한다.
  3. 테이블 제거가 필요하면 별도 Owner Gate에서 삭제 방지 해제와 `prevent_destroy` 제거를 한 뒤 진행한다.
- Secret은 삭제 후 복구 대기(recovery window) 7일 동안 같은 이름을 다시 만들 수 없다. 이 기간에 다시 켜면 생성이 충돌한다. 다시 켜기 전에 대기 기간이 끝났는지 확인하거나, 운영 세션이 복구(restore)하거나 이름을 바꾼다.
- API 경로만 끄려면 `api_route_keys=[]`. 이 경우 이 루트의 Dev AI 경로는 Lambda에 도달하지 않는다(Lambda 기능은 남는다). 등록되지 않은 `/api/v1/auth/dev-ai/` 요청의 최종 처리는 platform 루트 Tunnel 라우트 존재 여부에 따른다. Tunnel 라우트가 있으면 Gateway로 전달되고, 없으면 404다. Gateway의 실제 처리 동작은 UNKNOWN(DEV 측정 필요).
- 경고(가입 스위치, 10절): 가입 스위치 커밋을 되돌려 apply하거나 `live`를 이 값이 없는 이전 버전으로 옮기면 신규 가입이 다시 열린다.
  - 다른 변경을 롤백할 때도 가입 스위치 커밋은 되돌리지 않는다.
  - apply나 버전 이동 뒤에는 매번 10절의 설정 확인을 한다. 값이 없거나 틀리면 10절의 비상 닫기를 한다.
- RPL-450 이후 롤백(9절 상세):
  1. 1순위: 이 PR 커밋을 되돌린 커밋(`git revert`)을 같은 방식으로 plan·apply한다. 되돌리면 `ANY /api/v1/auth/dev-ai/{proxy+}`가 다시 생기고 변수 검증도 이전 값으로 돌아간다.
  2. 2순위: 정확 경로만 끄려면 `api_route_keys=[]`.
  3. 최후 수단: `identity_lambda_enabled=false` (Owner Gate, 9절의 Secret 복구 대기 주의).
  - 주의: 현재 검증은 `ANY`와 `{proxy+}`를 거부한다. 그래서 tfvars로 이전 catch-all 값(`ANY /api/v1/auth/dev-ai/{proxy+}`)을 넣으면 plan이 실패한다. 이전 값으로 되돌리려면 1순위(커밋 되돌리기)를 쓴다.

## 7. Gateway Redis 확인 (읽기 전용, 실제 접속 안 함)

- 설정상 존재: Gateway는 `PLATFORM_GATEWAY_REDIS_HOST/PORT/KEY_PREFIX/TLS_ENABLED`를 사용한다(platform-services `gateway-app` application.yml). DEV dual-auth 옵트인은 이 키가 있어야 통과한다(`environments/dev/platform/services.tf`).
- DEV Valkey는 `enable_valkey` 기본 false로 꺼져 있다(`environments/dev/shared`). 관리형 Valkey는 TLS 필수이며 Core Identity 클라이언트의 TLS 지원이 검증되지 않아 켜지 않는 것으로 문서화되어 있다.
- Upstash: Dev AI 인증 코드(platform-services `feat/RPL-446-devai-auth-api` a7ca0e6)의 .java·yml·properties 어디에도 Upstash 참조가 없다(대소문자 무시 검색, 문서 2곳만 언급). 그래서 Secret 껍데기(`ranikun/dev/identity/upstash`)는 `create_upstash_secret` 기본 false로 만들지 않는다. 이후 계약이 필요로 할 때만 켠다.
- 실제 연결 가능 여부: UNKNOWN (접속 시도하지 않음).

## 8. RPL-536 POC 잔여 리소스

이 저장소 코드에서 RPL-536 또는 POC 리소스는 찾지 못했다. 삭제 후보 없음. 계정 쪽 잔여 리소스는 실제 계정 조회가 필요하다(UNKNOWN). 삭제는 하지 않았다.

## 6. 통합 브랜치와 API 연결 (main 기준)

- 이 루트의 `api_id`는 main의 `environments/dev/platform/devai-api-domains.tf`가 만드는 API `<name_prefix>-devai-api-domains`(api 호스트용)를 가리켜야 한다. OAuth용 `<name_prefix>-devai-oauth-domains`가 아니다.
- 그 API에는 Gateway 프록시(Tunnel) 경로 `ANY /api/v1/auth/{proxy+}`가 있을 수 있다(platform 루트 `devai_gateway_origin_host`를 준 경우, `environments/dev/platform/devai-api-domains.tf`). 이 루트는 정확 경로만 등록하므로(9절) 더 이상 catch-all과 경쟁하지 않는다. 다만 Tunnel 라우트가 남아 있으면 등록되지 않은 dev-ai 요청은 Gateway로 넘어간다. 순서와 Apply 전 확인은 9-4절을 따른다.

## 9. RPL-450: 정확 경로 전환 (Identity Lambda 직접 연동)

배경: 기존 DEV 연결은 `ANY /api/v1/auth/dev-ai/{proxy+}` 한 개였다. 같은 접두 아래 어떤 경로·메서드도 Lambda에 닿는 상태였다. 이번 변경은 계약에 있는 경로만 명시 등록하고 나머지는 Lambda에 도달하지 않게 한다.

### 9-0. Apply 전 읽기 전용 확인 (모두 UNKNOWN until checked)

- platform 루트 `devai_gateway_origin_host` 값이 설정되어 있는지 확인한다. 설정되어 있으면 Tunnel 라우트가 생성된다.
- Tunnel 라우트 `ANY /api/v1/auth/{proxy+}` 존재 여부를 API에서 확인한다(읽기 전용).
- 비공개 tfvars에 `api_route_keys`를 설정했는지 확인한다. 옛 `ANY /api/v1/auth/dev-ai/{proxy+}` 값이 남아 있으면 검증에서 plan이 실패한다. 이 경우 값을 기본값(18개) 또는 목록에서 제거하고 다시 plan한다.
- 현재 DEV에 `ANY /api/v1/auth/dev-ai/{proxy+}` 라우트가 있는지 확인한다(삭제 예외 9-5의 대상).

### 9-1. 등록 경로 (기본값 18개, `api_route_keys`)

| 메서드 | 경로 (모두 `/api/v1/auth/dev-ai/` 아래) | 개수 |
|---|---|---|
| POST + OPTIONS | `signup`, `email-verification/request`, `email-verification/confirm`, `session/login`, `session/refresh`, `session/logout`, `consent/token`, `consent/confirm` | 16 |
| GET | `google/start`, `google/callback` | 2 |

- OPTIONS가 필요한 이유: API Gateway CORS는 꺼져 있고 CORS 응답은 Core가 만든다. POST 경로마다 OPTIONS 라우트가 있어야 preflight가 Lambda에 닿는다.
- 경로 출처: platform-services 컨트롤러 기준. 다른 분석 세션이 재확인 중이며 발효된 계약과 다르면 이 목록을 바꾼다(변수 검증이 그 외 경로를 막는다).
- 검증: 허용 메서드는 GET, POST, PUT, PATCH, DELETE, OPTIONS. `ANY`, `{proxy+}`, 달러 기본 라우트, 와일드카드는 plan 단계에서 거부된다.

### 9-2. disconnect/handoff

- 경로: `POST /api/v1/auth/dev-ai/disconnect/handoff`와 `OPTIONS /api/v1/auth/dev-ai/disconnect/handoff`. `disconnect_enabled=true`일 때만 두 개가 함께 추가된다(기본 false, 켜면 총 20개).
- 브라우저 호출이다. FE가 POST에 Authorization 헤더와 JSON을 실어 보내고 credentials는 omit이라 교차 Origin preflight(OPTIONS)가 필요하다.
  - 근거: platform-services `DevAiDisconnectHttpConfiguration.java:62-83`(OPTIONS permitAll), `DevAiDisconnectDynamoFlowTest.java:318-330`, oh-my-ai-fe `disconnect-handoff.ts:180-199`.
- 앱 쪽 보안 계약 검증 전에는 켜지 않는다. Open Beta 전 활성화 조건이다.

### 9-2-1. 약관·Google·비밀번호 재설정 입력 (RPL-557, RPL-631)

모두 기본은 비움 또는 꺼짐이다. 기본값이면 환경변수와 경로가 바뀌지 않는다. 형식 규칙과 경로는 platform-services PR #165(검수 HEAD `4397b86763a1aa8a523ba7c56dff3e30aad95406`)의 `TermsCatalog`, 설정 클래스, 컨트롤러를 따른다.

배포할 커밋은 병합 뒤 platform-services `dev`의 실제 SHA로 확인한다(병합하면 SHA가 바뀔 수 있다).

| 변수 | 값 형식 | 넣거나 켜면 |
|---|---|---|
| `dev_ai_terms` | `버전\|yyyy-MM-dd\|reagree` 또는 `버전\|yyyy-MM-dd\|notice`. 여러 개는 오래된 순서로 `;`로 잇는다. 예: `1.0\|2026-01-01\|reagree` | 환경변수 `PLATFORM_IDENTITY_DEVAIAUTH_TERMS`. 지난 버전은 지우지 않는다 |
| `dev_ai_privacy_notice_version` | 영문·숫자·`.`·`_`·`-` 1~32자 | 환경변수 `PLATFORM_IDENTITY_DEVAIAUTH_PRIVACYNOTICEVERSION`. 약관과 함께 넣거나 함께 비운다 |
| `dev_ai_disconnect_audience` | 정확히 `devai-identity-disconnect` | 환경변수 `PLATFORM_IDENTITY_DEVAIAUTH_DISCONNECTAUDIENCE`. 경로는 추가되지 않는다 |
| `dev_ai_password_reset` | `{ enabled = true, daily_mail_limit = <1 이상 정수> }` | 환경변수 `PLATFORM_IDENTITY_DEVAIAUTH_PASSWORDRESET_ENABLED`, `_DAILYMAILLIMIT`와 경로 4개 |
| `dev_ai_google.enabled` | `true` | 기존 Google 환경변수와 경로 10개(`google/signup` 계열 6개, `consent/email-code` 계열 4개) |

- 가입(`dev_ai_signup_enabled`)을 켜려면 약관과 고지 버전이 필요하다. Google을 켜려면 여기에 `dev_ai_disconnect_audience`도 필요하다. 빠지면 plan이 실패한다.
- 약관 버전은 웹 화면이 보내는 버전과 같아야 한다. 시행일(한국 시간 0시) 전이면 서버가 가입을 503으로 막는다. 이 둘은 plan이 확인하지 못한다.
- 켤 때 기존 경로의 주소는 바뀌지 않는다. **끌 때는 추가됐던 경로가 삭제되므로 `scripts/dev-terraform`이 멈춘다.** 경로 삭제 없이 바로 끄려면 `api_route_keys`에 기본 18개와 추가됐던 경로를 함께 적고 스위치만 끈다. 경로는 남고 서버가 그 기능을 닫는다.

### 9-3. plan에서 예상되는 변경 (실제 plan은 Owner 승인 자격 증명으로 실행, 현재 NOT_RUN)

| 항목 | 예상 | 비고 |
|---|---|---|
| `aws_apigatewayv2_route` delete | 1 | catch-all 경로 제거 (9-5 예외 대상) |
| `aws_apigatewayv2_route` create | 18 | 정확 경로 18개 |
| `aws_apigatewayv2_route` create (disconnect 켬) | +2 | handoff POST와 OPTIONS (총 20) |
| `aws_lambda_function` update | 1 | `reserved_concurrent_executions` null에서 tfvars 값(DEV 후보 10)으로. 교체(replace) 아님 |
| 그 외 | 0 | 함수·별칭·권한·역할·Secret 껍데기는 변경 없음 (이전 적용과 같다고 가정, UNKNOWN until plan) |

### 9-4. 전환 중 공백

- 같은 apply에서 catch-all 삭제와 정확 경로 생성이 병렬로 일어난다. 짧은 구간 동안 이 루트의 Dev AI 경로 요청은 다음 중 하나가 된다. Tunnel 라우트가 있으면 Gateway로 전달된다. Tunnel 라우트가 없으면 404가 된다. 실제 Gateway 처리는 UNKNOWN(DEV 측정 필요).
- DEV에서만 실행하고 Owner가 apply 시점을 정한다. Open Beta 활성화 전 E2E에서 확인한다.
- 실행 순서(같은 Apply로 묶을 수 없다. Tunnel 라우트는 platform 루트 별도 S3 백엔드 루트라 이 루트 Apply에 들어가지 않는다):
  1. Apply 전 읽기 전용 확인(9-0절): platform 루트 `devai_gateway_origin_host` 값과 Tunnel 라우트 `ANY /api/v1/auth/{proxy+}` 존재 여부를 확인한다. UNKNOWN until checked.
  2. Tunnel 라우트가 있으면 platform 루트에서 제거한다. 별도 Apply이며 Owner 결정이다. Gateway 프록시가 필요한 다른 경로가 없는지 Owner가 먼저 확인한다.
  3. 그다음 이 루트를 Apply한다(9-5 예외 승인 필요).
- 경고: Tunnel 라우트가 남은 상태로 이 루트만 Apply하면 catch-all 삭제 후 목록 밖 dev-ai 요청(인코딩 변형 경로, 목록 밖 메서드·경로, `disconnect_enabled=false`일 때의 handoff, `api_route_keys=[]` 롤백 상태)이 Gateway로 넘어간다. 노출 범위가 이전보다 넓어질 수 있으므로 이 순서를 지킨다.
- 경로 정규화 UNKNOWN: API Gateway HTTP API가 경로 디코딩과 정규화(`%2e`, `//`, `..`, 끝 슬래시, 대문자)를 어느 순서로 하는지 AWS 문서에 근거가 없다. DEV에서 `session%2Flogin`, `%2e`, 끝 슬래시, 대문자, `//`, `..` 경로를 실제로 보내 Lambda 도달 여부를 측정한 뒤 Open Beta 전 판정한다.

### 9-5. 이번 변경에 허용된 삭제 (예외 1건)

- 허용: `aws_apigatewayv2_route.identity["ANY /api/v1/auth/dev-ai/{proxy+}"]`의 delete 1건.
- 나머지 delete·replace는 0이어야 한다. 이 예외는 RPL-450 plan 한 번에만 적용한다.
- `scripts/dev-terraform`의 삭제 차단이 이 항목에서 멈춘다. apply 전 Owner가 예외를 명시 승인해야 한다.

### 9-6. 동시성·처리량·Throttle

- Lambda 예약 동시성: DEV 초기 후보 10 (Owner 결정, tfvars에서 설정, 변수 기본값은 null). Dev AI 인증을 켜면 값을 반드시 적어야 한다. 값의 비교와 변경 순서는 11절에 있다. 실제 응답 시간, 처리량, 비용, 장애 격리를 실측한 뒤 조정한다. 변수 검증은 null 또는 1..50만 허용한다.
- 라우트별 Throttle: API Gateway 스테이지 설정은 platform 루트(`environments/dev/platform/devai-api-domains.tf`의 `aws_apigatewayv2_stage.devai_default`)가 소유한다. 이 루트는 스테이지를 만들지 않는다. platform 루트 소관으로 다음 권고값을 넘긴다(UNKNOWN until measured):

| 경로 | burst/rate 권고 |
|---|---|
| signup, email-verification/request | 1 / 5 |
| email-verification/confirm | 2 / 10 |
| session/login | 3 / 10 |
| session/refresh | 5 / 10 |
| session/logout, google/*, consent/* | 2 / 5 |
| OPTIONS (전체) | 5 / 10 |

- 기본 스테이지 throttle은 전체 API에 적용된다. 현재 platform 루트 기본 스테이지 값은 권고 burst 20 / rate 10이다(권고일 뿐, 실측 전 확정 아님). 변수는 platform 루트 `devai_throttle_burst_limit`·`devai_throttle_rate_limit`이다.
- 경로별 값은 platform 루트의 route settings로 넣어야 하며, 이 권고는 그 루트의 Owner 검토 대상이다.

### 9-7. 검증 (로컬)

- `terraform fmt -check -recursive`, `init -backend=false`, `validate`: 통과.
- `terraform test`(mock provider): 52개 통과, 실패 0. 추가된 검증: 18개 정확 경로, handoff 게이트, OPTIONS 허용, ANY·{proxy+}·달러 기본 라우트·와일드카드 거부, 끝 슬래시·`..` 세그먼트 거부, 동시성 10 전달, 0과 51 거부.
- `aws_lambda_function_url` 리소스가 없다는 점은 HCL 테스트로 표현할 수 없다. 코드 검색으로 부재를 확인한다.
- AWS plan·apply·E2E는 NOT_RUN(자격 증명·Owner Gate).

## 10. 신규 가입 스위치 (RPL-450)

이메일 인증을 마친 계정에는 이용 자격이 자동으로 생긴다. 가입을 연 뒤에는 상시 개방이 원칙이다. 시험이 끝났다는 이유로 닫지 않으며, 아래 비상 닫기는 비상 수단이다. 연 뒤에는 이 루트의 모든 plan에 `dev_ai_signup_enabled=true`를 유지한다. 빠지면 기본값 `false`가 적용돼 가입이 닫힌다.

- 변수: `dev_ai_signup_enabled`(기본 `false`, 가입 닫힘). `null`도 닫힘이다. 앱에는 `PLATFORM_IDENTITY_DEVAIAUTH_SIGNUPENABLED`로 전달한다.
- 앱은 이 값이 없거나 이름이 틀리면 가입을 연다. 그래서 `dev_ai_auth.enabled=true`이면 이 루트가 `true` 또는 `false`를 항상 명시해 보낸다. 이 변경을 처음 apply하면 열려 있던 가입이 닫힌다.
- 닫히는 것: 가입, 가입용 이메일 코드 발송, 새 계정을 만드는 Google 로그인.
- 그대로인 것: 기존 계정의 로그인·갱신·로그아웃, 동의와 연결, 이미 연결된 Google 계정 로그인.
- 이미 보낸 인증 코드는 닫은 뒤에도 유효 시간(`code_ttl_seconds`, 현재 900초) 안에 확인할 수 있고, 그 계정에는 이용 자격이 생길 수 있다.

- 켜기와 끄기 모두 apply 직후 `live` alias가 가리키는 함수 버전의 설정에서 이름 `PLATFORM_IDENTITY_DEVAIAUTH_SIGNUPENABLED`와 값(`true` 또는 `false`)이 정확한지 읽기 전용으로 확인한다. 이 항목 하나만 조회하고 다른 환경변수 값은 출력하거나 기록하지 않는다. 다르거나 없으면 가입이 열린 것으로 보고 아래 비상 닫기를 바로 시작한다.
- 가입 스위치 커밋을 되돌려 apply하거나 `live`를 이 값이 없는 이전 버전으로 옮기면 가입이 다시 열린다. 이 커밋은 되돌리지 않고, 버전을 옮긴 뒤에도 같은 설정 확인을 한다.

켜기 전 확인(plan이 확인하지 못한다):

- `dev_ai_terms`에서 시행 중인 가장 최근 버전이 배포된 웹 화면이 보내는 약관 버전과 같다. 다르면 가입이 모두 거절된다.
- 그 버전의 시행일(한국 시간 0시)이 지났다. 시행 중인 버전이 하나도 없으면 가입이 503이다.
- 배포된 서버가 약관 동의와 Google 가입 확인을 지원하는 버전이다.
- Google을 켜기 전에 연결 해제 기능(`disconnect_enabled`)이 `true`로 적용돼 있다.

시험 순서(켜기와 끄기는 각각 plan → Owner 승인 → apply → 위 설정 확인이다):

1. 시험 전 이용 자격 계정 목록을 승인된 읽기 방법으로 남긴다. 목록은 저장소·Jira·채팅에 쓰지 않는다.
2. 켜기: `dev_ai_signup_enabled=true`. 예상 변경은 함수와 alias 수정 2건, 삭제 0건이다.
3. 시험: 시험 계정으로 가입, 이메일 인증, 로그인을 확인한다.
4. 끄기(닫아야 할 때만): `dev_ai_signup_enabled=false`. 가입 요청이 503 `temporarily_unavailable`이고 기존 계정의 로그인·갱신이 되는지 확인한다. 시작 로그 `dev-ai signup switch applied: signupEnabled=false`도 확인한다.
5. 목록 대조: 끈 직후가 아니라, 끄기 확인 시점부터 `code_ttl_seconds`(현재 900초)가 지난 뒤에 목록을 다시 만들어 1번과 비교한다. 모르는 계정이 있으면 Owner에게 보고한 뒤 이용 자격을 회수한다. 공개할 때 다시 부여할 수 있게 회수한 계정을 비공개 위치에 기록한다(저장소·Jira·채팅에는 쓰지 않는다).

비상 닫기 1순위(새 가입만 막을 때):

1. Owner에게 바로 알리고 비상 apply 승인을 받는다. 승인 기록 번호를 정한다.
2. 마지막으로 적용한 tfvars에서 `dev_ai_signup_enabled=false` 하나만 바꾼다. 이 스위치 하나로 이메일 가입과 Google 신규 가입이 모두 막힌다.
3. plan을 만든다. 예상은 함수와 alias 수정 2건, 추가 0건, 삭제 0건이다. 다르면 적용하지 않는다.
4. Owner가 plan을 확인한 뒤 apply하고 위의 설정 확인을 한다. 가입 요청이 503이고 기존 계정의 로그인·갱신이 되는지 확인한다.
5. 이미 보낸 코드의 유효 시간이 지난 뒤 위 5번 목록 대조를 한다.

- 계속되는 것: 기존 계정의 비밀번호 로그인과 Google 로그인, 갱신·로그아웃, 동의와 연결, 연결 해제, 비밀번호 재설정.
- 다시 열기: 원인을 해결하고 켜기 전 확인을 다시 한 뒤, `dev_ai_signup_enabled=true`로 되돌려 별도 plan과 Owner 승인으로 적용한다.

비상 닫기 2순위(Google 로그인까지 멈춰야 할 때):

가입과 Google 스위치를 함께 끄고 경로는 남긴다. 삭제가 없어 `scripts/dev-terraform`이 멈추지 않는다. 비밀번호 재설정은 계정을 만들지 않으므로 그대로 둔다.

1. Owner에게 바로 알리고 비상 apply 승인을 받는다. 승인 기록 번호를 정한다.
2. 마지막으로 적용한 tfvars를 비공개 위치에 복사해 두고, 아래 세 입력만 한 번에 바꾼다. 약관, 고지 버전, 해제 대상, 재설정, `disconnect_enabled`는 바꾸지 않는다.

```hcl
dev_ai_signup_enabled = false

dev_ai_google = {
  create_secret = true  # 유지한다. false면 Secret 삭제가 plan에 생긴다
  enabled       = false
  client_id     = "<기존 값>"
  # redirect_uri를 직접 넣었다면 그 값도 유지한다
}

api_route_keys = [
  # 기존 api_route_keys를 모두 적는다(따로 넣지 않았다면 variables.tf의 기본 18개). 그 아래에 Google 경로 10개를 더한다.
  "GET /api/v1/auth/dev-ai/google/signup",
  "OPTIONS /api/v1/auth/dev-ai/google/signup",
  "POST /api/v1/auth/dev-ai/google/signup/confirm",
  "OPTIONS /api/v1/auth/dev-ai/google/signup/confirm",
  "POST /api/v1/auth/dev-ai/google/signup/disconnect-access",
  "OPTIONS /api/v1/auth/dev-ai/google/signup/disconnect-access",
  "POST /api/v1/auth/dev-ai/consent/email-code/request",
  "OPTIONS /api/v1/auth/dev-ai/consent/email-code/request",
  "POST /api/v1/auth/dev-ai/consent/email-code/confirm",
  "OPTIONS /api/v1/auth/dev-ai/consent/email-code/confirm",
]
```

3. plan을 만든다. 예상은 함수와 alias 수정 2건, 추가 0건, 삭제 0건이다. 다르면 적용하지 않는다. Google이 원래 꺼져 있었다면 Google 경로 10개를 더하지 않는다(더하면 추가 10건이 생긴다).
4. Owner가 plan을 확인한 뒤 apply하고, 위의 설정 확인을 `PLATFORM_IDENTITY_DEVAIAUTH_SIGNUPENABLED`와 `PLATFORM_IDENTITY_DEVAIAUTH_GOOGLE_ENABLED`에 대해 한다. 둘 다 `false`여야 한다.
5. 가입 요청이 503, Google 시작 경로가 404이고 기존 계정의 비밀번호 로그인·갱신이 되는지 확인한다.
6. 이미 보낸 코드의 유효 시간이 지난 뒤 위 5번 목록 대조를 한다.

- 계속되는 것: 기존 계정의 비밀번호 로그인·갱신·로그아웃, 비밀번호 재설정, 이미 만든 AI 연결.
- 멈추는 것: 새 가입, Google 로그인(이미 연결된 계정의 새 로그인 포함), Google 로그인 이용자의 새 AI 연결. Google로 이미 로그인한 세션의 갱신은 계속된다.
- Google 이용자는 새로 로그인할 수 없어 연결 해제도 시작할 수 없다. 그동안의 해제 요청은 운영자가 기존 회수 절차로 처리한다. 회수하면 Dev AI 이용 자격도 함께 사라진다. 이용자에게 알리고 동의를 받은 뒤 처리하며, 다시 쓰려면 재부여가 필요하다.
- 다시 열기: 원인을 해결하고 켜기 전 확인을 다시 한 뒤, 보관한 tfvars의 세 입력으로 되돌려 별도 plan과 Owner 승인으로 적용한다. 예상은 다시 수정 2건, 추가 0건, 삭제 0건이다.

스위치 값이 적용되지 않을 때의 마지막 수단(경로 삭제):

1. 위 입력에서 `dev_ai_google.enabled=false`를 유지하고, `api_route_keys`에서 계정 생성에 쓰이는 아래 8개를 뺀다. Google이 원래 꺼져 있었다면 `google/signup/confirm` 2개는 없으므로 6개다.
   - `POST`, `OPTIONS` `/api/v1/auth/dev-ai/signup`
   - `POST`, `OPTIONS` `/api/v1/auth/dev-ai/email-verification/request`
   - `GET` `/api/v1/auth/dev-ai/google/start`
   - `GET` `/api/v1/auth/dev-ai/google/callback`
   - `POST`, `OPTIONS` `/api/v1/auth/dev-ai/google/signup/confirm`
2. 이 주소(`aws_apigatewayv2_route.identity["<메서드> <경로>"]`)만 각각 `--allow-delete-address`로 지정하고 `--approval-ref`를 붙인다. 그 외 삭제·교체는 0이어야 한다. Owner가 plan을 확인한 뒤 apply한다.
3. 뺀 경로가 Lambda에 닿지 않는지 확인한다. platform 루트의 Tunnel 라우트가 있으면 9-4절대로 함께 확인한다.
4. 두 스위치 값이 `false`인 것을 설정에서 확인한 뒤에만 별도 plan과 Owner 승인으로 경로를 되돌린다.

실제 plan·apply와 DEV 시험은 NOT_RUN이다. 배포된 Lambda가 이 스위치를 지원하는 버전인지도 켜고 끄기 전에 확인한다(지원하지 않는 버전은 값을 무시한다).

## 11. 로그인 동시 처리 한도 (RPL-450)

이용자가 몰려도 로그인이 되고, 요청이 계속 들어와도 비용과 다른 함수에 주는 영향이 정해진 범위 안에 머물게 한다.
아래 값은 제안이다. Owner가 정하기 전에는 바꾸지 않는다.

### 11-1. 지금 값

| 항목 | 코드 | DEV 실제 값 |
|---|---|---|
| Identity 예약 동시 실행 | 기본값 없음. Dev AI 인증을 켜면 필수 | 10 (2026-12-22 읽기 확인). apply 전에 다시 읽는다 |
| API 입구 제한(api·oauth·mcp 각각) | 초당 10건, 순간 20건 | 코드와 같음. 경로별 제한은 없음 (2026-12-22 읽기 확인) |
| 계정 전체 동시 실행 한도 | 이 저장소에 없음 | 11-3절에 필요한 154 이상임을 확인함 (2026-12-22 읽기 확인) |

### 11-2. 필요한 값 계산

필요한 동시 실행 수 = 초당 요청 × 요청 하나의 처리 시간(초).

- 이메일 코드 요청과 확인은 최소 1.5초가 걸리게 되어 있다(기본값). 메일 발송이 늦으면 더 걸린다.
- 로그인과 가입은 비밀번호 해시 계산 1회가 든다. 1,024MB 함수는 vCPU 1개보다 적게 받는다. 경로별 시간은 따로 재지 않았다(UNKNOWN).
- 최근 7일 DEV 실측(모든 경로 합): 평균 0.14초, 95%가 0.38초 이하, 최대 3.1초. 동시 실행은 최대 1, 거부는 0건이다. 이용자가 거의 없을 때의 값이라 공개 뒤를 대표하지 않는다.
- 그래서 평균이 아니라 코드에 정해진 1.5초로 계산한다. 첫 호출처럼 3초가 걸리는 요청만 계속되면 20으로도 초당 약 6건까지만 받는다.

| 예약 동시 실행 | 1.5초 요청이 계속될 때 받는 수 | 순간 20건이 겹치면 | 비용 상한: 동시 실행이 한 달 내내 가득 찬 경우 | 초당 10건 × 1.5초가 한 달 내내 이어진 경우 |
|---|---|---|---|---|
| 10 (현재) | 초당 약 6건. 입구 제한 10건보다 적다 | 최대 10건 거부 | 약 432달러 | 약 432달러(동시 10에서 막힌다) |
| **20 (제안)** | 초당 약 13건. 입구 제한 10건을 받는다 | 처리 중인 요청이 없으면 모두 받는다 | **약 864달러** | 약 648달러(평균 동시 15) |

계산식: 동시 실행 수 × 1GB × 2,592,000초(30일) × 0.0000166667달러(서울 x86 공식 단가, GB-초당). 20이면 864달러, 15면 648달러, 10이면 432달러다.
예산을 볼 때는 864달러를 쓴다. 요청이 1.5초보다 오래 걸리면 초당 10건 안에서도 동시 20이 찬다. 둘 다 최악의 가정이고 평소 비용이 아니다.
빠진 항목: Lambda 요청 요금, API Gateway 요금, 메일, DB, 로그 비용.

**제안:** 예약 동시 실행 20, api 입구 제한은 지금처럼 초당 10건·순간 20건. 지금 트래픽에는 10으로도 충분하다. 20은 공개 뒤 순간 몰림에 대비한 값이다. 시험 뒤 `Duration`과 `ConcurrentExecutions`를 다시 보고 정한다.
비용을 더 줄이려면 동시 실행 10에 api 입구를 초당 5건·순간 10건으로 낮춘다. 대신 정상 이용자가 더 빨리 거부된다.

### 11-3. 계정 한도와의 합

아래 합은 모든 제안을 적용한 뒤의 값이다. OAuth와 MCP의 값은 oh-my-ai 저장소에서 관리한다. 제안값은 그 저장소의 해당 변경을 병합하고 적용한 뒤에 생긴다.

| 함수 | 현재 | 제안 |
|---|---|---|
| Identity | 10 | 20 |
| OAuth | 설정 없음 | 20 (해당 변경을 병합·적용한 뒤) |
| MCP | 2 | 10 (해당 변경을 병합·적용한 뒤) |
| ecs-wake와 시범 함수(있으면) | 각 2 | 각 2 |
| 제안 합 | | 54 |

- AWS 안내서는 예약하지 않은 몫 100을 남기라고 한다. 그래서 계정 한도가 **154 이상**이어야 한다. 154 이상임을 확인함(2026-12-22 읽기 확인).
- 한도와 다른 예약은 바뀔 수 있다. apply 직전에 다시 읽고, 확인하지 못하면 apply하지 않는다. 읽은 계정 수치는 이 공개 문서에 적지 않는다.
- OAuth는 설정이 생기기 전까지 예약하지 않은 몫을 함께 쓴다. 위 합으로 상한을 말할 수 있는 것은 제안이 모두 적용된 뒤다.

```bash
aws lambda get-account-settings --query 'AccountLimit.[ConcurrentExecutions,UnreservedConcurrentExecutions]' --output text
aws lambda get-function-concurrency --function-name ranikun-platform-dev-identity --query ReservedConcurrentExecutions --output text
```

### 11-4. 이용자에게 생기는 일

- 한도는 로그인, 갱신, 가입, 코드 확인이 함께 쓴다. 한쪽 요청이 몰리면 기존 이용자의 로그인과 갱신도 잠시 거부될 수 있다.
- 입구 제한은 이용자별이 아니라 api 주소 전체에 걸린다. 브라우저의 사전 요청(OPTIONS)도 함께 센다.
- 거부된 요청은 잠시 뒤 다시 시도하면 된다. 화면이 거부를 로그아웃으로 다루지 않는지는 DEV에서 확인한다(NOT_RUN).
- 경로별 제한(9-6절 권고)은 이번에 넣지 않았다. 한 경로가 전체 몫을 쓰는 일이 실제로 보이면 그때 추가한다.

### 11-5. 바꾸는 순서

두 루트는 따로 plan하고 따로 승인받는다.

1. 11-3절 명령으로 현재 값과 계정 한도를 기록한다. OAuth와 MCP의 예약값도 읽는다.
2. 이 루트의 비공개 tfvars에 `lambda_reserved_concurrency = 20`을 넣고 plan한다. 다른 입력이 그대로면 함수 수정 1건, 삭제 0건이 기대값이다. 새 버전 발행이나 alias 수정이 함께 보이면 이유를 확인한다.
3. api 입구 제한은 제안값이 지금과 같으므로 할 일이 없다. 다른 값으로 바꿀 때만 비공개 platform 입력(`DEV_PLATFORM_TFVARS_JSON`)에 `devai_api_throttle`(`burst_limit`과 `rate_limit`을 함께)을 넣는다. 비워 두면 공통 값을 그대로 쓴다. oauth와 mcp의 제한은 바뀌지 않는다.
   - 입력만 바꿔서는 plan이 돌지 않는다. platform plan은 관련 파일이 `dev`에 병합될 때 돈다. 입력을 먼저 바꾸고, 그 뒤 platform 파일이 병합될 때 도는 plan에서 확인한다.
4. apply 뒤 값을 다시 읽고 로그인, 갱신, 가입을 한 번씩 확인한다.

함께 적용될 수 있는 다른 변경:

- identity 루트의 plan에는 새 배포 파일과 가입 스위치 같은 다른 입력이 함께 나온다. 한도만 바꿀 때는 나머지 입력을 현재 값과 같게 둔다.

OAuth 로그 보관 기간 변경이 되풀이되는 이유와 처리 순서:

- 이유: oh-my-ai 배포 스크립트는 7일로 두고, platform 루트의 코드는 14일로 둔다. 한쪽을 적용해도 다른 쪽이 돌면 다시 바뀐다. 그래서 platform plan마다 이 변경이 나온다.
- 한 plan에서 하나만 골라 적용하는 경로는 없다.

1. 승인을 기다리는 platform apply가 있으면 먼저 거부하거나, 그 내용만 따로 승인한다.
2. 이 변경의 PR을 병합한다. platform 파일이 들어 있어 새 plan이 돈다.
3. 새 plan에 로그 보관 기간 변경 1건만 있는지 확인한다. 다른 변경이 있으면 멈추고 이유를 찾는다. 1번에서 이미 적용했고 그 뒤 배포 스크립트가 돌지 않았으면 0건이 기대값이다.
4. 로그 보관 기간을 계속 보류하면 이 plan을 승인하지 않는다.
5. 보관 기간을 한쪽 값으로 통일하는 일은 후속 티켓으로 다룬다. 통일하기 전에는 3~4번이 되풀이된다.

### 11-6. 되돌리기

- Identity: 1번에서 적어 둔 값으로 `lambda_reserved_concurrency`를 되돌리고 plan·apply 한다. `null`로 되돌리지 않는다. Dev AI 인증이 켜져 있으면 plan이 거부한다.
- api 입구: 비공개 platform 입력에서 `devai_api_throttle`을 지우면 공통 값으로 돌아간다. 삭제되는 자원은 없다. 이때도 11-5절처럼 새 plan이 돌아야 반영된다.
- 한도를 줄이려고 0으로 두지 않는다. 0은 로그인을 모두 멈춘다.

### 11-7. 한도에 걸린 것을 아는 방법

새 경보는 여기서 만들지 않는다. `devai-alarms` 루트가 세 함수의 거부 수(`Throttles`)와 세 API의 요청 수를 다룬다([경보 운영 문서](dev-devai-alarms.md)). 코드는 `dev`에 병합됐다. 경보는 그 문서의 순서대로 별도 승인을 받아 적용하고 켠 뒤에 동작한다.

그 루트에 추가할 항목(후속):

- Identity `ConcurrentExecutions` 최댓값이 한도의 80%(20이면 16)에 닿으면 알리는 경보 1개. 거부가 시작되기 전에 안다.
- api 입구의 `4xx` 경보 1개. 입구 제한에 걸린 요청은 함수까지 가지 않아 `Throttles`에 나오지 않는다. 429만 따로 세는 지표는 공식 목록에 없다.
- api 입구를 초당 5건 이하로 낮추면 요청 수 경보 기준(5분 1,500건)도 함께 낮춘다. 그대로 두면 울리지 않을 수 있다.

근거: [Lambda 동시 실행](https://docs.aws.amazon.com/lambda/latest/dg/configuration-concurrency.html), [Lambda 한도](https://docs.aws.amazon.com/lambda/latest/dg/gettingstarted-limits.html), [HTTP API 제한](https://docs.aws.amazon.com/apigateway/latest/developerguide/http-api-throttling.html), [Lambda 요금](https://aws.amazon.com/lambda/pricing/)
