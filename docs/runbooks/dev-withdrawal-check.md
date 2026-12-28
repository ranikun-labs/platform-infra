# DEV 탈퇴 계정 문서 기한 확인 실행서 (RPL-633)

탈퇴한 계정의 문서가 7일 안에 지워졌는지 매일 한 번 확인하고, 기한을 넘기거나 확인하지 못한 계정이 있으면 경보를 보낸다.
확인 도구는 읽기만 한다. 지우거나 고치지 않는다. 지워야 할 계정은 [계정 삭제 실행서](dev-ai-account-erasure.md)의 절차로 사람이 처리한다.

- 코드: `environments/dev/document-hub/withdrawal-check.tf`(스위치·입력), `modules/withdrawal-check/`(역할·함수·일정·경보)
- 확인 도구: platform-services `scripts/dev_ai_withdrawal_deadline_check.py`(상태 표와 허브를 읽는 부분은 `dev_ai_account_erasure.py`를 가져다 쓴다)
- 현재 상태: 코드만 준비됨. 적용은 Owner 승인 뒤에만 한다. 기본값은 꺼짐이고, 꺼진 상태에서 만들어지는 자원은 0개다(`terraform test`로 확인).

## 1. 켜기 전 준비 (모두 끝나야 켠다)

| 항목 | 확인 방법 | 없으면 |
|---|---|---|
| 권한 상한 두 개(`/dev-boundary/dev-platform-withdrawal-check`, `.../dev-platform-withdrawal-check-scheduler`) | release-boundaries 루트(`withdrawal-check-boundary.tf`)를 관리자가 로컬에서 적용해 만든다. 내용은 공용 모듈 `modules/withdrawal-check-policy`에서 온다 | 켜지 않는다. 입력 `withdrawal_check_permissions_boundary_arn`과 `withdrawal_check_scheduler_permissions_boundary_arn`은 필수다 |
| 배포 ZIP | 두 스크립트가 ZIP 최상위에 평평하게 들어 있는지 확인. S3 버킷·키·객체 버전·base64 SHA-256 확인 | 켜지 않는다. 네 입력 모두 필수다 |
| SSM 값 | `/dev/platform/devai-grant/account-status-table` 값이 `dev-platform-account-status`인지 확인. 이 파라미터는 platform 루트의 devai-grant 스위치가 켜져 있어야 생긴다 | 도구가 시작하지 않는다(설정 오류, 종료 코드 2) |
| 동시 실행 예약 | 계정의 예약되지 않은 동시 실행 풀이 예약 1개를 뺀 뒤에도 Lambda 최소치를 지키는지 확인 | apply가 막힌다. 결과는 UNKNOWN(이 저장소에서 확인하지 않았다) |
| 경보 통로 | `alarm_topic_arns`가 `dev-devai-` 접두사의 주제를 가리키는지 확인 | 경보가 아무에게도 가지 않는다(plan 경고) |

ZIP 진입점 계약:

- 핸들러 문자열: `dev_ai_withdrawal_deadline_check.handler`(파일 이름 `dev_ai_withdrawal_deadline_check.py`, 함수 `handler(event, context)`).
- 두 파일은 같은 폴더(ZIP 최상위)에 있어야 한다. 확인 도구는 `import dev_ai_account_erasure as erase`로 같은 폴더의 파일을 가져온다. 하위 폴더에 넣으면 import가 실패하고 `CHECK_FAILED`로 끝난다.
- 런타임은 `python3.13`으로 정했다. boto3는 Lambda 런타임에 들어 있어 ZIP에 넣지 않는다. 런타임 지원 기간은 apply 전에 확인한다(UNKNOWN).

## 2. 켜는 순서

1. 준비 표를 모두 채운다. ZIP 버전·해시를 PR 본문에 적는다(코드에는 고정하지 않는다).
2. 권한 상한을 만든다(Owner Gate, 관리자 로컬 apply, CI는 이 루트를 적용하지 않는다). `environments/dev/release-boundaries`에서 `withdrawal_check_boundary_enabled = true`와 `withdrawal_check_scheduler_boundary_enabled = true`로 apply한다. 두 상한은 `prevent_destroy`다.
3. 출력 `withdrawal_check_boundary_arn`을 `environments/dev/document-hub`의 `withdrawal_check_permissions_boundary_arn`에, 출력 `withdrawal_check_scheduler_boundary_arn`을 `withdrawal_check_scheduler_permissions_boundary_arn`에 넣는다.
4. `withdrawal_check_enabled = true`만 켜서 apply한다(document-hub 루트). 일정은 아직 없다. Owner 승인 필요.
5. 첫 실행을 손으로 한다(아래 3절). 결과 확인 뒤에만 다음 단계로 간다.
6. `withdrawal_check_schedule_enabled = true`로 apply한다. 매일 12:00 UTC(한국 시간 21:00)에 실행된다. 켜는 날의 규칙은 아래 "완료 없음 경보의 첫날"을 따른다.
7. 첫 예약 실행 뒤 Completed 지표와 로그 한 줄을 확인한다.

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
| `dev-devai-withdrawal-check-completed-missing` | 하루 동안 Completed 없음(실행 안 됨, 중간 실패, 시간 초과) | 일정·Errors 경보를 본다. 원인을 고치기 전에는 확인 결과가 없다고 본다. |
| `dev-devai-withdrawal-check-overdue` | 7일 기한을 넘긴 탈퇴 계정 있음 | 건수만 보고 Owner에게 알린다. 계정 삭제 실행서로 처리한다. 이 도구는 지우지 않는다. |
| `dev-devai-withdrawal-check-unreadable` | 확인하지 못한 탈퇴 계정 있음 | 0건으로 세지 않는다. 원인(허브 행 모양, 상태 값, 시간 부족)을 로그의 건수로 좁힌다. |
| `dev-devai-withdrawal-check-due-soon` (정보) | 하루 안에 기한이 오는 계정 | 조치 없음. 다음 날 overdue가 되는지 본다. |

경보 기간의 근거: 실행은 매일 12:00 UTC에 고정 시각으로 한다(유연 구간 없음). 평가 기간은 UTC 하루(86400초)다. 실행 한 번이 하루 기간 한 칸에 정확히 들어가고, 실행과 기간 경계 사이는 12시간이라 실행이 늦어져도 다음 기간으로 넘어가지 않는다. 결과 경보는 하루 기간이 끝나는 UTC 00:00(한국 시간 09:00)에 판정되므로, 문제는 실행 뒤 약 12시간 안에 보인다. 빠른 신호는 Errors 경보다.

재시도 영향: 자동 재시도는 0이다(함수 비동기 호출과 일정 모두). 재시도가 있어도 Errors는 Sum이고 Completed는 Sum이라 판정은 같다. Overdue·Unreadable·DueSoon은 Maximum이라 같은 값이 두 번 나와도 결과가 같다.

### 완료 없음 경보의 첫날 (completed-missing)

- 거짓 경보가 날 수 있는 경우: 일정을 12:00 UTC 뒤에 켜면, 켠 날의 UTC 하루 기간 안에 예약 실행이 없다. 그 기간이 끝나는 00:00 UTC에 "데이터 없음 = 경보"로 판정되어 한 번 울릴 수 있다. 설계 규칙으로 막는다: 일정은 12:00 UTC 전에 켜거나, 켠 날 손 실행(3절)으로 같은 기간에 Completed를 하나 남긴다.
- 빈 지표가 하루를 넘겼을 때: 기간마다 "데이터 없음 = 경보"로 판정되므로 경보 상태는 실행이 다시 Completed를 남긴 기간이 판정될 때까지 ALARM으로 남는다. 알림은 상태가 바뀔 때 가는 것이 기본이라 날마다 같은 알림이 반복되지는 않는다고 본다.
- 확인하지 못한 것(UNKNOWN): CloudWatch가 켠 직후 기간을 어떻게 평가하는지, 빈 기간 알림이 반복되는지는 AWS에서 확인하지 않았다(AWS 호출 금지). 켜기 전 시험 계정 또는 손 실행 한 번으로 확인한다.
- 일정을 끄면 이 경보도 같은 스위치로 함께 사라진다.

## 5. 되돌리기

- 일정만 끈다: `withdrawal_check_schedule_enabled = false`로 apply. 일정과 일정 역할이 지워진다. 함수와 경보는 남는다.
- 함수까지 끈다: `withdrawal_check_enabled = false`로 apply. 함수, 역할, 로그 그룹(로그가 함께 지워진다)과 경보가 지워진다. 문서 허브 표와 상태 표는 건드리지 않는다.
- 실행만 막는다: 콘솔에서 함수 동시 실행을 0으로 두면 호출이 전부 막힌다. 긴급할 때 쓴다. 이후 plan에서 값이 되돌아가는지 확인한다.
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
- 쓰기 동작, 삭제, 표 관리, 다른 표, 다른 파라미터는 없다. `terraform test`가 쓰기 동작이 없음을 확인한다.
- `dynamodb:Select` 조건은 쓰지 않는다. 도구가 Scan에 `Select`를 넘기지 않아 이 조건을 넣으면 모든 Scan이 거부된다. 대신 `dynamodb:Attributes`로 속성을 좁힌다.
- 미확인: 이 속성 조건이 Scan의 ProjectionExpression에 실제로 적용되는지는 AWS에서 확인하지 않았다(NOT_RUN, AWS 호출 금지). 켜기 전에 시험 계정 또는 IAM 정책 시뮬레이터로 확인한다. 거부되면 Errors 경보가 울린다(안전한 쪽으로 실패).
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
- 기한 판정 자체(7일, 닫힘 표시 등)는 도구 쪽 계약이다. 이 실행서는 법률 확인 전 잠정값을 바꾸지 않는다.
- 경계 역할과 ZIP 빌드는 이 PR 밖이다. 켜기 전에 준비 표의 항목을 채운다.
- 자동 재시도 0이므로 일시 실패는 다음 날에야 다시 확인된다. Errors 경보가 울리면 손 실행으로 한 번 다시 확인할 수 있다(횟수 제한: 하루 한 번).
