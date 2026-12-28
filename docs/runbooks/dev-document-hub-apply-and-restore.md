# DEV 문서 허브 적용과 백업 복원 절차 (RPL-633)

상태: **절차 초안. 이 문서의 어떤 단계도 실행하지 않았다.** AWS 적용(apply), 백업 복원, 표 전환, 서비스 열기는 모두 Owner의 별도 승인 뒤에만 한다. 모든 스위치는 기본 꺼짐이다.

## 0. 목적과 원칙

- 목적: 문서 허브 표를 백업에서 새 이름으로 복원했을 때, 지운 문서와 탈퇴 계정 자료를 **다시 지운 뒤에만** 서비스에 연결한다.
- 원칙 1: 재삭제가 실패하거나 일부만 끝나면 **연결하지 않는다.** 서비스는 닫힌 상태로 둔다.
- 원칙 2: 도구 확인이 통과해도 "열어도 된다"는 뜻이 아니다. 사람 확인 5개(§5 R5)가 있어야 연다.
- 범위 밖: 실제 Plan·Apply 결과, GitHub 환경 설정, 배포 역할 설정, 운영(PROD) 데이터.

## 1. 용어

| 용어 | 뜻 |
|---|---|
| 운영 표 | `dev-platform-document-hub`. Terraform이 관리한다. 삭제 방지, PITR(기본 35일), TTL 켜짐(`environments/dev/document-hub/main.tf`). |
| 복원 표 | PITR 복원으로 만든 새 이름의 표. Terraform 밖에 있다. 이름은 `document_hub_restore_table_name` 하나로만 받는다. |
| 상태 표 | `dev-platform-account-status`. 계정 상태를 담는다. |
| 재삭제 도구 | `dev_ai_account_restore_redelete.py`(platform-services). 기본은 점검만 하고, `--execute`일 때만 지운다. 병합 상태는 이 변경에서 확인하지 못했다. |
| 삭제 역할 | `dev-platform-document-hub-erasure`. 계정 탈퇴 삭제 도구용(기존 변경). |
| 복원 역할 | `dev-platform-document-hub-restore`. 이번 변경. 재삭제 도구가 쓰는 작업만 허용한다. |
| 별칭 | 함수 버전을 가리키는 이름. 허브는 `web`(브라우저 경로)과 `mcp`(AI 연결). Identity는 `live`(로그인 API)와 `document-hub`(허브 계정 확인). |

## 2. 적용 순서 (기본 꺼짐에서 열기까지)

| 단계 | 할 일 (스위치·값) | 실행 주체 | 확인할 것 | 멈출 조건 |
|---|---|---|---|---|
| 0 | 모든 루트를 **기본값으로** Plan | 운영자(Plan만) | 변경 0건 | 변경이 1건이라도 나오면 중단 |
| 1 | `release-boundaries` 관리자 로컬 apply: `document_hub_boundary_enabled`, `document_hub_mcp_boundary_enabled`, `document_hub_erasure_boundary_enabled`, `document_hub_restore_boundary_enabled` + `document_hub_restore_table_name` | 관리자 (Owner Gate, CI 적용 없음) | 출력 ARN 4개를 기록. 복원 표 이름이 운영 표 이름과 다른지 | 이름 누락·운영 표 이름과 같음(Plan 실패), 기존 경계 삭제 시도 |
| 2 | `identity-lambda`: `document_hub_account_check_enabled=true` (`dev_ai_auth.enabled=true` 필요). **§3 참고** | 관리자, Owner 실계정 시험 완료 뒤에만 | apply 직후 §3의 확인 목록 전부 | §3 확인 중 하나라도 실패 → §7 1~5단계 |
| 3 | `document-hub`: `document_hub_enabled=true` → `document_hub_function_enabled=true`, `reserved_concurrency=0`, 검수된 빌드 값(`lambda_s3_*`, `lambda_source_code_hash`, `lambda_handler`), Owner 값(`max_*_request_units`), `identity_invoke_enabled=true` | 관리자 | 함수 동시 실행 0(트래픽 없음), 표 삭제 방지 켜짐 | 빌드 값·`reserved_concurrency` 누락(Plan 실패). 표 스위치를 끄면 Plan 실패가 정상이다 |
| 4 | DEV 시험 계정으로 재삭제 도구 1회 통과 (삭제 역할을 쓰기 전 필수) | 운영자 + Owner 확인 | 도구 결과 `tool_checks: PASSED`, 시험 계정 행 0건 | 실패하면 삭제 역할 스위치를 켜지 않는다 |
| 5 | `platform`: `mcp_resource_permissions_boundary_arn`(먼저) → `mcp_document_hub_invoke_enabled`. `document_hub_erasure_role_enabled`, `document_hub_restore_role_enabled` + 각 신뢰 역할·경계 ARN, 복원 표 이름 | 관리자 | 역할 ARN 출력, 경계가 역할에 붙었는지 | MCP 경계 없이 MCP 호출을 켜면 precondition으로 실패(정상 멈춤). 신뢰 역할 ARN이 계정 밖이면 실패 |
| 6 | `document-hub` `reserved_concurrency`를 1 이상으로(Owner 값). 웹 경로는 아직 끔 | 관리자 | 함수 동시 실행 상한 값, 내부 호출만 가능 | 값 0 이하·50 초과(검증 실패) |
| 7 | `platform`: `document_hub_web_routes_enabled=true` (**마지막 단계, 공개 승인 뒤**) | 관리자 + Owner 공개 승인 | 웹 경로 11개와 OPTIONS 6개의 응답, 로그인 토큰 검사 | 응답이 예상과 다르면 `document_hub_web_routes_enabled=false` |

복원 절차(서비스를 닫고 새 표를 다시 지운 뒤 연결)는 §5에 따로 적었다.

## 3. Identity 계정 확인을 켜는 단계 (§2의 2단계)

- 바뀌는 것: Identity 환경 변수 `PLATFORM_IDENTITY_DOCUMENTHUBACCOUNTCHECK_ENABLED=true`가 들어간다(`environments/dev/identity-lambda/main.tf:134`). 그러면 새 버전이 게시된다.
- 현재 `origin/dev` 코드 기준: Identity의 `live` 별칭은 `function_version = one(...version)`이라서(`identity-lambda/main.tf:465-470`) **apply에서 바로 새 버전으로 옮겨간다.** 로그인 API가 그 순간부터 새 빌드를 쓴다.
- 그래서 apply 직후 아래를 확인한다. Owner 실계정 시험이 끝난 뒤에만 apply한다.

| 확인 항목 | 기대 결과 | 실패 시 |
|---|---|---|
| 가입 | 정상 완료 | §7 1~5단계 |
| 로그인(이메일) | 정상 로그인 | §7 |
| Google 로그인 | 정상 로그인 | §7 |
| 비밀번호 재설정 | 메일 발송·재설정 완료 | §7 |
| MCP 연결 | 연결 성공 | §7 |
| 연결 해제 | 정상 해제 | §7 |
| 접근 차단(탈퇴·차단 계정) | 로그인·refresh·MCP 호출 모두 거부 | 즉시 §7 |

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
| Scan (강한 일관 읽기, 속성 4개) | 운영 표 | `restore:154`(read_marks) | LiveDocumentHubScanMarks |
| Scan (속성 5개) | 복원 표 | `restore:291`(digest, 실행 전후) | RestoredDocumentHubScanDigest |
| Query | 복원 표 | `erasure:388`(read_document_hub, ACCT#·RL#), `erasure:675`(delete_hub_row 재확인), `restore:233`(recount) | RestoredDocumentHubQueryAccountRows |
| GetItem | 복원 표 | `restore:174`(get: USAGE·CAT#·DOC#·BODY#·DEL#) | RestoredDocumentHubGetAccountRow |
| GetItem | 상태 표 | `erasure:428`(read_status), 호출 `restore:333·364` | AccountStatusReadAndCheck |
| PutItem (지움 표시 DEL#) | 복원 표 | `restore:177-181`, 거래 `restore:196-216` | RestoredDocumentHubWriteAccountRows |
| UpdateItem (사용량·분류 개수) | 복원 표 | `restore:206`, `restore:212`, `restore:270`, `restore:277` | RestoredDocumentHubWriteAccountRows |
| DeleteItem (DOC#·BODY#, 행 삭제) | 복원 표 | `restore:201`, `restore:204`, `erasure:670` | RestoredDocumentHubDeleteAccountRows |
| TransactWriteItems | 복원 표·상태 표 | `restore:220`, `restore:280`, `erasure:602`(transact, 종료 표시 `erasure:643-655`) | DocumentHubTransactionEnvelope |
| ConditionCheckItem | 상태 표 | `erasure:575`(status_guard, 조건 확인만) | AccountStatusReadAndCheck |

이 역할에 **없는** 호출(도구가 부르지만 이 역할이 맡지 않는 것):

| 호출 | 위치 | 이 변경의 처리 |
|---|---|---|
| STS GetCallerIdentity | `erasure:159` | 별도 권한이 필요 없다. 호출 주체 확인용 |
| SSM GetParameter ×5 (`/dev/platform/devai-grant/` 아래 aws-account-id, region, identity-table, account-status-table, handoff-table) | `erasure:165` | **역할에 넣지 않았다.** 이 역할만으로는 도구가 연결 단계에서 멈춘다. Owner 결정 필요(§8) |
| 운영 표 쓰기, 표 생성·삭제·복원, IAM, Lambda | 없음 | 넣지 않았다. 표 복원은 관리자 작업(§5 R2) |
| identity·handoff·oauth 표 | 복원 실행 경로에서 호출하지 않는다 | 넣지 않았다 |

## 5. 복원 절차 (서비스를 닫은 상태에서 시작)

| 단계 | 할 일 | 실행 주체 | 확인할 것 | 멈출 조건 |
|---|---|---|---|---|
| R0 | **서비스 닫기**: `document-hub` `reserved_concurrency=0`, `platform` 웹 경로 끄기, MCP 호출 끄기 | 관리자 + Owner 승인 | 웹 요청이 거부된다(throttle), MCP 호출이 거부된다 | 닫힘을 확인하지 못하면 중단 (사람 확인 `TRAFFIC_CLOSED`) |
| R1 | **운영 표 TTL 끄기**(재삭제 도구의 trust 조건은 옛 표 TTL `DISABLED`). Terraform 관리 중인 값이라 방법을 Owner가 정한다(§8) | Owner 결정 후 관리자 | TTL 상태 `DISABLED` | 방법이 정해지지 않으면 중단 |
| R2 | **새 이름으로 PITR 복원**(관리자 작업, 콘솔 또는 `restore-table-to-point-in-time`). 대상 이름은 `document_hub_restore_table_name`과 같아야 한다 | 관리자 | 상태 `ACTIVE`, 원본 ARN이 운영 표 ARN, 복원 중 아님, 복원 시점이 도구 기준 `MARK_DAYS`(40일) 이내 | 복원 실패, 시점이 40일을 넘음(도구가 `RESTORE_TOO_OLD_FOR_MARKS`로 거부) |
| R3 | **복원 표 보호 설정**: PITR 켜기, TTL 켜기(속성 `ttl`), 삭제 방지 켜기. Terraform 밖에서 한다 | 관리자 | `DescribeContinuousBackups`에서 PITR 켜짐, `DescribeTimeToLive`에서 `ENABLED` | 도구가 `RESTORED_PITR_OR_TTL_OFF`로 거부하면 중단 |
| R4 | **점검(dry-run)**: 복원 역할을 맡고 `--execute` 없이 실행 | 운영자 | 출력의 `accounts`(탈퇴 계정 수), `marks`(지움 표시 수), `confirm` 문구, `tool_checks`, `human_checks` 5개 | 예상 건수와 다르면 중단. `LEDGER_ENTRY_NEEDS_REVIEW`·`LEDGER_STATUS_MISMATCH`면 중단 |
| R5 | **사람 확인 5개** 기록: `TRAFFIC_CLOSED`, `IDENTITY_RECONCILED`, `BACKUP_RETENTION_35_DAYS`, `OLD_TABLE_INTACT`, `DH13_CONDITIONS` | Owner 또는 지정된 운영자 | 5개 모두 근거와 함께 기록 | 하나라도 빠지면 중단 |
| R6 | **재삭제 실행**: `--execute --confirm "REDELETE <티켓> <계정 수> <표시 수>" --run-ledger <실행 대장 경로> --account-ledger <계정 대장 경로>` | 운영자, Owner 승인 | 출력 `step=redelete`, `mode=execute`, `tool_checks=PASSED`, `untargeted` 건수 | 출력에 `stopped`가 나오면 **연결하지 않는다**. 같은 명령의 재시도는 Owner 승인 뒤에만 한다(자동 재시도 금지) |
| R7 | **결과 확인**: 도구 자체 확인(표시 대상 0건, 대장 계정 0건, 사용량 일치, 대상 밖 행 불변) 통과 확인. 실행 대장을 보관한다 | 운영자 | 실행 대장에 `done` 줄, 건수 일치 | 실행 대장에 `done`이 없으면 연결하지 않는다 |
| R8 | **표 전환**(방식은 §8에서 Owner가 정한다) | Owner 결정 후 관리자 | 전환 뒤 허브가 복원 표를 읽고 쓰는지 | 방식이 정해지지 않으면 중단. Owner 결정 전 |
| R9 | **열기 전 확인**: §3의 계정 확인 항목, 웹 경로 응답, MCP 연결, 삭제 역할 권한 | 운영자 | 항목 전부 | 하나라도 실패하면 닫힌 상태 유지 |
| R10 | **열기**: `reserved_concurrency`를 1 이상으로, 웹 경로·MCP 호출 켜기 | 관리자 + Owner | §2의 6·7단계와 같은 확인 | 응답 이상 시 R0으로 되돌림 |

재삭제가 실패하거나 일부만 끝나면 R8로 가지 않는다. 서비스는 닫힌 상태로 두고, 실행 대장과 도구 출력을 보존한 뒤 원인을 Owner에게 보고한다.

## 6. 환경 변수 변경과 별칭

- 현재 `origin/dev` 기준:
  - 허브 별칭 `web`·`mcp`는 `coalesce(var.<별칭>_alias_version, 최신 게시 버전)`이다(`environments/dev/document-hub/main.tf:220-225`). Terraform apply는 별칭을 최신 게시 버전으로 옮긴다. 환경 변수 변경은 그 apply에서 바로 반영된다.
  - 배포 도구(`docs/dev-lambda-release.md` §8.1)가 별칭을 옮기면, 다음 Terraform plan이 변수 값으로 되돌리려 한다. 두 주체가 서로 되돌리는 충돌이다. 소유권은 Owner가 정한다(§8).
- PR 170(별칭 버전 무시, `ignore_changes`)이 `dev`에 병합되면 달라진다. 그때는 Terraform이 별칭을 무시하므로 환경 변수 변경은 **배포 도구가 별칭을 옮길 때까지 실제 트래픽에 반영되지 않는다.** 옛 버전으로 되돌리면 옛 환경 변수(표 이름, Identity ARN, CORS)도 함께 돌아온다. 이 절차서의 확인 단계는 두 경우 모두에서 "별칭이 옮겨진 뒤 반영을 확인한다"를 따른다.

## 7. 되돌리기 순서

| 순서 | 할 일 | 확인할 것 |
|---|---|---|
| 1 | 웹 경로 끄기: `platform` `document_hub_web_routes_enabled=false` | 웹 요청 거부 |
| 2 | MCP 호출 끄기: `mcp_document_hub_invoke_enabled=false` | MCP 호출 거부 |
| 3 | 허브 동시 실행 상한 0: `document-hub` `reserved_concurrency=0` | 함수 호출 0 |
| 4 | 허브의 Identity 호출 권한 끄기: `identity_invoke_enabled=false` (5단계보다 **먼저**. 끄지 않으면 Identity 출력이 null이 되어 허브 Plan이 실패한다) | 허브 Plan 통과 |
| 5 | Identity 계정 확인 끄기: `document_hub_account_check_enabled=false`. 다시 새 버전이 게시되고 `live` 별칭이 옮겨진다 | §3의 확인 항목 전부 다시 |
| 6 | 함수 스위치 끄기: `document_hub_function_enabled=false`. **로그 그룹이 삭제되므로 로그를 먼저 내보낸다** | 별칭·함수 삭제, 표는 그대로 |
| 7 | 복원·삭제 역할 끄기: 해당 스위치 `false`. 역할은 `prevent_destroy`가 아니므로 삭제된다 | 역할을 쓰는 작업이 없는지 확인 |

- 표(`document_hub_enabled=false`)는 끌 수 없다. 삭제 방지와 `prevent_destroy`가 걸려 있어 Plan이 실패하는 것이 정상이다.
- 경계 정책도 `prevent_destroy`라서 끌 수 없다.
- 되돌리기는 데이터를 지우지 않는다. 코드를 옛 버전으로 되돌리는 일은 배포 도구의 rollback 모드로만 한다(`docs/dev-lambda-release.md` §4).

## 8. Owner 결정 (확정 전에는 "Owner 결정 전")

| 결정 | 추천 1개 | 버리는 것 |
|---|---|---|
| 표 전환 방식 (R8) | **방식 A(이름 전환)**: 허브 함수 환경 변수와 여러 루트의 표 ARN을 복원 표 이름으로 바꾼다. 운영 표는 그대로 둬서 감사 자료로 보존하고, 데이터를 옮기지 않으므로 되돌리기가 이름 설정을 되돌리는 것으로 끝난다 | 여러 루트를 함께 바꾸는 작업, 복원 표가 Terraform 밖에 남는 drift, 함수 새 버전 배포가 필요하다 |
| 방식 B(되옮기기) | 채택하지 않는다. 운영 표를 비운 뒤 복사하는 파괴적 작업이고, 복사 도구에 쓰기 권한을 새로 줘야 한다. 복사 중 쓰기 손실 위험이 있다 | — |
| 옛 표 TTL 끄는 방법 (R1) | Terraform의 `ttl` 블록(`document-hub/main.tf:111-114`)을 복원 기간 동안만 끄는 변경을 Owner가 승인하고, 끝난 뒤 되돌린다. 바깥에서 끄면 다음 plan이 되돌린다 | Terraform 변경이 한 번 더 필요하다 |
| 복원 시점 기준 | 도구 상수 `MARK_DAYS=40`(`restore:33`, 복원 시점 검사 `restore:101`)과 계약 §10의 35일 기준이 다르다. 한 값으로 맞춘다. 추천: 계약 기준(35일)에 맞춰 도구 상수를 줄이는 변경을 따로 연다 | 복원 가능 시점이 짧아진다 |
| 재삭제 도구의 SSM 읽기 | 복원 역할에 `ssm:GetParameter`를 **정확한 파라미터 5개 ARN**으로만 추가한다. 비밀값이 아니다(`WithDecryption=False`). 이 결정 전에는 도구가 연결 단계에서 멈춘다 | 역할 권한이 조금 늘어난다 |
| 허브 동시 실행 상한과 Identity 상한 | 허브가 Identity를 부르는 만큼 Identity 상한을 올린다. 올리지 않으면 로그인이 밀린다 | Identity 상한 증가 비용 |
| 삭제 역할 권한 | `TransactWriteItems`가 삭제 역할 정책에 없다. 도구의 `transact_write_items` 호출이 거부될 수 있으니 IAM 시뮬레이션으로 먼저 확인한다 | 확인 작업 1회 |
| 같은 계정의 넓은 호출 권한 | `mcp` 별칭을 부를 수 있는 넓은 권한의 주체를 정리하거나 SCP로 막는다. 아니면 다른 이용자의 계정을 지정할 수 있다 | 정리 작업 |
| 별칭 소유권(§6) | 추천 A(릴리스 도구가 코드 버전과 별칭을 소유, Terraform은 `ignore_changes`) — PR 170 방향과 같다 | Terraform 되돌리기가 느려진다 |
| 계약 발효·DH-13 조건 | 계약 발효와 DH-13의 세 조건(35일 대조 포함)을 확인한 뒤에만 R0를 시작한다 | 시작이 늦어진다 |

## 9. 실행하지 않은 것과 확인하지 못한 것

- NOT_RUN: 실제 AWS Plan·Apply, PITR 복원, 재삭제 도구 실행(점검 포함), 표 전환, 서비스 열기, GitHub 설정, 배포 역할, 공개 경로 확인.
- NOT_RUN: 복원 역할 정책이 실제 AWS에서 도구의 호출을 허용하는지(IAM 시뮬레이션). 조건 키(`dynamodb:Attributes`, `dynamodb:LeadingKeys`)가 Scan·TransactWriteItems에서 어떻게 평가되는지 확인하지 못했다.
- 확인하지 못함: 같은 AWS 계정에서 `mcp` 별칭을 부를 수 있는 다른 주체, 백업 계획과 수동 백업의 보존 기간, 재삭제 도구가 들어 있는 platform-services 변경의 병합 상태.
- 시험: `terraform fmt`, `validate`, `test`(두 루트)는 이 변경에서 실행했다. 결과는 작업 보고에 적었다.
