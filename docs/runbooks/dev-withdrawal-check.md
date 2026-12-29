# DEV 탈퇴 계정 문서 기한 확인 실행서 (RPL-633)

탈퇴한 계정의 문서가 5일(120시간) 안에 지워졌는지 매일 한 번 확인하고, 기한을 넘기거나 확인하지 못한 계정이 있으면 경보를 보낸다.
새 도구와 경보 문구의 AWS 반영은 별도 적용이다. 반영 전까지 운영 중인 함수는 7일 기준이다.
확인 도구는 읽기만 한다. 지우거나 고치지 않는다. 지워야 할 계정은 계정 삭제 실행서(platform-services 저장소의 `docs/runbooks/dev-ai-account-erasure.md`, 이 저장소에는 없다)의 절차로 사람이 처리한다.

- 코드: `environments/dev/document-hub/withdrawal-check.tf`(스위치·입력), `modules/withdrawal-check/`(역할·함수·일정·경보) 새 ZIP과 경보 설명은 같은 적용으로 반영한다. 계획에 경보 설명만 바뀌고 함수 코드가 그대로면 적용하지 않는다.
- 확인 도구: platform-services `scripts/dev_ai_withdrawal_deadline_check.py`(상태 표와 허브를 읽는 부분은 `dev_ai_account_erasure.py`를 가져다 쓴다)
- 현재 상태: 2026-12-29 Owner 승인으로 DEV에 적용됐다(아래 적용 기록). 이후 변경은 Owner 승인 뒤에만 한다. 기본값은 꺼짐이고, 꺼진 상태에서 만들어지는 자원은 0개다(`terraform test`로 확인).
- 실제 적용 기록(2026-12-29, Owner 승인): 권한 상한 3개(탈퇴 2, MCP 1) 추가 3, 함수·역할·경보 추가 10, 매일 일정과 허브 한도 0→10 추가 4·변경 1, 삭제 0.
  - 수동 1회: `COMPLETE`, 종료 코드 0, 상태 표 11행, 탈퇴 계정 0.
  - 매일 12:00 UTC 자동 실행 켜짐. 첫 자동 실행(2026-12-29 12:00 UTC)은 성공했다(세부는 4-1절).

## 1. 켜기 전 준비 (모두 끝나야 켠다)

| 항목 | 확인 방법 | 없으면 |
|---|---|---|
| 권한 상한 두 개(`/dev-boundary/dev-platform-withdrawal-check`, `.../dev-platform-withdrawal-check-scheduler`) | release-boundaries 루트(`withdrawal-check-boundary.tf`)를 관리자가 로컬에서 적용해 만든다. 내용은 공용 모듈 `modules/withdrawal-check-policy`에서 온다 | 켜지 않는다. 입력 `withdrawal_check_permissions_boundary_arn`과 `withdrawal_check_scheduler_permissions_boundary_arn`은 필수다 |
| 배포 ZIP | 두 스크립트가 ZIP 최상위에 평평하게 들어 있는지 확인. S3 버킷·키·객체 버전·base64 SHA-256 확인. apply 뒤 함수가 보고하는 해시가 입력과 다르면 postcondition이 apply를 실패시킨다 | 켜지 않는다. 네 입력 모두 필수다 |
| SSM 값 | `/dev/platform/devai-grant/account-status-table` 값이 `dev-platform-account-status`인지 확인. 이 파라미터는 platform 루트의 devai-grant 스위치가 켜져 있어야 생긴다 | 도구가 시작하지 않는다(설정 오류, 종료 코드 2) |
| 동시 실행 예약 | 계정의 예약되지 않은 동시 실행 풀이 예약 1개를 뺀 뒤에도 Lambda 최소치를 지키는지 확인 | apply가 막힌다. 결과는 UNKNOWN(이 저장소에서 확인하지 않았다) |
| 경보 통로 | `alarm_topic_arns`가 `dev-devai-` 접두사의 주제를 가리키는지 확인. 비어 있으면 켤 수 없고 입력 검사가 거부한다. 함께 `document_hub_enabled`가 켜져 있어야 한다 | 입력 검사에서 plan이 실패한다 |

ZIP 진입점 계약:

- 핸들러 문자열: `dev_ai_withdrawal_deadline_check.handler`(파일 이름 `dev_ai_withdrawal_deadline_check.py`, 함수 `handler(event, context)`).
- 두 파일은 같은 폴더(ZIP 최상위)에 있어야 한다. 확인 도구는 `import dev_ai_account_erasure as erase`로 같은 폴더의 파일을 가져온다. 하위 폴더에 넣으면 import가 실패하고 `CHECK_FAILED`로 끝난다.
- 런타임은 `python3.13`으로 정했다. boto3는 Lambda 런타임에 들어 있어 ZIP에 넣지 않는다.
- Python 3.13 지원 기간(독립 검수자가 AWS 공식 문서에서 2026-12-29에 확인): 지원 종료 2029-06-30, 새 함수 생성 차단 2029-07-31, 함수 수정 차단 2029-08-31. 지금 시점에서 막는 값은 아니다. apply 직전에 한 번 다시 확인한다.

## 2. 켜는 순서

1. 준비 표를 모두 채운다. ZIP 버전·해시를 PR 본문에 적는다(코드에는 고정하지 않는다).
2. 권한 상한을 만든다(Owner Gate, 관리자 로컬 apply, CI는 이 루트를 적용하지 않는다). `environments/dev/release-boundaries`에서 `withdrawal_check_boundary_enabled = true`와 `withdrawal_check_scheduler_boundary_enabled = true`로 apply한다. 두 상한은 `prevent_destroy`다.
3. 출력 `withdrawal_check_boundary_arn`을 `environments/dev/document-hub`의 `withdrawal_check_permissions_boundary_arn`에, 출력 `withdrawal_check_scheduler_boundary_arn`을 `withdrawal_check_scheduler_permissions_boundary_arn`에 넣는다.
4. 허브 동시 실행 한도는 0인 채로 둔다. `withdrawal_check_enabled = true`만 켜서 apply한다(document-hub 루트). 일정은 아직 없다. Owner 승인 필요.
5. 첫 실행을 손으로 한다(아래 3절). `result`가 `COMPLETE`이고 종료 코드가 0 또는 10이면 결과 확인이 끝난 것이다. 그 전에는 다음 단계로 가지 않는다. 종료 코드가 10이면 기한 넘긴 건수를 Owner에게 알리고, 허브 한도를 열기 전에 확인받는다.
6. 다음 12:00 UTC 전에 `withdrawal_check_schedule_enabled = true`와 허브 동시 실행 한도 10을 **함께** apply한다(한 번의 apply, Owner 승인). 일정은 매일 12:00 UTC(한국 시간 21:00)에 실행된다. 켜는 날의 규칙은 아래 "완료 없음 경보의 첫날"을 따른다.
7. 첫 예약 실행 뒤 Completed 지표와 로그 한 줄을 확인한다.
8. 탈퇴 계정이 없는 동안의 수동 1회는 문서 조회 권한을 증명하지 못한다(한계는 4-1절). 첫 탈퇴 계정이 생긴 날 결과를 확인한다.

## 3. 첫 실행 확인

```
aws lambda invoke --function-name dev-platform-withdrawal-check --payload '{}' result.json
```

- 응답 `result.json`에는 건수와 결과 값만 있다(계정 번호·이메일 없음). 본다: `result`가 `COMPLETE`, `exit_code`가 0 또는 10.
- `exit_code` 10은 기한 넘김 계정이 있다는 뜻이다. 함수 호출은 성공으로 끝나고 Overdue 경보가 잡는다. 10을 실패로 바꾸지 않은 것은 의도다.
- `exit_code` 11 또는 2는 호출이 Lambda 오류로 남는다(Errors 경보). 11은 확인하지 못한 계정이 있다는 뜻이고, 2는 설정 오류다.
- 로그 그룹 `/aws/lambda/dev-platform-withdrawal-check`에서 EMF 한 줄(`DevAI/DocumentHub`)과 `WithdrawalCheckCompleted`를 확인한다.
- 결과 파일과 로그를 공개 채널에 붙이지 않는다. 건수만 말한다.

## 4. 경보와 할 일

| 경보 | 뜻 | 할 일 |
|---|---|---|
| `dev-devai-withdrawal-check-errors` | 함수 오류(충돌·시간 초과·확인 미완료 11, 설정 2) | 로그에서 `RuntimeError` 코드만 확인한다(`CHECK_FAILED`, `TABLE_NOT_ALLOWED` 등). 권한 거부면 경계·정책을 본다. 같은 실패를 손으로 두 번 다시 돌리지 않는다. |
| `dev-devai-withdrawal-check-completed-missing` | 최근 26시간 동안 Completed 없음(실행 안 됨, 중간 실패, 시간 초과) | 일정·Errors 경보를 본다. 원인을 고치기 전에는 확인 결과가 없다고 본다. |
| `dev-devai-withdrawal-check-overdue` | 5일(120시간) 기한을 넘긴 탈퇴 계정 있음 | 건수만 보고 Owner에게 알린다. 계정 삭제 실행서로 처리한다. 이 도구는 지우지 않는다. |
| `dev-devai-withdrawal-check-unreadable` | 확인하지 못한 탈퇴 계정 있음 | 0건으로 세지 않는다. 원인(허브 행 모양, 상태 값, 시간 부족)을 로그의 건수로 좁힌다. |
| `dev-devai-withdrawal-check-due-soon` (정보) | 하루 안에 기한이 오는 계정 | 조치 없음. 다음 날 overdue가 되는지 본다. |

경보 기간의 근거:

- 실행은 매일 12:00 UTC에 고정 시각으로 한다(유연 구간 없음). 실행 한 번이 완료 지표 한 개를 남기고, 실행은 길어야 몇 분이다.
- 완료 없음(completed-missing): 1시간 기간 26개가 모두 "완료 없음"이어야 울린다(26 of 26, 데이터 없음 = 울림). 매일 한 번 실행되면 연속 26시간 안에는 항상 실행 시각(12:xx UTC)이 든다(26 > 24). 그래서 정상 일정은 거짓으로 울리지 않는다. 실행이 26시간 넘게 없을 때만 울린다.
- 기한 넘김·확인 불가·기한 임박: 1시간 기간, 최근 24개 중 하나라도 1 이상이면 울린다(1 of 24, 데이터 없음 = 울리지 않음). 실행이 끝난 시각(12:xx UTC) 안에서 바로 보인다. 날이 바뀌기를 기다리지 않는다.
- 결과 해석: 기한 넘김·확인 불가 경보는 실행 뒤 최대 24시간 동안 ALARM으로 남았다가 OK로 돌아간다. 다음 날 실행에서 같은 계정이 남아 있으면 다시 울린다.
- 빠른 신호는 Errors 경보다(실행이 충돌하거나 시간 초과하면 같은 시간 칸에서 보인다).
- 확인하지 못한 것(UNKNOWN, AWS 호출 금지): 평가 창(26개 평가, 약 26시간)이 CloudWatch의 평가 범위 한도 안에 드는지 문서로 확인하지 못했다. 상태가 ALARM으로 유지될 때 알림이 되풀이되는지도 확인하지 않았다(미확인). 켜기 전 시험 계정에서 확인한다.

재시도 영향: 자동 재시도는 0이다(함수 비동기 호출과 일정 모두). 재시도가 있어도 Errors는 Sum이고 Completed는 Sum이라 판정은 같다. Overdue·Unreadable·DueSoon은 Maximum이라 같은 값이 두 번 나와도 결과가 같다.

### 완료 없음 경보의 첫날 (completed-missing)

- 거짓 경보가 날 수 있는 경우: `completed-missing`은 데이터 없음을 "경보"로 센다(missing = breaching, 26칸 중 26칸). 켜는 시점 이전의 빈 칸도 평가에 들어갈 수 있다고 설계상 본다. 그래서 일정을 켜기 전에 3절 손 실행으로 Completed를 하나 남기는 것이 필수다. 순서: 손 실행 직후, 다음 12:00 UTC 전에 일정을 켠다. 손 실행 뒤 다음 예약 실행까지 24시간 안이므로 26시간 창을 채운다. 12:00 UTC를 넘겼으면 일정을 켜지 말고 손 실행을 다시 한 뒤 켠다.
- 빈 지표가 하루를 넘겼을 때: 26개 기간이 모두 "데이터 없음 = 경보"로 판정되는 동안 ALARM이 유지된다. 실행이 다시 Completed를 남기면 그 시간 칸부터 판정이 풀린다. 알림이 반복되는지는 확인하지 못했다(UNKNOWN, 위 4절).
- 켜는 날 거짓 경보: 이전 26칸에 Completed가 없으면 켜자마자 경보가 울릴 수 있다고 본다(위 설명). 그래서 켜기 직전 손 실행(3절) 한 번이 먼저이고 필수다. 이 설계 판단은 코드(`missing = breaching`, `evaluations = 26`)에서 나온 것이고, 켠 직후 CloudWatch가 기간 이전 칸을 어떻게 평가하는지는 AWS에서 확인하지 않았다(UNKNOWN). 손 실행 결과(`COMPLETE`, exit 0 또는 10)를 확인한 뒤에만 일정(`withdrawal_check_schedule_enabled`)을 켠다.
- 확인하지 못한 것(UNKNOWN): CloudWatch가 켠 직후 칸을 어떻게 평가하는지는 AWS에서 확인하지 않았다(AWS 호출 금지). 켜기 전 시험 계정 또는 손 실행 한 번으로 확인한다.
- 일정을 끄면 이 경보도 같은 스위치로 함께 사라진다.

## 4-1. 수동 1회의 한계

- 수동 1회와 2026-12-29 첫 자동 실행(3절)은 상태 표 Scan, 허브 표 모양 확인(DescribeTable), SSM 읽기를 실제 역할로 성공시켰다. 탈퇴 계정이 없어 허브 문서 Query는 실행되지 않았으므로 이 권한은 확인되지 않았다.
- 그래서 첫 탈퇴 계정이 생긴 날 결과(건수, 종료 코드, 확인하지 못한 계정 수)를 확인한다.
- 2026-12-29 12:00 UTC 첫 자동 실행: 호출 1, 오류 0, COMPLETE, 종료 코드 0, 상태 행 11, 탈퇴 0, 기한 초과 0, 읽지 못함 0, 실행 1.5초, 메모리 97MB. 허브 Query는 탈퇴 계정이 없어 실행되지 않았다(확인되지 않음).

## 5. 되돌리기

- 현재 적용 상태 주의: 함수 동시 실행 1과 일정 ENABLED는 모듈 코드에 고정돼 있어 입력값으로 맞출 수 없다. AWS에서 직접 멈췄다면, 다시 켜기로 정할 때까지 이 루트를 적용하지 않거나 코드 변경 PR을 먼저 낸다. 삭제를 막는 것은 로컬 도구 `scripts/dev-terraform`이다(이 루트는 CI 계획 대상이 아님).
- 계획 도구의 삭제 제한: CI 계획(`allow_destroy: 'false'`)과 로컬 계획 도구 모두 삭제가 생기면 멈춘다. 허용하려면 정확한 주소와 승인 번호(`--allow-delete-address <주소> --approval-ref <키>`)가 필요하다(`scripts/dev-terraform`). 아래 스위치 끄기는 모두 삭제를 만든다.
- 일정만 끈다: `withdrawal_check_schedule_enabled = false`. 삭제되는 것은 4개다(일정, 일정 역할, 일정 역할 정책, 완료 없음 경보). 함수와 나머지 경보는 남는다. 정확 주소 허용과 승인 번호가 있어야 적용된다.
- 함수까지 끈다: `withdrawal_check_schedule_enabled`와 `withdrawal_check_enabled`를 **함께** `false`로 바꾼다. 일정이 켜진 채 함수만 끄면 입력 검사에서 plan이 실패한다. 함수, 역할, 로그 그룹(로그가 함께 지워진다)과 경보가 지워지므로 삭제 주소를 정확히 허용해야 한다. 문서 허브 표와 상태 표는 건드리지 않는다.
- 권한 상한(`withdrawal_check_boundary_enabled`, `withdrawal_check_scheduler_boundary_enabled`)은 끄지 않는다. 끄면 prevent_destroy 때문에 plan이 실패한다. 상한은 함수가 꺼져 있으면 아무것도 허용하지 않는 빈 자리이므로 남겨 둔다.
- 삭제 0으로 멈추는 방법(긴급, Owner 승인 필요):
  - 허브 동시 실행 한도 0(`document-hub` `reserved_concurrency=0`): 허브 호출을 막는다. 이 점검 함수와는 별개다.
  - 점검 일정 비활성화 또는 점검 함수 동시 실행 0: AWS 직접 변경이다. 다음 계획에서 Terraform 값으로 되돌아갈 수 있으므로 멈춘 값에 맞는 Terraform 입력은 없다. 손으로 멈춘 뒤에는 다시 켜기로 정하기 전까지 이 루트를 적용하지 않는다.
  - 두 방법 모두 Owner 승인 뒤 실행한다. 이 실행서는 직접 변경을 권하지 않는다.
- 되돌려도 지워진 문서는 복구되지 않는다. 이 도구는 지우지 않으므로 되돌릴 데이터도 없다.

## 6. 권한 (읽기만)

| 대상 | 동작 | 조건 | 근거 |
|---|---|---|---|
| 상태 표 `dev-platform-account-status` | Scan | 속성 `accountId`, `accountStatus`, `withdrawnAt`만. 키는 `accountId` 하나다. | 도구의 `scan_status`(ProjectionExpression), 키는 `environments/dev/platform/dynamodb-platform.tf` |
| 허브 표 `dev-platform-document-hub` | DescribeTable | 조건 없음 | 도구의 `describe_table` 모양 확인 |
| 허브 표 | Query | 속성 `pk`, `sk`, `type`, `schemaVersion`, `status`만. 파티션 `ACCT#*`·`RL#*`만 | 도구의 `read_document_hub`(ProjectionExpression) |
| SSM | GetParameter | `/dev/platform/devai-grant/account-status-table` 하나 | 도구의 `trusted_status_name` |
| 로그 | CreateLogStream, PutLogEvents | 이 함수의 로그 그룹만 | 표준 |
| 일정 역할 | lambda:InvokeFunction | 이 함수 하나(한정자 없음) | 일정 |

- 와일드카드: `LeadingKeys`의 `ACCT#*`·`RL#*`만 쓴다. 계정 번호가 실행할 때 정해져 정확한 값을 적을 수 없다. 허브의 다른 파티션(글·카테고리 등)은 이 역할로 읽을 수 없다.
- 속성 제한 조건(`dynamodb:Attributes`)이 있는 문장마다 `Null dynamodb:Attributes = false`가 함께 있다. 투영 식(ProjectionExpression)을 보내지 않는 Scan·Query는 거부된다. 도구의 모든 Scan·Query는 투영을 보낸다(상태 표 Scan: `scan_status`, 허브 Query: `read_document_hub`, 둘 다 같은 파일의 `ProjectionExpression`). 이 조건이 없으면 투영 없는 Scan·Query가 허용되어 글 제목과 본문까지 읽을 수 있었다. 두 루트 시험이 이 조건을 확인한다.
- 쓰기 동작, 삭제, 표 관리, 다른 표, 다른 파라미터는 없다. `terraform test`가 쓰기 동작이 없음을 확인한다.
- `dynamodb:Select = SPECIFIC_ATTRIBUTES` 조건을 Scan·Query 문장에 `StringEquals`로 필수로 넣는다. 도구가 Scan·Query마다 `Select: SPECIFIC_ATTRIBUTES`를 보낸다(platform-services dev 코드 fd96cb3, 상태 표 `scan_status`, 허브 `read_document_hub`). GetItem에는 Select 인자가 없으므로 이 조건을 넣지 않는다. 속성은 `dynamodb:Attributes`로 좁힌다.
- 확인됨: 실제 역할로 상태 표 Scan이 성공했다(수동 1회와 첫 자동 실행). 미확인(NOT_RUN, AWS 호출 금지): 속성 제한 조건을 어긴 요청이 거절되는지. 아직 확인하지 않았다. 다음 점검 때 확인한다. 거부되면 Errors 경보가 울린다(안전한 쪽으로 실패).
- 경계(권한 상한)는 이 함수 전용이어야 한다. 허브 함수 경계를 재사용하지 않는다.

## 7. 로그와 개인정보

- 도구의 출력은 건수와 고정된 결과 값만 쓴다(`say`와 `publish`). 계정 번호, 문서 번호, 이메일, 예외 원문은 쓰지 않는다. 예외는 `CHECK_FAILED`로 바꾼다.
- Lambda가 남기는 `START`·`END`·`REPORT` 줄에는 계정 정보가 없다.
- 로그 보존 30일(`log_retention_days`의 기본값). 확인 결과는 건수뿐이라 보존 기간을 줄이는 이유는 없다.

## 8. 표 용량과 비용

- 상태 표는 온디맨드(`PAY_PER_REQUEST`)이고 키는 `accountId`다. 매일 Scan이 표 전체를 읽는다. 행 수와 행 크기를 이 저장소에 기록하지 않아 한 번 읽는 비용은 UNKNOWN이다. 행 수가 늘면 Scan 비용과 시간이 함께 늘어난다. 도구 자체도 전체를 메모리에 올린다(erasure 도구의 한계와 같다).
- 허브 Query는 탈퇴 계정 한 명당 파티션 4개를 읽는다. 계정 수에 비례하고 UNKNOWN이다.
- 예상 월 비용(서울 기준, 표준 경보 한 개당 월 0.10달러 — `docs/runbooks/dev-devai-alarms.md` 값):
  - 경보 5개(일정 켬) = 0.50달러. 경보 4개(일정 끔) = 0.40달러. 계정 전체 무료 경보 10개 안에 들어가면 0달러가 될 수 있다(다른 경보 수에 따라 달라진다, UNKNOWN).
  - 일정 역할, 함수 호출(한 달 약 30회), 로그 적재: 소액(UNKNOWN, 로그량 미측정).
  - 상태 표 Scan과 허브 Query 비용: UNKNOWN(위 두 항목).

## 9. 결정과 알려진 한계

- 결정(확정): 종료 코드 10(기한 넘긴 계정 있음)은 Lambda 실패로 올리지 않는다. 호출은 성공이고 Overdue 경보가 잡는다. 실패로 올리면 Errors 경보와 섞여 원인 구분이 어렵다.
- 기한 판정 자체(5일 = 120시간, 닫힘 표시 등)는 도구 쪽 계약이다. 이 실행서는 법률 확인 전 잠정값을 바꾸지 않는다.
- 경계 역할과 ZIP 빌드는 이 PR 밖이다. 켜기 전에 준비 표의 항목을 채운다.
- 자동 재시도 0이므로 일시 실패는 다음 날에야 다시 확인된다. Errors 경보가 울리면 손 실행으로 한 번 다시 확인할 수 있다(횟수 제한: 하루 한 번).
