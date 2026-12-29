# DEV 문서 허브 적용과 백업 복원 절차 (RPL-633)

상태: **절차 문서. 실제 실행 상태는 아래와 같다.**
- 실행됨: 문서 허브 함수(버전 1)와 표가 DEV에 만들어져 있다. 2026-12-29 04:42Z에 SnapStart, 로그인 확인 권한, 읽기 경보를 적용했다(§6-1 적용 기록). 적용 뒤 재조회에서 `web`·`mcp` 별칭은 버전 1, 동시 실행 0, 공개 URL과 호출 허용 정책은 없었다. 이용자 영향 없음. 이후 `web`·`mcp` 별칭은 버전 2로 옮겨졌다(2026-12-29 조회).
- 실행 안 됨: 공개 경로 열기. Owner의 별도 승인이 필요하다.
- 동시 실행: 10 적용(2026-12-29 08:20Z, 재조회 확인).
- 확인 안 됨: 실제 백업 복원 시험을 했는지는 저장소 기록으로 확인되지 않는다.
- 나머지 AWS 적용(apply), 백업 복원, 표 전환, 옛 표 삭제, 서비스 열기는 모두 Owner의 별도 승인 뒤에만 한다. 모든 스위치는 기본 꺼짐이다(단, 위 적용분은 제외).

## 0. 목적과 원칙

- 목적: 문서 허브 표를 백업에서 새 이름으로 복원했을 때, 지운 문서와 탈퇴 계정 자료를 **다시 지운 뒤에만** 서비스에 연결한다.
- 원칙 1: 재삭제가 실패하거나 일부만 끝나면 **연결하지 않는다.** 서비스는 닫힌 상태로 둔다.
- 원칙 2: 도구 확인이 통과해도 "열어도 된다"는 뜻이 아니다. 사람 확인 5개(§5 R6)가 있어야 연다.
- 원칙 3: 복원 역할은 **트래픽을 닫은 동안에만** 켜고, 재삭제가 끝나면 끈다.
- 범위 밖: 실제 Plan·Apply 결과, GitHub 환경 설정, 배포 역할 설정, 운영(PROD) 데이터.

## 1. 용어

| 용어 | 뜻 |
|---|---|
| 운영 표 | `dev-platform-document-hub`. Terraform이 관리한다. 삭제 방지, `prevent_destroy`, PITR(기본 35일), TTL 켜짐(`environments/dev/document-hub/main.tf`). |
| 옛 표 | 복원 전의 운영 표. 복원 뒤 R11에서 지우는 대상이다(제안 기한, Owner 결정 전). |
| 복원 표 | PITR 복원으로 만든 새 표. Terraform 밖에 있다. 이름 형식은 `dev-platform-document-hub-restored-<구분자>`이고, 구분자는 소문자·숫자·하이픈 1~40자다. 두 루트(`platform`, `release-boundaries`)가 같은 형식을 검사한다. 도구는 이름 형식을 검사하지 않으므로 이 형식은 Terraform 쪽 추가 제한이다. |
| 상태 표 | `dev-platform-account-status`. 계정 상태를 담는다. |
| 재삭제 도구 | `dev_ai_account_restore_redelete.py`(platform-services). 기본은 점검만 하고, `--execute`일 때만 지운다. 병합 상태는 이 변경에서 확인하지 못했다. |
| 삭제 역할 | `dev-platform-document-hub-erasure`. 계정 탈퇴 삭제 도구용(기존 변경, 이번에 건드리지 않음). |
| 복원 역할 | `dev-platform-document-hub-restore`. 이번 변경. 재삭제 도구가 쓰는 작업만 허용한다. |
| 별칭 | 함수 버전을 가리키는 이름. 허브는 `web`(브라우저 경로)과 `mcp`(AI 연결). Identity는 `live`(로그인 API)와 `document-hub`(허브 계정 확인). |

## 2. 적용 순서 (기본 꺼짐에서 열기까지)

**웹 경로 적용 전 선행 조건 (아래 전부. 하나라도 확인하지 못하면 병합하지 않는다)**

계약 원문: `harness-foundation-docs`의 `docs/contracts/backend-service-foundation/document-hub-contract.md` §12.2 (dev 기준, 9개 MUST).

1. 이 계약의 발효 승인(DH-1). 현재 미정(계약 §13 DH-1, 방향 승인은 발효가 아님).
2. 쓰기 거래 구현과 실제 엔진에서의 동시 저장·중복·삭제 경쟁 시험.
3. 실제 계정 확인과 호출 제한.
4. 계정 삭제 절차와 도구가 문서 허브 항목을 모두 다룸.
5. 인증 계약 개정과 새 권한 승인(AI 도구를 켤 때). §17.3의 MCP 리소스 Lambda 권한 행 개정을 포함한다.
6. 개인정보 안내와 이용 안내 개정.
7. DEV에서 웹과 AI 경로의 전체 시험과 독립 검수.
8. 웹 공개 Owner 승인. 2026-12-29 Owner가 1–7, 9번을 충족하면 웹을 일반 로그인 이용자에게 공개하는 것을 조건부 승인했다(DH-18, DEC-228). AI 도구(MCP) 공개, AWS 적용, 계약 발효(DH-1)의 승인은 별도다.
9. 탈퇴 문서 삭제 기한의 매일 확인과 실패 알림 경로(§10.2)가 준비돼야 한다. 자동 삭제가 켜져 있거나 자동 삭제 전에 공개하려면 임시 삭제 담당자, 실행 권한, 기한 준수 방법이 먼저 확정돼야 한다. 자동 삭제가 켜져 있으면 시험 자료로 실제 삭제와 0건 확인을 마친 뒤에야 충족으로 본다. 탈퇴 계정이 0개라는 것은 충족 근거가 아니다. 확정 전까지 충족으로 보지 않는다.
   - 현재 상태: 확인·알림은 적용됨(2026-12-29), 자동 삭제 또는 임시 절차는 미충족.

추가 선행 조건:

- 웹 alias `web`이 버전 2를 가리키고, 적용 직전 `get-function-configuration --qualifier web`으로 재조회해 버전 2인지 확인한다.
- 로그인 서버(identity) 예약 동시 실행 20 적용 확인(Product 배포 뒤 Owner 값).
- 허브 동시 실행 한도 10: 적용됨(2026-12-29 08:20Z, 재조회 확인).
- 탈퇴 문서 점검(withdrawal-check) 배포: 적용됨(2026-12-29), 첫 자동 실행 확인 전.
- 비공개 입력으로 로컬 계획이 만들어지는지 확인: 이 PR의 HEAD에서 `scripts/dev-terraform plan platform`을 삭제 허용 옵션 없이 실행해 추가 35·변경 0·삭제 0인지 본다. 이 계획은 적용하지 않는다. 다른 변경이 보이면 비공개 입력이 CI와 다르거나 실제 상태가 달라진 것이므로 병합하지 않는다. 삭제 35건 계획은 웹 경로를 연 뒤에만 만들 수 있다(아래 "웹만 닫기" 5번).
- `dev-pinned.tfvars`의 `document_hub_web_routes_enabled = true` 병합은 dev 적용 대상이다(`dev-terraform-apply.yml`, 승인 게이트 `dev-infra-apply`). 병합 = 웹 열기이므로 위 조건을 모두 확인한 뒤에만 병합한다.

**웹만 닫기 (스위치 끄기 병합만으로는 닫히지 않는다)**

- CI 계획(`dev-platform-plan.yml`, `allow_destroy: 'false'`)은 삭제 35건을 막는다. 스위치 끄기 병합은 계획 단계에서 멈춘다.
- 기존 허용 경로: `scripts/dev-terraform plan platform --allow-delete-address <주소> ... --approval-ref <Jira 키>`. 허용 주소는 정확히 35개를 적고(와일드카드 금지), Owner 별도 승인 뒤 같은 계획 파일을 검토 SHA로 적용한다.
- 35개 주소: `aws_apigatewayv2_integration.document_hub[0]` 1개, `aws_apigatewayv2_route.document_hub["<키>"]` 17개, `aws_lambda_permission.document_hub["<키>"]` 17개.
- 키 17개(`document-hub-routes.tf`의 route 키와 대조): GetCategories, PostCategories, OptionsCategories, PatchCategory, DeleteCategory, OptionsCategory, GetDocuments, PostDocuments, OptionsDocuments, GetDocument, PatchDocument, DeleteDocument, OptionsDocument, GetDownload, OptionsDownload, GetUsage, OptionsUsage.
- 명령 형태: 주소마다 `--allow-delete-address`를 반복하고 작은따옴표로 감싼다. `--approval-ref`는 한 번만 쓴다. 예: `scripts/dev-terraform plan platform --allow-delete-address 'aws_apigatewayv2_integration.document_hub[0]' --allow-delete-address 'aws_apigatewayv2_route.document_hub["GetCategories"]' ... --approval-ref <Jira 키>`
- 삭제 없이 웹만 막는 기존 구성은 없다(확인: `devai-api-domains.tf`·`document-hub-routes.tf`에 route 단위 throttling 없음). 추천 1개: 급하면 허브 한도 0(아래), 웹 경로를 계속 닫아 둘 것이면 위 정확 주소 절차를 Owner 승인으로 실행. 구현은 이번 작업 범위 밖.
- 이 절차를 정하고 비공개 입력으로 로컬 계획이 만들어지는지 확인하기 전에는 웹을 열지 않는다.
- 웹만 닫는 순서(Owner 승인 뒤):
  1. 스위치를 `false`로 바꾼 PR을 dev에 먼저 병합한다. CI 계획은 삭제 35건에서 멈추는 것이 정상이다.
  2. 그 dev 커밋에서 로컬 계획을 만든다(위 명령 형태).
  3. 적용이 끝날 때까지 platform의 다른 변경도 CI에서 막힌다. 적용 전에 platform의 다른 변경을 섞지 않는다.
  4. 비공개 입력: 로컬 계획에 CI의 `DEV_PLATFORM_TFVARS_JSON`과 같은 값이 필요하다. GitHub secret은 다시 읽을 수 없으므로, 보관된 원본이 있는지 공개 전에 확인한다. 현재 UNKNOWN.
  5. 계획이 삭제 35·추가 0·변경 0이 아니면 적용하지 않는다.

**긴급 차단 (웹·MCP를 빨리 막아야 할 때)**

| 차단 범위 | 방법 | 영향 | 뒤처리 |
|---|---|---|---|
| 허브 전체 (웹·MCP 함께) | `document-hub` `reserved_concurrency=0` | 웹과 MCP 호출이 함께 막힌다 | Terraform 입력이므로 0으로 바꾸는 plan·apply가 필요하다. 콘솔·CLI로 먼저 0을 적용했다면 Terraform 값도 0으로 맞춘다. 맞추지 않으면 다음 apply가 한도를 되돌린다 |
| 웹만 | 위 "웹만 닫기"의 정확 주소 35개 삭제 절차(Owner 승인) | 웹 route 17개와 호출 권한 17개 삭제 | 계획 확인 전에는 실행하지 않는다. 급하면 위 전체 차단을 쓴다 |

- 긴급 0 설정의 실행자와 승인 방법은 공개 전에 정한다(미정, Owner 결정 필요).

| 단계 | 할 일 (스위치·값) | 실행 주체 | 확인할 것 | 멈출 조건 |
|---|---|---|---|---|
| 0 | 모든 루트를 **기본값으로** Plan | 운영자(Plan만) | 변경 0건 | 변경이 1건이라도 나오면 중단 |
| 1 | `release-boundaries` 관리자 로컬 apply: `document_hub_boundary_enabled`, `document_hub_mcp_boundary_enabled`, `document_hub_erasure_boundary_enabled`, `document_hub_restore_boundary_enabled` + `document_hub_restore_table_name`. 경계는 상한일 뿐이라 권한을 주지 않는다. 복원 역할은 여기서 켜지 않는다(R4) | 관리자 (Owner Gate, CI 적용 없음) | 출력 ARN 4개를 기록. 복원 표 이름이 형식에 맞는지 | 이름 누락·형식 위반(Plan 실패), 기존 경계 삭제 시도 |
| 2 | `identity-lambda`: `document_hub_account_check_enabled=true` (`dev_ai_auth.enabled=true` 필요). **§3 참고** | 관리자, Owner 실계정 시험 완료 뒤에만 | apply 뒤 §3의 확인 목록 전부(`live`는 옮기지 않는다) | §3 확인 중 하나라도 실패 → §7 |
| 3 | `document-hub`: `document_hub_enabled=true` → `document_hub_function_enabled=true`, `reserved_concurrency=0`, 검수된 빌드 값(`lambda_s3_*`, `lambda_source_code_hash`, `lambda_handler`), Owner 값(`max_*_request_units`), `identity_invoke_enabled=true` | 관리자 | 함수 동시 실행 0(트래픽 없음), 표 삭제 방지 켜짐 | 빌드 값·`reserved_concurrency` 누락(Plan 실패). 표 스위치를 끄면 Plan 실패가 정상이다 |
| 4 | DEV 시험 계정으로 재삭제 도구 1회 통과 (삭제 역할을 쓰기 전 필수) | 운영자 + Owner 확인 | 도구 결과 `tool_checks: PASSED`, 시험 계정 행 0건 | 실패하면 삭제 역할 스위치를 켜지 않는다 |
| 5 | `platform`: `mcp_resource_permissions_boundary_arn`(먼저) → `mcp_document_hub_invoke_enabled`. `document_hub_erasure_role_enabled` + 신뢰 역할·경계 ARN | 관리자 | MCP 경계가 역할에 붙었는지 | MCP 경계 없이 호출 스위치를 켜면 전용 상한 주소를 계정 번호로 만든다. 상한이 AWS에 없어도 계획은 성공하고 적용이 실패한다. 켜기 전에 상한이 있는지 직접 확인한다. |
| 6 | `document-hub` `reserved_concurrency`를 1 이상으로(Owner 값, 선행 조건의 한도 10). Terraform 입력이라 plan·apply로 적용한다. 웹 경로는 아직 끔 | 관리자 | 함수 동시 실행 상한 값, 내부 호출만 가능 | 값 0 이하·50 초과(검증 실패) |
| 7 | `platform`: `document_hub_web_routes_enabled=true` (**마지막 단계, §2 선행 조건 9개 전부와 공개 승인 뒤**. pinned tfvars 병합 = plan·apply 대상). 켜기 전 필수: `document-hub`의 `PLATFORM_DOCUMENT_HUB_CORS_ALLOWED_ORIGINS`가 정확히 `https://devai.ranikunlabs.com`이어야 한다. 함수를 켜 둔 상태에서는 Plan이 이 값을 검사해 거부한다. 켜기 전 확인(읽기 한 번, 이 값만 출력): `aws lambda get-function-configuration --function-name <dev 허브 함수> --qualifier web --query "Environment.Variables.PLATFORM_DOCUMENT_HUB_CORS_ALLOWED_ORIGINS" --output text`. 결과가 허용 주소 한 개와 정확히 같아야 한다. 다른 환경 값은 출력하지 않는다 | 관리자 + Owner 공개 승인 | 켠 뒤 확인: 웹 경로 11개와 OPTIONS 6개의 응답, 로그인 토큰 검사. 허용 주소로 OPTIONS를 보내면 `Access-Control-Allow-Origin`이 정확히 그 주소이고 `Vary: Origin`이 있어야 한다: `curl -i -X OPTIONS -H "Origin: https://devai.ranikunlabs.com" -H "Access-Control-Request-Method: GET" https://<웹 도메인>/<경로>`. 다른 주소(예: `https://example.com`)로 같은 요청을 보내면 응답 코드와 헤더를 확인한다. 공개 전 예상: 헤더 없음과 거부(403). 이 예상은 platform-services 코드(DocumentHubCorsConfigurer, Spring CORS)를 읽은 결과이고, DEV에서 실제 응답은 아직 확인하지 못했다(UNKNOWN) | 응답이 예상과 다르면 §2 긴급 차단(한도 0)을 먼저 하고, 웹 닫기는 정확 주소 35개 Owner 승인 절차로 한다. 스위치 끄기 병합만으로는 닫히지 않는다 |

복원 절차(서비스를 닫고 새 표를 다시 지운 뒤 연결하고, 옛 표를 지우는 것까지)는 §5에 따로 적었다. 복원 역할은 §2의 어느 단계에서도 켜지 않는다.

## 3. Identity 계정 확인을 켜는 단계 (§2의 2단계)

- 바뀌는 것: Identity 환경 변수 `PLATFORM_IDENTITY_DOCUMENTHUBACCOUNTCHECK_ENABLED=true`가 들어간다(`environments/dev/identity-lambda/main.tf:134`). 그러면 새 버전이 게시된다.
- Identity의 `live` 별칭은 `ignore_changes = [function_version]`이라서 **apply는 `live`를 옮기지 않는다.** apply는 새 버전만 게시하고, `live`는 12.8절 3번 순서(RevisionId 기록, CodeSha256 확인, `update-alias` 1회)로 따로 옮긴다. 이 단계에서는 옮기지 않는다. 코드 필드(빌드 위치·해시)도 Terraform이 관리하지 않는다(`ignore_changes`).
- 따라서 apply 전에 Plan에서 **함수 설정 수정 1건과 `document-hub` 별칭 추가 1건뿐이고, 코드와 `live` 변경이 없는지** 확인하고, apply 전의 `live` 버전과 RevisionId를 기록해 둔다.
- Owner 실계정 시험이 끝난 뒤에만 apply한다. 이 적용은 `document-hub` 별칭을 새 버전으로 처음 만들므로 `live`는 옮기지 않는다(12.8절 4번). apply 뒤 아래를 모두 확인한다. 로그인 항목은 `live`가 그대로인지 보는 확인이다.
- apply가 중간에 실패하면: 새 계획에서 로그인 서버 함수(`ranikun-platform-dev-identity`)의 `document-hub` 별칭이 가리킬 `function_version`을 확인한다. 이 값은 허브 함수(`dev-platform-document-hub`)의 버전이 아니다. 적용 전 최신 게시 번호와 같으면 다시 적용하지 않고, 상태를 보고한다.

| 확인 항목 | 기대 결과 | 실패 시 |
|---|---|---|
| Plan 변경 범위 | 환경 변수 수정과 `document-hub` 별칭 추가 1건. 빌드 위치·해시와 `live` 변경 없음 | apply 중단 |
| 가입 | 정상 완료 | §7 |
| 로그인(이메일) | 정상 로그인 | §7 |
| Google 로그인 | 정상 로그인 | §7 |
| 비밀번호 재설정 | 메일 발송·재설정 완료 | §7 |
| refresh | 정상 갱신 | §7 |
| MCP 연결 | 연결 성공 | §7 |
| 연결 해제 | 정상 해제 | §7 |
| 핸드오프 | 정상 전달 | §7 |
| 스냅샷 | 정상 조회 | §7 |
| OAuth 동의 | 정상 동의·거부 | §7 |
| 접근 차단(탈퇴·차단 계정) | 로그인·refresh·MCP 호출 모두 거부 | 즉시 §7 |
| `document-hub` 별칭 | 허브 계정 확인 호출이 같은 버전으로 응답 | §7 |

- Identity 동시 실행 상한(`lambda_reserved_concurrency`)은 로그인과 허브 호출이 나눠 쓴다. 허브 호출이 늘면 로그인이 밀릴 수 있으니 Owner가 상한을 정한다(§8).

## 4. 재삭제 도구가 쓰는 작업 (코드 대조표)

도구 위치는 `dev_ai_account_restore_redelete.py`와 그것이 import하는 `dev_ai_account_erasure.py`다. 파일:행은 이 변경 시점의 `ps-hub-audit` 작업 폴더 기준이다. 복원 역할 정책의 Sid와 맞춘다.

| DynamoDB 작업 | 대상 | 도구 위치 (파일:행) | 복원 역할 정책 Sid |
|---|---|---|---|
| DescribeTable | 운영 표 | `erasure:125`(연결 시 확인, `erasure:181`에서 호출), `restore:74`(trust 확인) | LiveDocumentHubDescribe |
| DescribeTable | 복원 표 | `restore:74`(trust, 80-106행) | RestoredDocumentHubDescribe |
| DescribeTimeToLive | 운영 표 | `restore:87` | LiveDocumentHubDescribe |
| DescribeTimeToLive | 복원 표 | `restore:105` | RestoredDocumentHubDescribe |
| DescribeContinuousBackups | 복원 표 | `restore:103` | RestoredDocumentHubDescribe |
| Scan (강한 일관 읽기, 속성 5개: pk, sk, type, schemaVersion, status) | 운영 표 | `read_marks` 함수(속성 4개), `closed_outside_ledger` 함수(속성 pk·sk·status, 운영 표) | LiveDocumentHubScanMarks |
| Scan (속성 6개: pk, sk, type, version, contentVersion, status) | 복원 표 | `digest` 함수(실행 전후, 속성 5개), `closed_outside_ledger` 함수(속성 pk·sk·status, 복원 표) | RestoredDocumentHubScanDigest |
| Query (속성 11개: 기존 10개와 version, Select는 SPECIFIC_ATTRIBUTES 조건) | 복원 표 | `read_document_hub` 함수(ACCT#·RL#, 속성 pk·sk·type·schemaVersion·status), `delete_hub_row` 함수(재확인), `recount` 함수(속성 10개) | RestoredDocumentHubQueryAccountRows |
| GetItem (속성 6개: pk, sk, status, sizeBytes, categoryId, version) | 복원 표 | `get()` 함수(USAGE, DOC#, BODY#, DEL# 읽기. CAT#는 읽지 않는다). 함수 이름으로 적어 줄 번호 변화에 흔들리지 않게 했다 | RestoredDocumentHubGetAccountRow (`dynamodb:Attributes` 6개, 기본 키 pk·sk 포함) |
| GetItem | 상태 표 | `read_status` 함수 | AccountStatusReadAndCheck |
| ConditionCheckItem | 상태 표 | `status_guard` 함수(조건 확인만) | AccountStatusReadAndCheck |
| ConditionCheckItem (사용량·문서 없음 확인, 표시만 남기는 거래) | 복원 표 | `mark_only_items` 함수 | RestoredDocumentHubConditionCheckAccountRows (ACCT#*) |
| PutItem (지움 표시 DEL#) | 복원 표 | `mark_put` 함수, 거래 `commit` 함수 | RestoredDocumentHubWriteAccountRows |
| UpdateItem (사용량·분류 개수, 닫힘 표시) | 복원 표 | `redelete_items`·`settle` 함수, `close_document_hub` 함수 | RestoredDocumentHubWriteAccountRows |
| DeleteItem (DOC#·BODY#, 행 삭제. account_gone 경로에서는 USAGE와 RL# 행도 포함) | 복원 표 | `redelete_items` 함수, `delete_hub_row` 함수 | RestoredDocumentHubDeleteAccountRows |
| GetParameter ×5 (`/dev/platform/devai-grant/` 아래 aws-account-id, region, identity-table, account-status-table, handoff-table) | 설정 | `erasure:165` | ToolConnectSsmParamRead (정확한 ARN 5개, 조회만) |

- 거래(`transact_write_items`, `restore:242`(commit)·`erasure:602`)는 별도 IAM 작업이 아니다. 거래 안의 쓰기는 PutItem·UpdateItem·DeleteItem·ConditionCheckItem 개별 작업으로 판정되므로, 역할에 거래 작업 이름을 넣지 않았다. 거래 안의 ConditionCheck(`restore:288-290`, `erasure:575`)는 ConditionCheckItem으로 판정하며 위 표에 넣었다.
- 대조 방법: 도구가 부르는 DynamoDB·SSM 작업을 코드에서 다시 뽑아 이 표와 맞췄다. 역할 정책과 권한 상한(boundary)은 같은 Sid 목록을 쓰며, 두 시험의 기대 정책이 같은 목록이다.
- 이 역할에 **없는** 호출: STS GetCallerIdentity(`connect` 함수, 권한이 필요 없다), 운영 표 쓰기, 표 생성·삭제·복원, IAM, Lambda. identity·handoff·oauth 표는 복원 실행 경로에서 호출하지 않는다.
- 한계: 복원 표 GetItem은 도구의 `get()`이 고정 속성 6개(pk, sk, status, sizeBytes, categoryId, version)를 요청하므로 그 6개로 좁혔다. 상태 표 GetItem(`read_status` 함수)은 투영이 없어 상태 행 전체를 읽는다. 이 행에는 판단에 쓰지 않는 속성도 있으므로, 도구에 투영을 넣는 변경은 platform-services 도구 변경으로 요청한다(이 저장소 범위 밖). 결과물은 출력하지 않는다.

## 5. 복원 절차 (서비스를 닫은 상태에서 시작)

| 단계 | 할 일 | 실행 주체 | 확인할 것 | 멈출 조건 |
|---|---|---|---|---|
| R0 | **서비스 닫기**: `document-hub` `reserved_concurrency=0`(Terraform 입력 변경 plan·apply, 긴급이면 §2 긴급 차단 표), `platform` 웹 경로 끄기, MCP 호출 끄기 | 관리자 + Owner 승인 | 웹 요청이 거부된다(throttle), MCP 호출이 거부된다 | 닫힘을 확인하지 못하면 중단 (사람 확인 `TRAFFIC_CLOSED`) |
| R1 | **운영 표 TTL 끄기**(재삭제 도구의 trust 조건은 옛 표 TTL `DISABLED`). Terraform 관리 중인 값이라 방법은 Owner 결정 전이다(§8) | Owner 결정 후 관리자 | TTL 상태 `DISABLED` | 방법이 정해지지 않으면 중단 |
| R2 | **새 이름으로 PITR 복원**(관리자 작업, 콘솔 또는 `restore-table-to-point-in-time`). 대상 이름은 `dev-platform-document-hub-restored-<구분자>` 형식이며 `document_hub_restore_table_name`과 같아야 한다 | 관리자 | 상태 `ACTIVE`, 원본 ARN이 운영 표 ARN, 복원 중 아님, 복원 시점이 PITR 백업 한도 35일 이내 | 복원 실패. 시점이 35일을 넘음. **Identity도 함께 복원했으면 중단**(도구는 허브 표만 복원하는 갈래 A만 지원한다) |
| R3 | **복원 표 보호 설정**: PITR 켜기, TTL 켜기(속성 `ttl`), 삭제 방지 켜기. Terraform 밖에서 한다 | 관리자 | `DescribeContinuousBackups`에서 PITR 켜짐, `DescribeTimeToLive`에서 `ENABLED` | 도구가 `RESTORED_PITR_OR_TTL_OFF`로 거부하면 중단 |
| R4 | **복원 역할 켜기**: `platform`에서 `document_hub_restore_role_enabled=true`, 신뢰 역할 ARN, 경계 ARN, 복원 표 이름. **트래픽이 닫힌 상태(R0 뒤)에서만** | 관리자 | 역할 ARN 출력, 경계가 붙었는지, 정책 Sid가 §4와 같은지 | 신뢰 역할·경계·이름 누락(Plan 실패). 트래픽이 아직 열려 있으면 중단 |
| R5 | **점검(dry-run)**: 복원 역할을 맡고 `--execute` 없이 실행 | 운영자 | 출력의 `accounts`(탈퇴 계정 수), `marks`(지움 표시 수), `confirm` 문구, `tool_checks`, `human_checks` 5개 | 예상 건수와 다르면 중단. `LEDGER_ENTRY_NEEDS_REVIEW`·`LEDGER_STATUS_MISMATCH`면 중단 |
| R6 | **사람 확인 5개** 기록: `TRAFFIC_CLOSED`, `IDENTITY_RECONCILED`, `BACKUP_RETENTION_35_DAYS`, `OLD_TABLE_INTACT`, `DH13_CONDITIONS` | Owner 또는 지정된 운영자 | 5개 모두 근거와 함께 기록 | 하나라도 빠지면 중단 |
| R7 | **재삭제 실행**: `--execute --confirm "REDELETE <티켓> <계정 수> <표시 수>" --run-ledger <이번 실행 전용 새 대장 경로> --account-ledger <계정 대장 경로>`. 대장 파일은 실행마다 새 이름을 쓴다(기존 파일 재사용 금지) | 운영자, Owner 승인 | 출력 `step=redelete`, `mode=execute`, `tool_checks=PASSED`, `untargeted` 건수, 종료 코드 0 | 출력에 `stopped`가 나오면 **연결하지 않는다**. 같은 명령의 재시도는 Owner 승인 뒤에만 한다(자동 재시도 금지). R은 중단된 실행을 포함해 새 표에서 처음 `--execute`를 실행한 날이다(R11의 기산일) |
| R8 | **결과 확인**: 출력의 `run` 값과 **같은 `run`의 `done` 줄**이 이번 대장에 있고 `result`가 `OK`이며 종료 코드가 0인지 확인한다. 지난 실행의 `done`은 근거가 아니다 | 운영자 | 세 조건 모두 충족 | 하나라도 아니면 연결하지 않는다 |
| R9 | **복원 역할 끄기**: `document_hub_restore_role_enabled=false`(재삭제가 끝난 뒤) | 관리자 | 역할 삭제 계획만 나오고, 다른 작업이 없는지 | 역할을 쓰는 작업이 남아 있으면 중단 |
| R10 | **표 전환**(방식은 Owner 결정 전이다, §8) | Owner 결정 후 관리자 | 전환 뒤 허브가 복원 표를 읽고 쓰는지 | 방식이 정해지지 않으면 중단 |
| R11 | **옛 표 삭제**(제안 기한, Owner 결정 전. 별도 Owner 승인 필요). 아래 "R11 상세" 참고 | Owner 승인 후 관리자 | 옛 표와 옛 표의 백업이 기한 안에 모두 지워졌는지 | 기한 안에 확인이 끝나지 않으면 **서둘러 지우지 않는다** (아래 처리) |
| R12 | **열기 전 확인**: §3의 계정 확인 항목 전부, 웹 경로 응답, MCP 연결 | 운영자 | 항목 전부 | 하나라도 실패하면 닫힌 상태 유지 |
| R13 | **열기**: `reserved_concurrency`를 1 이상(한도 10)으로, 웹 경로·MCP 호출 켜기. 선행 조건(탈퇴 점검, 한도)이 끝났는지 먼저 확인 | 관리자 + Owner | §2의 6·7단계와 같은 확인 | 응답 이상 시 R0으로 되돌림 |

- 도구 기준(platform-services #230): 도구는 dev에 병합됐다(3bb2edbddb0e068d8c0f3e72f7d61485f0b3239a). 최종 고정 SHA는 후속 작은 PR 병합 뒤 확정한다. 종료 코드: 0 끝까지 수행(열어도 됨은 아님), 1 AWS·예상 밖 오류, 2 인자 오류, 3 조건 거부, 7 실행 중 자료 변경, 8 남은 것 있음. 복원 1건에 실행 대장 1개를 쓴다.
- 방식 A(이름 전환 뒤 옛 표 삭제)로 가면 기존 탈퇴 삭제 도구(`erasure`)가 표 이름을 상수(`DOCUMENT_HUB_TABLE`)로 고정해 쓰므로, 그 도구도 함께 바꿔야 한다.

재삭제가 실패하거나 일부만 끝나면 R10으로 가지 않는다. 서비스는 닫힌 상태로 두고, 실행 대장과 도구 출력을 보존한 뒤 원인을 Owner에게 보고한다.

**R11 상세 (제안, Owner 결정 전)**

- 기한(제안, Owner 결정 전): 옛 표 삭제일 T는 R + 5일보다 하루 이상 앞선다(T < R + 5, 권고). T = R + 4가 기본 예다. R은 중단된 실행을 포함해 새 표에서 처음 `--execute`를 실행한 날이다. 계약 §10.3의 제안(T ≤ R + 5)을 바탕으로 한다. 이유: 옛 표의 백업이 T 이전 상태(문서가 살아 있는 상태)를 T + 백업 보존 기간까지 담고, 지움 표시는 R + 40까지 남는다.
- 전제(방식 A일 때만): 옛 표를 보는 소비자가 0개인지 확인한다(삭제 역할·재삭제 도구의 설정, 경보, 다른 루트의 표 ARN). `document-hub` 루트가 옛 표 이름으로 빈 표를 다시 만들지 않는지 Plan에서 확인한다. 방식 B나 이름 전환이 아니면 R11을 열지 않는다.
- Owner 승인: 옛 표 삭제는 데이터 삭제이므로 Owner의 별도 승인이 필요하다. 이 절차서는 승인을 대신하지 않는다.
- 삭제 보호 때문에 필요한 절차: 운영 표는 `deletion_protection_enabled=true`(`document-hub/main.tf:94`)와 `prevent_destroy=true`(`document-hub/main.tf:121`)가 걸려 있다. 그래서 (a) Owner 승인을 받고, (b) 삭제 보호를 끈다(AWS 설정 또는 Terraform 변경), (c) `prevent_destroy`를 푸는 코드 변경을 `document-hub` 루트 담당에게 요청해 검토를 거친 뒤 적용한다. 이 변경은 이 저장소에서 하지 않았다.
- 백업도 남지 않게 확인(계약 §10.1 조건 1을 따른다): 옛 표 백업의 보존 기간을 대조해 **T + 백업 보존 기간 < R + 40**을 만족해야 한다. T = R + 4이면 백업 보존 기간은 35일 이하여야 한다(R + 4 + 35 = R + 39 < R + 40). T = R + 5이면 35일도 허용되지 않는다(R + 40 < R + 40이 거짓). 시스템 백업(PITR·수동·AWS Backup)의 보존 기간은 AWS 문서 확인 필요다. 옛 표 사본 목록을 만든다. 확인 전에는 R11을 끝난 것으로 쓰지 않는다.
- R11 전에 DH-13 조건(계약 §12의 켜기 조건)을 다시 확인한다.
- 보관 기간의 근거: 지움 표시 40일은 도구 상수 `MARK_DAYS`라서 늘리려면 도구나 데이터(표시 TTL)를 고쳐야 한다. 탈퇴 계정 삭제 대장도 40일이므로 같은 기한을 지킨다.
- 늦어질 때: 기한 안에 확인이 끝나지 않으면 옛 표를 서둘러 지우지 않고 복원을 멈춘다. 표시 기간을 늘리는 안은 도구·데이터 변경이 필요하므로 Owner에게 올린다(계약 제안).

**날짜 예시 (가상, 설명용. 실제 날짜는 실행 때 계산한다)**

| 항목 | 날짜 | 계산·조건 |
|---|---|---|
| 복원 시점(PITR 기준 시각) | 2027-01-03 | 복원 실행일 기준 35일 이내. 넘으면 R2에서 멈춘다 |
| 복원 실행일(표 생성일) | 2027-01-05 | 복원 시점과 실행일 차이가 35일 이하인지 확인 |
| R (새 표에서 처음 `--execute`) | 2027-01-10 | 중단된 실행 포함. 실행 대장에서 step이 `start`인 첫 줄의 `at` 값 |
| T (옛 표 삭제일) | 2027-01-14 | T = R + 4. T < R + 5 권고를 만족 |
| 옛 표 백업 만료 | 2027-02-18 | T + 35일 |
| 지움 표시 만료 | 2027-02-19 | R + 40일 (도구 상수) |
| 탈퇴 계정 삭제 대장 만료 | 2027-02-19 | 마지막 삭제(첫 실행이면 R) + 40일 |
| 판정 | 통과 | 옛 표 백업 만료 2027-02-18 < 지움 표시 만료 2027-02-19 |

## 6. 환경 변수 변경과 별칭

- 현재 `origin/dev` 기준:
  - 허브 별칭 `web`·`mcp`는 `ignore_changes = [function_version]`이라 **Terraform apply는 별칭을 옮기지 않는다**(`environments/dev/document-hub/main.tf:240-250`). 별칭은 생성 때만 `coalesce(var.<별칭>_alias_version, 최신 게시 버전)`을 쓴다.
  - 환경 변수 변경은 apply로 새 버전만 게시한다. 실제 트래픽에 반영되는 것은 배포 도구가 별칭을 새 버전으로 옮긴 뒤다(6-1절과 같다).
  - 옛 버전으로 되돌리면 옛 환경 변수(표 이름, Identity ARN, CORS)도 함께 돌아온다. 이 절차서의 확인 단계는 "별칭이 옮겨진 뒤 반영을 확인한다"를 따른다.
  - 별칭 소유는 코드에 반영됐다(배포 도구가 옮기고 Terraform은 옮기지 않는다). Owner 결정 기록은 찾지 못했다. 상태는 §8을 본다(`docs/dev-lambda-release.md` §8.1은 추천 A로 적혀 있다).

### 6-1. SnapStart 켜기 (RPL-633)

- 켜는 값은 `document-hub` 루트의 `snap_start_enabled`다. 한 번 켠 뒤에도 운영 입력에 `snap_start_enabled=true`를 계속 넣는다. 빠뜨리면 다음 계획이 snap_start 블록을 지우는 변경을 만든다.
- 이 루트에는 저장소 파일 `dev-pinned.tfvars`가 없다. 계획과 적용은 `scripts/dev-terraform plan document-hub`로 한다. 비공개 입력은 `TF_VAR_*` 환경 변수로 넘긴다(도구가 그 환경 변수를 그대로 전달한다). terraform을 직접 실행하지 않는다. 운영자가 이 방식으로 추가 1, 변경 1, 삭제 0 계획을 만든 사례가 있다.
- 적용만으로는 별칭 `web`·`mcp`가 옮겨지지 않는다. 효과는 별칭을 새 버전으로 옮긴 뒤에 생긴다.
- 적용 기록(2026-12-29 04:42Z): SnapStart, 로그인 확인 권한, 읽기 경보를 적용했다(추가 2, 변경 1, 삭제 0). 동시 실행이 0이어도 버전 2 게시는 성공했다(State Active, 최적화 On, 약 1분 29초). `web`·`mcp` 별칭은 버전 1 그대로이고 동시 실행은 0이다. 즉 이 시점에 사용자 트래픽은 바뀌지 않았다. 위 별칭 상태는 적용 직후 기록이다. 현재 상태는 문서 앞부분을 본다.
- 별칭 이동 전 확인(모두 통과해야 한다. 하나라도 다르면 옮기지 않는다):
  - 새 버전 State가 Active, OptimizationStatus가 On이다.
  - 새 버전 CodeSha256이 현재 두 별칭(`web`·`mcp`)이 가리키는 버전과 같다.
  - 모두 통과한 뒤에만 별도 승인으로 옮긴다.
- 옮기기(별도 Owner 승인): platform-services의 `dev-document-hub-rollback.yml`을 dev 브랜치에서 수동 실행한다. 입력은 `rollback_version`=새 버전 번호, `reason`=사유, `confirm_config_diff`=true다. 버전 1과 2는 SnapStart 설정이 달라 true가 아니면 멈춘다. true는 다른 설정 차이도 함께 통과시키므로, 실행 전에 차이가 SnapStart뿐인지 확인한다. 공용 스위치 `DEV_LAMBDA_RELEASE_ENABLED`, 환경 `dev-lambda-document-hub`, 배포 역할이 준비돼 있어야 한다. 두 별칭이 함께 옮겨진다.
- 확인이 실패하면 다시 적용하지 않는다. 먼저 버전 상태(State, OptimizationStatus)를 읽고 원인을 확인한다.
- 스냅샷 수명: 14일 동안 호출이 없으면 스냅샷이 비활성화된다. 별칭이 옮겨지지 않은 버전 2에도 이 규칙이 적용될 수 있다. 비활성화되면 다음 호출은 실패하고, 롤백 도구도 Active가 아니어서 거절한다.
- 계획 입력은 `snap_start_enabled=true`와 `identity_invoke_enabled=true`를 둘 다 유지한다. `identity_invoke_enabled`를 빠뜨리면 권한 삭제 1건이 나오고 삭제 차단이 계획을 막는다. `snap_start_enabled`를 빠뜨리면 함수 변경 1건(SnapStart 끔, 새 버전 게시)이 나오며 자동으로 막히지 않는다. 의도하지 않은 변경이 보이면 적용하지 않는다.
- 권한 삭제가 필요하면 정확한 주소만 허용한다: `--allow-delete-address 'aws_iam_role_policy.identity_invoke[0]' --approval-ref <Jira 키>`. 넓은 와일드카드 삭제 허용은 쓰지 않는다.
- 옛 버전에는 스냅샷이 없어 되돌리면 옛 동작으로 돌아간다.

## 7. 되돌리기 순서

| 순서 | 할 일 | 확인할 것 |
|---|---|---|
| 1 | 웹 경로 닫기: 스위치 끄기 병합만으로는 CI가 삭제 35건에서 멈춘다. 정확 주소 35개를 허용한 Owner 승인 계획·적용(§2 "웹만 닫기")으로 한다. 급하면 먼저 2·3번 | 웹 요청 거부(route·권한 삭제 확인) |
| 2 | MCP 호출 끄기: `mcp_document_hub_invoke_enabled=false` | MCP 호출 거부 |
| 3 | 허브 동시 실행 상한 0: `document-hub` `reserved_concurrency=0` (Terraform 입력 변경. 긴급 콘솔·CLI 변경을 했다면 Terraform 값도 0으로 맞춘다) | 함수 호출 0 |
| 4 | 허브의 Identity 호출 권한 끄기: `identity_invoke_enabled=false` (5단계보다 **먼저**. 끄지 않으면 Identity 출력이 null이 되어 허브 Plan이 실패한다) | 허브 Plan 통과 |
| 5 | Identity 계정 확인 끄기: `document_hub_account_check_enabled=false`. 새 버전이 게시되고 `document-hub` 별칭이 삭제된다. `live`는 옮기지 않는다 | §3의 확인 항목 전부 다시 |
| 6 | 함수 스위치 끄기: `document_hub_function_enabled=false`. **로그 그룹이 삭제되므로 로그를 먼저 내보낸다** | 별칭·함수 삭제, 표는 그대로 |
| 7 | 복원·삭제 역할 끄기: 해당 스위치 `false`. 역할은 `prevent_destroy`가 아니므로 삭제된다 | 역할을 쓰는 작업이 없는지 확인 |

- Identity 되돌리기(§7 5단계): 코드 되돌리기는 Terraform으로 할 수 없다. 허브 확인만 끌 때는 `live`를 옮기지 않는다. 그 사이 `live`를 옮겼고 로그인이 깨졌을 때만 아래처럼 되돌린다. Owner 승인 뒤 `live`를 기록한 이전 버전으로 옮긴다(RevisionId는 이동 직전에 읽는다, 12.8절 3번). 설정은 이전 값으로 apply한 뒤 같은 순서로 옮긴다. `document-hub` 별칭은 12.7절 규칙을 따른다(허브 쓰기를 먼저 멈추고, 되돌릴 버전에 허브 확인 코드가 있고 `PLATFORM_IDENTITY_DOCUMENTHUBACCOUNTCHECK_ENABLED`가 `true`일 때만 되돌린다). Identity에는 배포 도구의 rollback 모드가 없다.
- 표(`document_hub_enabled=false`)는 끌 수 없다. 삭제 방지와 `prevent_destroy`가 걸려 있어 Plan이 실패하는 것이 정상이다.
- 경계 정책도 `prevent_destroy`라서 끌 수 없다.
- 되돌리기는 데이터를 지우지 않는다. 허브 코드를 옛 버전으로 되돌리는 일은 배포 도구의 rollback 모드로만 한다(`docs/dev-lambda-release.md` §4).

## 8. Owner 결정 (모든 행은 확정 전까지 "Owner 결정 전")

| 결정 | 추천 1개 | 버리는 것 |
|---|---|---|
| 표 전환 방식 (R10) — Owner 결정 전 | **방식 A(이름 전환)**: 허브 함수 환경 변수와 여러 루트의 표 ARN을 복원 표 이름으로 바꾼다. 데이터를 옮기지 않으므로 되돌리기가 이름 설정을 되돌리는 것으로 끝난다. 옛 표는 R11에서 지운다. 후속 조건: 현재 운영 표 이름을 변수로 두고, 복원 표 이름이 그 이름과 같으면 거부하는 검사를 넣는다 | 여러 루트를 함께 바꾸는 작업, 복원 표가 Terraform 밖에 남는 drift, 함수 새 버전 배포가 필요하다 |
| 방식 B(되옮기기) — Owner 결정 전 | 추천하지 않는다. 운영 표를 비운 뒤 복사하는 파괴적 작업이고, 복사 도구에 쓰기 권한을 새로 줘야 한다. 복사 중 쓰기 손실 위험이 있다 | — |
| 옛 표 TTL 끄는 방법 (R1) — Owner 결정 전 | Terraform의 `ttl` 블록(`document-hub/main.tf:111-114`)을 복원 기간 동안만 끄는 변경을 Owner가 승인하고, 끝난 뒤 되돌린다. 바깥에서 끄면 다음 plan이 되돌린다 | Terraform 변경이 한 번 더 필요하다 |
| 옛 표 삭제 방법과 승인 (R11) — Owner 결정 전 | 방식 A일 때만 연다. 기한(T < R + 5, 권고) 안에 Owner가 승인하면 삭제 보호를 끄고 `prevent_destroy`를 푸는 변경을 거쳐 지운다. 백업 확인과 소비자 0개 확인을 먼저 한다 | 삭제 보호를 한 번 끄는 작업이 필요하다 |
| 백업 기간과 표시 기간 — 계약 기준 확인 완료, 활성화 전 조건 대기 | 복원 가능 시점은 PITR 백업 한도 35일이다(복원 실행일 기준). 지움 표시는 지운 시각 뒤 40일이며 도구 상수라 연장하려면 도구·데이터 변경이 필요하다. 시스템 백업 35일은 AWS 문서 확인 필요다. 40일은 Owner 조건부 승인(DH-13)이라 활성화 전에 계약 §10.1의 조건 3개(조건 1은 백업 보존 대조 포함)와 §12의 켜기 조건을 확인한다. 도구 상수 `MARK_DAYS=40`(`restore:33`)과 복원 시점 검사(`restore:101`)는 이 기준과 같다 | — (변경 없음) |
| 재삭제 도구의 SSM 읽기 — 구현에 포함, Owner 승인 전 적용 금지 | 복원 역할에 `ssm:GetParameter`를 정확한 파라미터 5개 ARN으로만 넣었다(와일드카드·경로 조회·복호화·쓰기 없음). 삭제 역할은 건드리지 않았다. Owner 승인 전에는 적용하지 않는다 | 복원 역할의 권한이 SSM 조회 5개만큼 늘어난다 |
| 허브 동시 실행 상한과 Identity 상한 — Owner 결정 전 | 허브가 Identity를 부르는 만큼 Identity 상한을 올린다. 올리지 않으면 로그인이 밀린다 | Identity 상한 증가 비용 |
| 별칭 소유권(§6) — Owner 결정 전 | 추천 A(릴리스 도구가 코드 버전과 별칭을 소유, Terraform은 `ignore_changes`). PR 170 방향과 같다 | Terraform 되돌리기가 느려진다 |
| 계약 발효·DH-13 조건 — Owner 결정 전 | 계약 발효와 DH-13의 조건을 확인한 뒤에만 R0를 시작한다 | 시작이 늦어진다 |

## 9. 실행하지 않은 것과 확인하지 못한 것

- NOT_RUN: 실제 AWS Plan·Apply, PITR 복원, 재삭제 도구 실행(점검 포함), 표 전환, 옛 표 삭제, 서비스 열기, GitHub 설정, 배포 역할, 공개 경로 확인.
- NOT_RUN: 복원 역할 정책이 실제 AWS에서 도구의 호출을 허용하는지(IAM 시뮬레이션). 조건 키(`dynamodb:Attributes`, `dynamodb:LeadingKeys`)가 Scan·Query·GetItem·Put·Update·Delete에서 어떻게 평가되는지 확인하지 못했다.
- 한계(도구 변경 필요): 상태 표 GetItem(`read_status`)은 투영이 없어 상태 행 전체를 읽는다. 이 저장소에서 고칠 수 없다. 도구에 투영을 넣는 변경을 platform-services에 요청한다(§4).
- 확인하지 못함: 백업 계획과 수동 백업의 보존 기간, 삭제된 표의 PITR 백업이 남는 기간(§5 R11), 재삭제 도구가 들어 있는 platform-services 변경의 병합 상태. 보안 점검 세부는 공개 문서에 적지 않고 비공개 보안 기록에서 다룬다.
- 시험: `terraform fmt`, `validate`, `test`(두 루트)는 이 변경에서 실행했다. 결과는 작업 보고에 적었다.
