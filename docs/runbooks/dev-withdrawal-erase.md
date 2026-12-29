# Dev AI 탈퇴 문서 자동 삭제 실행서 (RPL-633)

상태: 코드와 시험만 있다. **AWS 적용, 권한 상한 적용, 실제 삭제, 일정 켜기는 아직 승인 전이다.** 기본값은 모두 꺼짐이다.

## 0. 무엇을 하나

탈퇴한 계정의 Dev AI 문서 허브 행(`ACCT#*`, `RL#*`)을 지운다. 삭제 대상은 탈퇴 계정의 문서 허브 행뿐이다. 가입 정보, 계정 상태 행, 다른 제품 데이터는 지우지 않는다.

날짜 계산 (Owner 목표 원문, Product 전달): "5일 이내 삭제 완료를 기본 목표로 한다. 6~7일째 재시도는 법적 파기 기한 초과를 허용하는 계약이 아니다. 필요한 경우 최초 삭제 시점을 앞당긴다."
- 기준 시각은 `withdrawnAt`이다.
- 시작: `withdrawnAt` + 24시간 뒤의 첫 정기 실행부터 지운다 (변수 `start_after_hours` = 24, 정확히 24만 허용).
- 기한: `withdrawnAt` + 120시간 기본값 (변수 `deadline_hours`, 허용 96~120). 기한 시각의 실행은 제외된다.
- 정기 실행은 매일 11:00 UTC 한 번이다. 시작부터 기한까지 96시간 구간에는 11:00 UTC 실행이 정확히 4번 들어간다. 첫 실행은 시작 뒤 첫 11:00 UTC이므로 24~48시간 사이에 있다. 마지막 실행은 기한 직전 최대 1시간 안에 올 수 있다.
- 계정 수는 1회 10계정(변수 `batch_size` = 10, 허용 1~10). 기한 전 실행 4번이면 같은 날 묶음 최대 40계정이다.
- 환경 변수 이름(`DEV_AI_HUB_ERASE_START_HOURS`, `DEV_AI_HUB_ERASE_DEADLINE_HOURS`, `DEV_AI_HUB_ERASE_BATCH_SIZE`)과 실행 스위치(`DEV_AI_WITHDRAWAL_HUB_ERASE_MODE=EXECUTE_V1`)는 platform-services PR 256 도구 코드와 같다. 거절 코드는 CONFIG_NOT_INTEGER, DEADLINE_OUT_OF_RANGE, START_NOT_CONTRACT_VALUE, CAP_OUT_OF_RANGE다.
- 4번 모두 실패하면 기한을 넘긴다. 그래서 §9의 하루 1회·2회 비교를 Owner가 본다.

삭제 도구는 platform-services의 `dev_ai_withdrawal_hub_erase.py`다. platform-services PR 256이 dev에 병합됐다(dev 5948e7c14cf076ffbee8f212d7f095232643bd5e). 재생성 ZIP 해시가 검수값과 일치했다. S3 업로드 전에 해시를 다시 확인한다.

구성:
- 함수 `dev-platform-withdrawal-hub-erase` (Python 3.13, 256 MB, 900 초, 동시 실행 1, 비동기·일정 재시도 0, 로그 60일).
- 매일 11:00 UTC (한국 시간 20:00). 일정이 켜졌을 때만 돈다.
- 기본 모드 `preview`는 개수만 세고 지우지 않는다. `execute`로 바꿔야 실제로 지운다.
- 권한: `modules/withdrawal-erase-policy` 한 곳에 정의한다. 역할 정책과 권한 상한이 같은 문장을 쓴다.
- 경보 8개(일정을 켠 경우; 끈 경우 하트비트 제외 7개): 함수 오류(`errors`), 기한 임박(`WithdrawalHubEraseDeadlineNear` ≥ 1), 기한 초과(`WithdrawalHubEraseDeadlineExceeded` ≥ 1), 백로그(`WithdrawalHubEraseBacklog` > 10), 설정 거부(`WithdrawalHubEraseConfigRejected` ≥ 1), 실패(`WithdrawalHubEraseFailed` ≥ 1), 읽기 불가(`WithdrawalHubEraseUnreadable` ≥ 1), 하트비트 없음(`WithdrawalHubEraseHeartbeat`, 26시간, 데이터 없음 = 이상). 알림은 기존 `dev-devai-alerts` 주제를 쓴다.
- 경보 비용 (AWS 경보 개당 월 0.10달러 기준, 가정): 8개면 월 약 0.80달러, 일정을 끄면 7개 0.70달러. 이 계산은 가정이며 AWS 요금표는 미확인이다.
- 계획 추가 건수 (이 PR, 일정 켬 기준): 함수 1, 역할 2, 역할 정책 2~3, 로그 그룹 1, 일정 1, 일정 역할·정책 2, 경보 8. 실제 계획 수치는 AWS 계획 전까지 NOT_RUN이다.
- 정기 실행 중복 방지 (코드 확인): 예약 동시 실행 1(`reserved_concurrent_executions = 1`), 비동기 최대 재시도 0(`maximum_retry_attempts = 0`), Scheduler 재시도 0. 앞 실행이 도는 중 두 번째 호출은 동시 실행 상한에서 거절되고 재시도 없이 버려진다. 이 경로는 AWS에서 미확인이다.
- 제한 시간: 함수 900초 고정(시험 `erase_timeout_is_900_seconds`). 도구는 남은 시간 120초 미만이면 새 계정을 시작하지 않는다.

## 1. 승인 지점 4개

| 번호 | 무엇을 | 누가 | 승인 전 확인 |
|---|---|---|---|
| 1 | 권한 상한 두 개 적용 (`release-boundaries`, 함수용 1 + 일정용 1) | Owner, 관리자 로컬 적용 | 계획 **추가 2 · 변경 0 · 삭제 0** |
| 2 | ZIP 업로드 (`dev-lambda/document-hub/<커밋>/<sha256>.zip`) | Owner 승인 뒤 릴리스 경로 | 해시가 검수된 빌드와 같은지 |
| 3 | 문서 허브 루트 적용 (함수·역할·경보, 기본 `preview`) | Owner | 허브 동시 실행 한도 10은 이미 적용됐다. 이번 계획은 **허브 변경 0, 삭제 0**이어야 한다 |
| 4 | `execute` 전환과 일정 켜기 | Owner, 첫 `preview` 실행 결과 확인 뒤 | 아래 §7의 필수 조건 4개(1~4번) 모두 충족. 기한 임박·기한 초과·백로그 경보가 조용한지 |

이번 승인 범위에 포함되지 않는 것: 실제 문서 삭제 실행, 문서 허브 웹 공개 경로 적용, Claude 실제 호출 활성화.

## 2. 켜는 순서

1. 권한 상한 두 개를 관리자가 로컬에서 적용한다 (`environments/dev/release-boundaries`, `withdrawal_erase_boundary_enabled = true`, `withdrawal_erase_scheduler_boundary_enabled = true`). CI는 이 루트를 적용하지 않는다.
2. 출력 `withdrawal_erase_boundary_arn`과 `withdrawal_erase_scheduler_boundary_arn`을 `environments/dev/document-hub`의 `withdrawal_erase_permissions_boundary_arn`, `withdrawal_erase_scheduler_permissions_boundary_arn`에 넣는다.
3. 검수된 ZIP을 S3에 올리기 전에(S3 업로드 전) 같은 HEAD에서 묶음 명령을 다시 돌려 세 해시를 확인한다. 올린 뒤 버전과 base64 SHA-256을 확정한다. 네 값을 모두 넣는다. 도구 고정값: PR 256 검수 HEAD(커밋 SHA는 rebase 병합 뒤 바뀔 수 있음, 고정 기준은 아래 두 해시) `42e2c7fc5f1970fce761e087676b39258921c2da`, 묶음 SHA-256 `2fa6c7cddc9895cbcf2f0b532463b1ed09d3e96f8f501976b7e6a0bea1a71ffa`, source_code_hash `L6bHzdyYlcvPLwtTJGOx7QnT6W+PUBl2t+agvqGnH/o=`. 문서화된 묶음 명령을 같은 HEAD에서 다시 돌려 세 값이 일치함을 확인했다. 적용 전 조건: 병합된 dev에서 묶음을 다시 만들어 SHA-256과 source_code_hash가 위 값과 같은지 확인한다. 다르면 적용하지 않는다.
4. `withdrawal_erase_enabled = true`만 켜고 적용한다. 모드는 `preview`, 일정은 끈다. 승인 번호는 넣지 않는다.
5. 함수를 손으로 한 번 실행한다 (§6의 명령). 결과의 개수와 오류를 확인한다. 쓰기는 없다.
6. §7의 필수 조건 4개가 모두 확인되고 Owner가 승인 번호를 주면 `withdrawal_erase_mode = "execute"`와 `withdrawal_erase_execute_approval_id`를 넣는다. 이때 환경 변수와 역할 정책(쓰기 권한 3개)이 함께 바뀌므로 적용은 정책 변경으로 보인다.
7. 마지막으로 `withdrawal_erase_schedule_enabled = true`로 일정을 켠다. 켜는 날에는 26시간 완료 경보가 울릴 수 있으므로 첫날 로그를 직접 확인한다.

## 3. 멈추는 방법

- 삭제만 멈추기 (급할 때 먼저): `withdrawal_erase_mode = "preview"`로 되돌린다. 환경 변수가 바뀌고 역할 정책에서 쓰기 권한 3개가 빠진다. 자원 추가·삭제는 없다. 승인 번호 입력은 preview에서 필요 없다.
- 일정 끄기: `withdrawal_erase_schedule_enabled = false`는 일정, 일정 역할, 일정 정책, 완료 경보 4개를 계획에서 지운다. 이 삭제는 `scripts/dev-terraform`의 삭제 검사에 막힌다. 그래서 일정만 따로 끄는 것은 급할 때의 방법이 아니다.
- 함수를 끌 때는 일정과 함수를 같은 적용에서 함께 끈다. 일정이 켜진 채 함수만 끌 수 없다.
- 함수 전체 끄기: `withdrawal_erase_enabled = false`로 적용하면 함수, 역할, 경보, 일정이 계획에서 삭제된다. 실제로 이 삭제를 막는 것은 `scripts/dev-terraform`의 삭제 검사다. 권한 상한은 `release-boundaries` 루트에 있어 이 스위치로 지워지지 않는다. 상한을 지우는 것은 Owner 별도 승인이다(`prevent_destroy`).
- 긴급 정지: 함수 동시 실행을 0으로 두면 새 실행이 막힌다. 이 경로는 검증되지 않았다 (UNKNOWN).

## 4. 처리량 (한 번 실행 기준, 도구 확인 전 계산)

| 항목 | 값 | 근거 |
|---|---|---|
| 한 번 실행 처리 가능 수 | **최대 10계정** | 작업 지시 M2. 도구 쪽 상한이며 이 저장소에서 확인하지 않았다(UNKNOWN). |
| 기한 전 실행 횟수 | 기본값(시작 24h·기한 120h)에서 **4번**, 도구 최소 **3번** 보장 | 매일 11:00 UTC 한 번. 시작부터 기한까지 96시간 구간 |
| 같은 날 묶음 최대 | **40계정** = 10 × 4번 | 4번 모두 처리 가능할 때의 합 |
| 11계정 이상 같은 날 | 나머지는 다음 날 처리 | 10 초과를 전부 거부하지 않는다 (도구 요구 조건 R-a) |
| 41계정 이상 같은 날 | 일부가 기한을 넘긴다 | 백로그 경보(10 초과)를 보고 사람이 같은 날 수동 실행을 추가한다 (§6) |
| 허브 표 쓰기 상한 | **500 요청 단위/초** (적용값, `max_write_request_units`) | 적용 계획의 저장된 입력 확인. 코드에는 기본값이 없고 Owner 값이다. |
| 허브 표 읽기 상한 | 300 요청 단위/초 | 같은 적용 입력 |
| 한 실행의 시간 | 900초 | 함수 시간 제한 |

계산 메모:
- 쓰기 상한 500/초에서 900초 동안 최대 약 450,000 요청 단위다. 앱 트래픽이 있으면 이보다 적다.
- 제한 오류 대기 상한은 도구 기본 15분이다. 함수 시간 제한 15분과 같아서, 대기가 길면 실행이 시간 안에 끝나지 않는다. 그래서 남은 시간이 부족하면 새 계정을 시작하지 않는다 (R-b).
- 계정 하나가 쓰는 요청 단위 수는 확인하지 않았다(UNKNOWN). 10계정 상한이 쓰기 상한 안에 드는지 실제 시험으로 확인한다.

## 5. 경보별 할 일

| 경보 | 뜻 | 할 일 |
|---|---|---|
| 함수 오류 (`errors`) | 충돌, 시간 초과, 끝나지 않은 실행 | 로그에서 원인을 확인하고 고친다. 자동 실행은 0건이 될 때까지 매일 계속한다. 같은 날 수동 실행은 §6에서 한 번까지만. 3번 실패로 멈추지 않는다. |
| 기한 임박 (`deadline-near`, 지표 WithdrawalHubEraseDeadlineNear) | 아직 지우지 않은 탈퇴 계정이 기한까지 48시간 이내 (§5 기준) | 같은 날 수동 실행을 한 번 추가한다 (§6). 여전히 남으면 Owner에게 알린다. |
| 기한 초과 (`deadline-exceeded`, 지표 WithdrawalHubEraseDeadlineExceeded) | 기한을 넘긴 탈퇴 계정이 있다. 도구는 계속 지운다 | Owner에게 즉시 알린다. 지우기는 멈추지 않는다. |
| 백로그 (`backlog`, 지표 WithdrawalHubEraseBacklog) | 한 번 실행 상한(10)을 넘는 계정이 남았다 | 같은 날 수동 실행을 추가한다 (§6). 원래 대량 탈퇴 지표는 도구가 내지 않아 대체했다. |
| 설정 거부 (`config-rejected`, 지표 WithdrawalHubEraseConfigRejected) | 시작·기한·1회 계정 수 값이 도구 규칙에 맞지 않다 | 값을 고친 뒤 다시 적용한다. |
| 하트비트 없음 (`heartbeat`, 지표 WithdrawalHubEraseHeartbeat) | 26시간 동안 완료 신호가 없다. 데이터가 없는 것도 이상으로 본다 | 일정과 함수 상태를 확인한다. 지표 이름 오타도 이 경보로 드러난다. |
| 실패 (`failed`, 지표 WithdrawalHubEraseFailed) | 계정 지우기가 끝나지 않은 실행이 있다 | 실패 개수와 결과 코드를 확인하고 원인을 고친다. 자동 실행은 계속된다. |
| 읽기 불가 (`unreadable`, 지표 WithdrawalHubEraseUnreadable) | 상태 표나 허브 표의 행을 읽지 못했다 | 표 권한과 행 형식을 확인한다. 그 계정은 건너뛰고 다음 날 다시 본다. |

경보 평가 창: 기한 임박은 1시간 창 12개 중 1개 이상, 기한 초과는 1개 중 1개, 백로그는 12개 중 1개 이상(10 초과), 하트비트는 26시간 동안 신호가 없으면 울린다. 매일 다시 울리는 것은 설계상 기대이며 AWS에서 미확인이다. OK 알림은 삭제 완료가 아니다. 완료는 실행 결과의 개수와 완료 기록으로만 확인한다.

OK 알림은 삭제 완료가 아니다. 완료는 실행 결과의 개수와 완료 기록으로만 확인한다.
기한 임박 기준: 기한까지 48시간 이하 남은 미삭제 계정이 있으면 임박이다 (도구 NEAR_SECONDS = 2일, platform-services PR 256 42e2c7fc).
기한을 넘겨 지운 날: DeadlineExceeded 1과 함께 함수가 오류로 끝나 errors 경보도 같이 울릴 수 있다. 다음 날에는 정상으로 돌아온다. 도구는 기한이 지난 계정도 계속 지운다.
로그에는 계정 번호를 남기지 않는다. 확인은 개수와 결과 코드로만 한다.

## 6. 수동 실행 (읽기 전용 확인 또는 같은 날 추가 실행)

```
AWS_MAX_ATTEMPTS=1 aws lambda invoke --function-name dev-platform-withdrawal-hub-erase --payload '{}' --cli-read-timeout 0 --cli-binary-format raw-in-base64-out result.json
```

- `AWS_MAX_ATTEMPTS=1`: 자동 재시도를 막아 같은 실행이 두 번 돌지 않게 한다.
- `--cli-read-timeout 0`: 함수가 끝날 때까지 응답을 기다린다. 기본 읽기 시간 제한이 실행을 끊지 않게 한다.
- `--cli-binary-format raw-in-base64-out`: 빈 입력을 그대로 보낸다.
- 수동 실행은 완료 기록을 남기므로 26시간 완료 경보의 시계를 다시 시작한다. 같은 날 한 번보다 많이 돌리지 않는다.
- `preview` 상태에서 먼저 실행하고 결과의 개수를 확인한다.
- 같은 요청 번호로 수동 재실행하는 방법(payload로 넘길지 등)은 도구 구현 때 정할 항목이다. 이 실행서는 아직 정하지 않았다 (UNKNOWN).

## 7. execute 전환 전 필수 조건 (하나라도 없으면 execute 금지)

1. **DEV 시험 계정에서 실제 삭제와 0건 확인** (계약 §12.2 9번). 시험 계정 문서를 실제로 지우고, 강한 일관 읽기로 0건과 표시 0건을 확인한다. 이 확인이 없으면 execute는 실제 이용자 데이터에 대해 검증되지 않은 상태다.
2. **삭제 증거 확인**: 자동 실행은 계정별 대장 파일을 쓰지 않는다. 증거는 계약이 정한 실행 결과와 지표다. 계약 개정(harness-foundation-docs PR 281)과 도구(platform-services PR 256)가 맞는지 확인한다.
3. **복원 도구 확인**: 복원 도구(`dev_ai_account_restore_redelete.py`)는 상태 표가 WITHDRAWN인 계정도 다시 지운다. 이 경로가 자동 삭제 계약과 같은지 확인한다.
4. **계정마다 삭제 직전 확인**: 탈퇴 상태와 `withdrawnAt`을 강한 일관 읽기로 다시 확인한다. 상태 확인과 허브 닫기(사용량 행 CLOSED)를 한 거래로 묶고, 그 거래가 성공한 뒤에만 허브 행을 지운다. 확인이 어긋나면 그 계정을 건너뛴다. 이 조건이 없으면 execute 금지.

승인 번호: execute에는 Owner의 승인 번호(`withdrawal_erase_execute_approval_id`)가 필요하다. 승인 번호는 실수 방지용이다. 승인을 증명하지 않는다. 쓰기 권한은 실행 스위치가 켜졌을 때만 정책에 들어가므로 실행을 켜는 적용이 권한 변경으로 보인다. include_late 스위치는 없다. 기한을 넘긴 계정도 계속 지우고 기한 초과 경보로 알린다. 멈추면 기한 위반이 길어지기 때문이다.

## 8. 도구 요구 조건 (자동 삭제 도구가 지켜야 할 것)

- R-a: 한 번 실행에서 10계정을 넘으면 전부 거부하지 않는다. 10계정만 처리하고 나머지는 다음 날로 넘긴다.
- R-b: 남은 시간이 부족하면 새 계정을 시작하지 않는다. 제한 오류 대기가 함수 시간 제한을 넘기지 않게 한다.
- R-c: 자동 실행은 계정별 대장 파일을 쓰지 않는다. 증거는 계약이 정한 실행 결과와 지표다. 사용량 행을 CLOSED로 바꾼 뒤 지운다 (계약 §10.2 단계 1·4).
- R-d: 같은 요청 번호로 재실행하면 이미 지운 항목은 성공으로 본다. 실패가 계속되면 자동 실행은 매일 계속하고 사람은 원인을 고친다 (계약 §10.2 규칙 3·4).
- R-e: 기한 위험 지표는 함수가 실패로 멈춘 날에도 낸다 (계약 요구). 실패 날에 지표가 나오지 않으면 경보가 울리지 않는다.
- R-f: 쓰기 상한 500 요청 단위/초를 넘기면 제한 오류 대기로 처리한다. 대기는 R-b의 시간 규칙을 따른다.
- R-g: 계정 번호, 문서 번호, 제목, 본문을 로그에 남기지 않는다.
- R-h: 계정마다 삭제 직전에 탈퇴 상태와 `withdrawnAt`을 강한 일관 읽기로 확인하고, 허브 닫기는 그 확인과 한 거래로 한다 (§7의 4번). 확인이 어긋나면 그 계정을 건너뛴다. 정책은 이 거래에 필요한 `ConditionCheckItem`(상태 행)과 `UpdateItem`·`DeleteItem`(허브 행)을 이미 허용한다. 거래 동작은 도구 구현 때 시험한다.

## 9. 기한과 한계

- 시작은 정확히 24시간, 기한은 96~120시간(기본 120, 5일)이 Owner 목표다. 계약 개정 PR 281은 병합됐다(6695aeadb7dad8c531d201a52db83d2d377a1312). 병합은 발효나 삭제 켜기 승인이 아니다. 더 짧은 법적 기한이 확인되면 Product 계약에 따라 시작 시점을 앞당긴다.
- 하루 1회와 2회 비교 (추천 1개: 하루 2회, 11:00·23:00 UTC): 1회는 기한 전 실행이 4번뿐이라 마지막 실행이 기한 직전에 올 수 있고, 실패 재시도 여지가 없다. 2회는 8번 기회를 주며 마지막 실행 여유가 크다. 비용은 일정 식과 경보 평가 수를 다시 계산하고 별도 계획을 받는 것이다. 이 PR에는 적용하지 않았다.
- 기존 탈퇴 확인 함수의 기한 값은 설정이 아니라 코드 상수다. platform-services `scripts/dev_ai_withdrawal_deadline_check.py` 46행 `DEADLINE_SECONDS = 7 * erase.DAY`, 47행 `SOON_SECONDS = erase.DAY`(due-soon은 기한 1일 전). 같은 값이 고정 커밋 204d209f에도 있다. 인프라의 `modules/withdrawal-check/main.tf` 189~203행 설명 문구는 "7일"이다. 5일로 맞추려면 이 상수 두 곳과 설명을 바꾼다 (이번 작업에서는 바꾸지 않음). 새 확인 도구는 120시간 기준이고 AWS 반영은 별도 적용이다. 반영 전까지 운영 중인 확인 함수는 7일 기준이다.
- 백업 보존: 운영 표의 PITR은 35일로 설정돼 있다. 되돌릴 수 있는 구간은 표를 만든 시점(2026-12-28 08:30Z)부터 시작하므로 지금은 약 1일이다. 35일 구간이 쌓이기 전에는 그 밖의 복원 근거가 없다. 복원 전용 실행서의 "백업 35일" 확인은 설정이 아니라 되돌릴 수 있는 구간을 본다.
- 지움 표시 40일 TTL은 운영 표에서 켜져 있다. 복원 때는 옛 표의 TTL을 끄는 단계가 필요하다(복원 실행서 R1, Owner 결정 전).
- 자동 재시도가 없다. 실패한 날은 다음 날 같은 확인을 다시 한다. 기한을 넘기는 계정이 생기면 기한 위험 경보가 먼저 울린다.
- 26시간 경보 주기와 실제 경보 발송 시각은 검증되지 않았다 (UNKNOWN). 첫 실행 뒤 확인한다.
- 이 루트의 시험은 모의 공급자로 계획만 본다. 실제 AWS 계획과 적용 결과는 NOT_RUN이다.


## 10. 한계 (E4)

- 동시 실행에 막힌 호출은 Lambda가 60초 안에 짧게 재시도한 뒤 버린다. 그날 처리량이 줄 수 있다.
- 실행 도중(최대 15분)에 기한을 넘겨 지운 계정은 DeadlineExceeded에 잡히지 않는다. 이 경우는 알려진 한계다 (UNKNOWN: 지표로 잡는 방법 미정).