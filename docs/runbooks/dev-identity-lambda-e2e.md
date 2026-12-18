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
| `account_status_clock_skew_seconds` | Owner 결정. 앱에 기본값이 없어 미설정이면 시작 실패 |
| `api_id`, 스테이지 자동 배포 여부 | 기존 HTTP API 확인 필요 (UNKNOWN) |
| `permissions_boundary_arn` | 신규 상한 정책은 운영 세션이 만든다(DEC-085). 이 루트는 만들지 않는다 |
| `ses_identity_arn`, `ses_from_address` | 앱에 SES 발송 호출부가 있다(`SesVerificationCodeSender`, `sender=ses`일 때만 연결, SESv2 `SendEmail`). `sender=dev`(DEV 메모리 메일함)이면 비워 둔다. 발신 주소·신원은 DEV에서 검증된 값만 쓴다 |
| `dev_ai_auth` | Dev AI 설정 묶음. 기본 꺼짐. 켜려면 issuer, audience, 허용 Origin, sender, 시간·횟수 값, 동의 클라이언트가 Owner 값으로 필요하다. 코드·기본값에 추측 값은 없다 |
| `frontend_origins` | 실제 값 UNKNOWN. CORS는 API 소유자와 앱 설정 단계에서 적용 |
| Dev AI 서명 키·이메일 HMAC 키 값 | Owner가 Secret에 직접 주입. 코드·state·로그에 남기지 않는다 |
| 이메일 HMAC 키 | 이 루트가 Secret 껍데기 `ranikun/dev/identity/devai-email-hmac-key`를 만든다(이름은 Writer 제안, Owner 확정 전). 값은 Owner가 out-of-band로 주입하며 서명 키와 값이 달라야 한다 |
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

**2. tfvars는 비공개 `terraform.tfvars`(루트 밖)나 `TF_VAR_*`로 준비한다. 값은 이 문서에 쓰지 않는다.** 항목 이름만 나열한다.

- 필수 또는 기능 스위치: `identity_lambda_enabled`, `lambda_filename`, `lambda_source_code_hash`, `api_id`, `permissions_boundary_arn`
- 테이블·저장소 이름: `identity_table_name`, `create_identity_table`, `account_status_table_name`, `handoff_table_name`
- 실행 설정: `lambda_memory_mb`, `lambda_timeout_seconds`, `lambda_reserved_concurrency`, `account_status_clock_skew_seconds`, `log_retention_days`
- 연동: `api_route_keys`, `frontend_origins`, `ses_identity_arn`, `ses_from_address`, `dev_ai_auth`, `disconnect_enabled`, `create_upstash_secret`, `extra_environment`, `tags`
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

**4. 허용 목록 검사(사람이 확인한다).** 스크립트 출력의 `Resource actions:`와 `Destructive changes (delete or replace): 0`을 확인한다. 추가로 아래 목록 밖 리소스 타입이 없어야 한다. 값을 출력하지 않도록 타입과 action만 본다.

```bash
terraform -chdir=environments/dev/identity-lambda show -json <plan 경로> \
  | jq -r '.resource_changes[] | select(.change.actions != ["no-op"] and .change.actions != ["read"]) | "\(.type) \(.change.actions | join(","))"' | sort | uniq -c
```

- 허용 타입(이 루트만): `aws_secretsmanager_secret`, `aws_cloudwatch_log_group`, `aws_dynamodb_table`, `aws_iam_role`, `aws_iam_role_policy`, `aws_lambda_function`, `aws_lambda_alias`, `aws_apigatewayv2_integration`, `aws_apigatewayv2_route`, `aws_lambda_permission`. 기타 타입이 있으면 중단한다.
- 허용 action: `create`, `update`. `delete`·`replace`(`delete,create`)는 0이어야 한다. 있으면 apply하지 않고 Owner에게 보고한다.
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
- API 경로만 끄려면 `api_route_keys=[]`.

## 7. Gateway Redis 확인 (읽기 전용, 실제 접속 안 함)

- 설정상 존재: Gateway는 `PLATFORM_GATEWAY_REDIS_HOST/PORT/KEY_PREFIX/TLS_ENABLED`를 사용한다(platform-services `gateway-app` application.yml). DEV dual-auth 옵트인은 이 키가 있어야 통과한다(`environments/dev/platform/services.tf`).
- DEV Valkey는 `enable_valkey` 기본 false로 꺼져 있다(`environments/dev/shared`). 관리형 Valkey는 TLS 필수이며 Core Identity 클라이언트의 TLS 지원이 검증되지 않아 켜지 않는 것으로 문서화되어 있다.
- Upstash: Dev AI 인증 코드(platform-services `feat/RPL-446-devai-auth-api` a7ca0e6)의 .java·yml·properties 어디에도 Upstash 참조가 없다(대소문자 무시 검색, 문서 2곳만 언급). 그래서 Secret 껍데기(`ranikun/dev/identity/upstash`)는 `create_upstash_secret` 기본 false로 만들지 않는다. 이후 계약이 필요로 할 때만 켠다.
- 실제 연결 가능 여부: UNKNOWN (접속 시도하지 않음).

## 8. RPL-536 POC 잔여 리소스

이 저장소 코드에서 RPL-536 또는 POC 리소스는 찾지 못했다. 삭제 후보 없음. 계정 쪽 잔여 리소스는 실제 계정 조회가 필요하다(UNKNOWN). 삭제는 하지 않았다.

## 6. 통합 브랜치와 API 연결 (main 기준)

- 이 루트의 `api_id`는 main의 `environments/dev/platform/devai-api-domains.tf`가 만드는 API `<name_prefix>-devai-api-domains`(api 호스트용)를 가리켜야 한다. OAuth용 `<name_prefix>-devai-oauth-domains`가 아니다.
- 그 API에는 Gateway 프록시 경로 `ANY /api/v1/auth/{proxy+}`가 이미 있을 수 있다(`devai_gateway_origin_host`를 준 경우). 이 루트의 `ANY /api/v1/auth/dev-ai/{proxy+}`가 더 구체적이므로 API Gateway 경로 매칭에서 우선할 것으로 본다. DEV 실측 전까지 UNKNOWN: dev-ai 경로 요청이 이 Lambda로 가고, 그 밖의 `/api/v1/auth/` 요청은 Gateway로 계속 가는지 확인한다.
