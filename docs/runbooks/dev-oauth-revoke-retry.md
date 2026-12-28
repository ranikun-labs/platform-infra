# DEV OAuth 폐기 재시도 예약 실행 (RPL-448, M-20)

연결 해제나 토큰 폐기의 정리가 중간에 실패하면 표식이 남는다. 15분마다 OAuth 함수를 불러 남은 표식을 찾아 끝낸다.
계약: `platform-v2-auth-contract.md` §17.2.c.1. 코드: `environments/dev/platform/revoke-retry-schedule.tf`. 변수 기본값은 모두 꺼짐이고, DEV는 `dev-pinned.tfvars`로 켠다.

## 스위치 (`platform` 루트)

| 변수 | 기본 | 켜면 | 예상 변경 |
|---|---|---|---|
| `m20_revoke_retry_enabled` | `false` | 색인 `revoke-retry-index`와 OAuth 역할의 그 색인 `Query` 권한 | 수정 2 |
| `m20_revoke_retry_schedule_enabled` | `false` | 예약(멈춘 상태), 전용 역할, 비동기 재시도 0회, 로그 필터 6개, 경보 4개 | 추가 15 |
| `m20_revoke_retry_schedule_active` | `false` | 예약 호출 시작 | 수정 2 |
| `m20_revoke_retry_alarm_notify` | `false` | 경보를 기존 `dev-devai-alerts` 주제로 보냄 | 수정 4 |

모든 단계에서 삭제와 교체는 0이어야 한다. 다르면 적용하지 않는다.

## 켜는 순서

서버 배포(스위치 끔) → Terraform 적용 한 번 → 서버 스위치 켜기 순서다. 세 스위치는 `dev-pinned.tfvars`에 함께 있다. `dev`에 병합하면 plan이 돌고, Owner가 `dev-infra-apply`를 승인하면 적용된다. **1번을 확인하기 전에는 승인하지 않는다.**

1. 예약 진입점이 있는 OAuth 함수를 스위치를 끈 채 배포한다(oh-my-ai `server/deploy/oauth-lambda-deploy.sh`, `OAUTH_REVOKE_RETRY_ENABLED=false`).
   - 함수 설명의 커밋이 승인한 커밋과 같다.
   - 함수 제한 시간을 적어 둔다. 한 번의 실행은 20초와 "제한 시간 - 2초" 중 짧은 쪽까지만 처리하고, 남은 것은 다음 실행이 처리한다.
   - 로그 형식이 `Text`다. `JSON`이면 필터를 다시 확인한다.
   - 이 서버는 스위치가 꺼져 있으면 예약이 불러도 저장소를 읽거나 쓰지 않고 `revoke_retry_disabled` 로그만 남긴다.
2. Terraform을 적용한다. 예상은 추가 15, 수정 2, 삭제 0이다. 다른 변경이 섞여 있으면 하나씩 이유를 확인한다.
   - 예약은 색인이 `ACTIVE`가 된 뒤에 만들어진다. 적용이 중간에 실패하면 서버 스위치를 켜지 않는다.
   - 적용할 역할에 Scheduler 예약과 그룹, 호출 역할(IAM 역할 생성과 `iam:PassRole`), Lambda 비동기 호출 설정, 로그 필터, 경보, 테이블 색인을 만들 권한이 있어야 한다.
   - 4번 전까지 `missed` 경보는 울린 상태로 보인다. 알림은 가지 않는다.
3. 서버 스위치를 켜기 전에 확인한다.
   - 색인 `revoke-retry-index`가 `ACTIVE`다.
   - 최근 예약 실행에 `revoke_retry_disabled` 로그가 남았다. 예약이 함수까지 닿았다는 뜻이다.
   - `retryPending`이 없는 기존 표식이 0건이다. 0건이 아니면 멈추고 Owner에게 변환 승인을 받는다. 이런 표식은 예약이 찾지 못한다.
4. 같은 커밋을 `OAUTH_REVOKE_RETRY_ENABLED=true`로 배포한다. 다음 배포부터는 스크립트가 값을 유지한다. 함수 환경변수에서 이 항목만 조회해 정확히 `true`인지 본다.
5. 30분 뒤 `revoke_retry_run`이 두 번 이상 남았고 `revoke_retry_failed`가 없는지 본다. 기다리지 않으려면 고정 이벤트로 한 번 직접 부른다(운영자, Owner 승인). 이벤트에 다른 키를 더하지 않는다.
   RPL-647 단계 2(공개 경로 `live` 전환) 뒤에는 아래 함수 이름을 `dev-platform-oauth:live`로 바꿔 부른다. 바꾸지 않으면 `$LATEST`가 실행된다(`docs/runbooks/dev-oauth-mcp-live-alias.md` 6절).

   ```bash
   aws lambda invoke --function-name dev-platform-oauth --cli-binary-format raw-in-base64-out \
     --payload '{"source":"aws.scheduler","task":"revoke-retry-drain"}' /dev/null
   ```

6. 필터를 확인한다. 5번의 로그 줄 사본에서 `"stuck":0`을 `"stuck":1`로 바꿔 넣으면 1건, 원본은 0건이어야 한다. `throttled`와 `postponeFailed`도 패턴의 `stuck`을 그 이름으로 바꿔 같은 방법으로 확인한다. 로그 줄에 두 이름이 없으면 서버 버전이 맞지 않는 것이므로 서버 스위치를 끈다.

   ```bash
   aws logs test-metric-filter --filter-pattern '%stuck\W+[1-9]%' --log-event-messages '<로그 줄>'
   ```

7. 경보 주제(`devai-alarms` 루트)가 적용돼 있으면 `m20_revoke_retry_alarm_notify=true`를 적용한다. 없으면 알림은 오지 않으므로 콘솔에서 본다.

켠 뒤에는 모든 plan에 같은 값을 유지한다. 빠지면 삭제 plan이 되고 삭제 차단 검사가 멈춘다.

## 경보

| 경보 | 울리는 조건 | 할 일 |
|---|---|---|
| `dev-devai-oauth-revoke-retry-stuck` | 같은 폐기가 5번 이상 실패했거나(`revoke_retry_stuck`, `revoke_retry_run`의 `stuck` > 0) 표식 정보가 불완전함(`revoke_retry_invalid_scope`) | 어느 로그인지 먼저 본다. 불완전한 표식은 서버가 폐기도 삭제도 하지 않으므로 사람이 확인한다. 표식을 손으로 지우지 않는다 |
| `dev-devai-oauth-revoke-retry-missed` | 1시간 동안 실행 기록이 없음 | 예약 상태, 역할, 함수 배포, 서버 스위치를 본다. 멈춘 동안은 조용하다. 시작할 때 이미 경보 상태라 첫 실행 전의 실패는 알리지 않으므로 켜는 순서 5번을 직접 확인한다 |
| `dev-devai-oauth-revoke-retry-blocked` | 최근 15분 구간 3개 중 2개에서 실행이 저장소에 막힘(`revoke_retry_run`의 `throttled` 또는 `postponeFailed` > 0). 실행은 정상 종료라 함수 오류로는 보이지 않는다 | `revoke_retry_run`의 `lastError`, `deferred`, `stoppedBy`와 `oauth-state` 테이블의 처리량 제한을 본다 |
| `dev-devai-oauth-revoke-retry-errors` | 최근 15분 구간 3개 중 2개에서 함수 오류 | `revoke_retry_failed` 로그의 오류 이름과 함수 로그를 본다. HTTP 요청의 오류도 함께 센다 |

- 실행 기록은 함수 호출 수가 아니라 `revoke_retry_run` 로그로 센다. 이 함수는 사용자 요청도 받아서 호출 수로는 멈춘 예약을 찾지 못한다.
- 실패한 실행은 Lambda가 다시 부르지 않는다. 겹쳐 실행되면 쓰기 상한을 넘기 때문이다. Scheduler의 재시도도 0회다. 다음 15분 실행이 재시도다.

## 멈추기와 되돌리기

- 멈추기: `dev-pinned.tfvars`에서 `m20_revoke_retry_schedule_active=false`. 수정 2건이고 삭제는 없다. 급하면 서버 스위치를 `false`로 배포해도 처리가 멈춘다(예약은 계속 부르고 `missed` 경보가 울린다). 표식은 남아 있고 다시 켜면 이어서 처리한다.
- 예약 진입점이 없는 이전 서버로 되돌릴 때는 **먼저 예약을 멈춘다.**
- 완전히 없애기: 삭제 15건이므로 Owner 승인과 주소별 삭제 허용이 필요하다. 색인은 표식이 0건인 것을 확인한 뒤에만 지운다.

## 비용

상시 서버는 없다. 추정이며 실제 청구로 확인하지 않았다(30일, 월 2,880회 실행 기준).

- 경보 4개: 월 0.40달러(계정 무료분 10개가 남아 있으면 0).
- 로그 지표 3개: 월 0.90달러(계정 무료분 10개가 남아 있으면 0).
- Scheduler와 DynamoDB: 월 0.01달러 안팎.
- Lambda: 256MB로 매번 계약 상한 20초까지 돌면 14,400GB·초, 월 약 0.20달러. 보통은 0.01달러 미만이다.
- 합계: 보통 월 1.3달러 안팎, 최대 약 1.5달러.
