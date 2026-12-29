# Dev AI 탈퇴 문서 자동 삭제 실행서 (RPL-633)

상태: 코드와 시험만 있다. **AWS 적용, 권한 상한 적용, 실제 삭제, 일정 켜기는 아직 승인 전이다.** 기본값은 모두 꺼짐이다.

## 0. 무엇을 하나

탈퇴한 계정의 Dev AI 문서 허브 행(`ACCT#*`, `RL#*`)을 지운다. 계약(document-hub-contract §10.2, DEC-229, 83e64f4c)의 날짜 계산은 다음과 같다. 탈퇴한 날을 1일째로 센다. 첫 삭제 실행은 `withdrawnAt` + 4×24시간 뒤(5일째) 첫 일일 실행부터다. 기한은 `withdrawnAt` + 7×24시간이다. 5·6·7일째 실행은 모두 기한 안의 시도다. 5일째 실행이 정상이고 6~7일째는 재시도 여유다.
삭제 대상은 문서 허브 표의 탈퇴 계정 행뿐이다. 가입 정보, 다른 제품 데이터, 계정 상태 표는 건드리지 않는다.
삭제 도구는 platform-services의 `dev_ai_withdrawal_hub_erase.py`다(아직 고정 커밋에 없다. 빌드 전에 확인한다).

구성:
- 함수 `dev-platform-withdrawal-hub-erase` (Python 3.13, 256 MB, 900 초, 동시 실행 1, 비동기·일정 재시도 0, 로그 60일)
- 매일 11:00 UTC (한국 시간 20:00), 일정이 켜졌을 때만
- 기본 모드 `preview`: 개수만 세고 지우지 않는다. `execute`로 바꿔야 실제로 지운다.
- 권한: `modules/withdrawal-erase-policy`에 한 번만 정의하고, 역할 정책과 권한 상한이 같은 문장을 쓴다.
- 경보 4개: 함수 오류, 기한 위험 (`WithdrawalEraseAtRiskAccounts` ≥ 1), 대량 탈퇴 (`WithdrawalsLast24Hours` > 10), 26시간 완료 없음 (`WithdrawalEraseCompleted`, 일정이 켜졌을 때만). 알림은 기존 `dev-devai-alerts` 주제를 쓴다.

## 1. 승인 지점 4개

| 번호 | 무엇을 | 누가 | 승인 전 확인 |
|---|---|---|---|
| 1 | 권한 상한 두 개 적용 (`release-boundaries`) | Owner, 관리자 로컬 적용 | 계획 3 추가 · 0 변경 · 0 삭제 |
| 2 | ZIP 업로드 (`dev-lambda/document-hub/<커밋>/<sha256>.zip`) | Owner 승인 뒤 릴리스 경로 | 해시가 검수된 빌드와 같은지 |
| 3 | 문서 허브 루트 적용 (함수·역할·경보, 기본 `preview`) | Owner | 계획의 삭제 0, 허브 변경은 한도 1건뿐 |
| 4 | `execute` 전환과 일정 켜기 | Owner, 첫 수동 `preview` 실행 결과 확인 뒤 | 기한 위험 경보와 대량 탈퇴 경보가 조용한지 |

이번 승인 범위에 포함되지 않는 것: 실제 문서 삭제 실행, 문서 허브 웹 공개 경로 적용, Claude 실제 호출 활성화.

## 2. 켜는 순서

1. 권한 상한을 관리자가 로컬에서 적용한다 (`environments/dev/release-boundaries`, `withdrawal_erase_boundary_enabled = true`, `withdrawal_erase_scheduler_boundary_enabled = true`). CI는 이 루트를 적용하지 않는다.
2. 출력 `withdrawal_erase_boundary_arn`과 `withdrawal_erase_scheduler_boundary_arn`을 `environments/dev/document-hub`의 `withdrawal_erase_permissions_boundary_arn`, `withdrawal_erase_scheduler_permissions_boundary_arn`에 넣는다.
3. 검수된 ZIP을 S3에 올리고 버전과 base64 SHA-256을 확정한다. 네 값을 모두 넣는다.
4. `withdrawal_erase_enabled = true`만 켜고 적용한다. 모드는 `preview`, 일정은 끈다.
5. 함수를 손으로 한 번 실행한다 (`aws lambda invoke --function-name dev-platform-withdrawal-hub-erase --payload '{}' result.json`). 결과의 세기와 오류를 확인한다. 쓰기는 없다.
6. 결과가 맞으면 Owner 승인 뒤 `withdrawal_erase_mode = "execute"`로 바꾼다. 실제 삭제는 이 단계부터다.
7. 마지막으로 `withdrawal_erase_schedule_enabled = true`로 일정을 켠다. 켜는 날에는 26시간 완료 경보가 울릴 수 있으므로 첫날 로그를 직접 확인한다.

## 3. 멈추는 방법

- 일정만 끄기: `withdrawal_erase_schedule_enabled = false`로 적용한다. 함수와 역할은 남는다.
- 삭제만 멈추기: `withdrawal_erase_mode = "preview"`로 되돌린다. 환경 변수만 바뀌고 자원은 바뀌지 않는다.
- 함수 동시 실행 0 (긴급): 함수 예약 동시 실행을 0으로 두면 새 실행이 막힌다. 이 경로는 검증되지 않았다 (UNKNOWN).
- 완전 끄기: `withdrawal_erase_enabled = false`는 자원을 지우는 계획이 되고 권한 상한의 `prevent_destroy` 때문에 계획이 실패할 수 있다. 상한을 지우는 것은 Owner 별도 승인이다.

## 4. 기한과 한계

- 5일째 시작, 7일 기한은 정책 목표다(Owner 결정 DEC-229, 법률 확인 전 잠정). 더 짧은 법적 기한이 적용되면 계약 §10.2의 기준을 우선하고 실행 시점을 조정한다.
- 기한 전 실행 횟수: 매일 11:00 UTC 실행이므로 기한 전에 실행은 정확히 3번이다(5·6·7일째, 기한 시각 자체의 실행은 제외). 한 계정은 이 3번 안에 끝나야 한다.
- 처리량 계산: 1회 실행 처리 가능 수가 N이면 하루 최대 N계정이다. 탈퇴가 하루 N을 넘으면 기한을 넘는 계정이 생긴다. 처리 가능 수 N은 도구 쪽 값이며 이 저장소에서 확인하지 않았다(UNKNOWN). 작업 지시에서 제시된 값은 30이고, 앞선 안내의 안전 제한은 10이었다. 두 값이 다르므로 도구 코드에서 확정해야 한다.
  - N = 10: 하루 10계정이 상한이다. 탈퇴 mass 경보(24시간 10 초과)와 상한이 같아 여유가 없다.
  - N = 30: 하루 30계정이다. 탈퇴 mass 경보가 먼저 울려 확인할 수 있다.
- 연속 실패 시: 실패한 날은 그날 용량을 잃는다. 3번 중 1번을 잃으면 같은 계정에 남은 실행은 2번이다. 기한 위험 지표는 함수가 실패로 멈춘 날에도 나가야 한다(계약 요구). 경보는 이 지표를 1시간 창에서 바로 본다.
- `include_late`는 기본 꺼짐이다. 켜면 이미 기한을 넘긴 계정도 지운다. 기본값을 바꾸려면 Owner 승인이 필요하다.
- 백업 복원 시 삭제 데이터가 되살아나는 것을 막는 장치는 이 루트에 없다. 도구 쪽 계약이며 확인되지 않았다 (UNKNOWN).
- 한 번에 최대 10개 계정을 처리하는 안전 제한이 있을 수 있다. 그 경우 한 번의 실행으로 전부 끝나지 않는다. 기한 위험 경보가 이를 알린다. 처리 방식은 도구 쪽 계약이다.
- 자동 재시도가 없다. 실패한 날은 다음 날 같은 확인을 다시 한다. 기한을 넘기는 계정이 생기면 경보가 먼저 울린다.
- 경보 주기와 26시간 창 계산은 검증되지 않았다 (UNKNOWN). 첫 실행 뒤 확인한다.
- 이 루트의 시험은 모의 공급자로 계획만 본다. 실제 AWS 계획과 적용 결과는 NOT_RUN이다.
