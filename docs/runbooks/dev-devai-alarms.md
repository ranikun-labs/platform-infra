# DEV DevAI 오류·요청·비용 경보 운영 (RPL-450)

일반 공개 뒤 서버 오류, 요청 폭주, 메일 평판 하락, 비용 증가를 운영자가 메일로 바로 알게 한다.
코드는 `environments/dev/devai-alarms`에 있다. 기본은 꺼짐이며, `dev`에 병합해도 AWS 자원은 생기지 않는다.
경보는 알리기만 한다. 요청을 막거나 비용을 멈추지는 않는다.

## 무엇을 알리나

| 경보 | 개수 | 울리는 조건(기본값) | 값의 근거 | 데이터가 없을 때 |
|---|---|---|---|---|
| Lambda `Errors` (identity, oauth, mcp-resource) | 3 | 5분에 3건 이상 | 단발 실패는 넘기고 깨진 배포는 몇 요청 안에 잡는다 | 정상으로 본다 |
| Lambda `Throttles` (같은 함수) | 3 | 5분에 5건 이상 | 사용자가 겪는 거부라서 낮게 둔다 | 정상으로 본다 |
| Lambda `Duration` p99 (`dev-platform-mcp-resource`, `dev-platform-oauth`만, RPL-605) | 2 | 5분 칸 3개 중 2개 이상에서 p99가 8000ms 이상 | 제한 시간 10초의 80%. 단발로 느린 호출은 넘긴다 | 정상으로 본다(호출이 없으면 데이터가 없다) |
| HTTP API `5xx` (oauth, api, mcp) | 3 | 5분에 5건 이상 | 한 사람의 재시도 몇 번은 넘긴다 | 정상으로 본다 |
| HTTP API `Count` (같은 API) | 3 | 5분에 1,500건 이상이 두 번 연속 | 기본 요청 제한(초당 10건, 5분 3,000건)의 절반 | 정상으로 본다 |
| Aurora 연결 `DatabaseConnections` (`dev-shared`, `aurora_cluster_identifier`) | 1 | 연결이 1개 이상인 상태가 5분 칸 72개(6시간) 전부 이어지면 | 6시간 내내 연결이 끊기지 않는다는 뜻이라 DB가 0으로 내려가지 못한다. 짧거나 간헐적인 사용은 넘긴다 | 정상으로 본다(클러스터가 멈추면 데이터가 없다) |
| SES 반송 비율 | 1 | 2% 이상 | SES 안내서의 경보 값 | 이전 상태 유지(SES 안내서 권장) |
| SES 불만 비율 | 1 | 0.1% 이상 | SES 안내서의 경보 값 | 이전 상태 유지(SES 안내서 권장) |
| 월 예산 (DEV 계정 전체) | 1 | 실제 비용 24달러 초과(80%), 실제 30달러 초과(100%), 예상 월말 30달러 초과 | 월 30달러(Owner 승인, RPL-450). `monthly_budget_usd`로 켤 때 넣는다 | 해당 없음 |

CloudWatch 경보는 모두 17개다(Lambda 8, HTTP API 6, Aurora 연결 1, SES 2. Lambda 8은 오류·스로틀 6개와 p99 지연 2개다). 값은 실측이 아니라 시작값이다. 2주 동안 본 뒤 변수로 조정한다.
예산 알림은 AWS 예산의 `GREATER_THAN` 조건이라 "도달"이 아니라 "초과"(24달러 초과, 30달러 초과)에 울린다. 정확히 같은 값에서는 울리지 않는다.

알아 둘 한계:

- Lambda `Errors`는 함수가 죽거나 시간을 넘긴 경우만 센다. 함수가 정상 종료하며 돌려준 500 응답은 세 API의 `5xx`로만 잡힌다. 세 API를 거치지 않는 Identity 호출의 500 응답은 이 구성으로 잡히지 않는다.
- 4xx 전용 경보는 없다. 로그인 전 MCP 호출은 401이 정상이기 때문이다. 4xx가 몰리는 경우는 요청 수 경보로 본다.
- SES 비율은 계정 전체 값이다. 어느 기능이 보낸 메일인지는 나누지 못한다.
- 예산은 DEV 계정 전체 비용이다. 비용 데이터는 늦게 반영되므로 폭주는 요청 수 경보가 먼저 알린다.
- Aurora 연결 경보는 "연결이 6시간 끊기지 않음"만 본다. 서비스가 켜져 연결 풀을 계속 쥐고 있으면 사람이 쓰지 않아도 울린다. 이것은 DB가 깨어 있다는 신호로서 의도된 동작이다. 원인이 서비스 풀이면 그 서비스 쪽 조치(풀 유휴 시간 조정, 서비스 정지)를 본다. 이 경보는 아무것도 멈추지 않는다.
- Aurora 연결 경보는 짧게 끊겼다 붙기를 반복하면 울리지 않는다. 6시간 동안 5분 칸 하나라도 연결이 0이면 연속이 끊겨 카운트가 처음부터 다시 쌓인다. 간헐적으로 쓰는 DB는 이 경보로 잡히지 않는다.
- Aurora 연결 경보의 데이터 없음은 "정상"으로 처리한다. DB가 자동 일시 중지되면 지표 점이 생기지 않고, 그때는 연결도 없다. 그래서 "데이터 없음"을 위반으로 세면 멈춘 DB에서 거짓 경보가 난다. 이 처리 때문에 클러스터 식별자가 틀리면 경보가 조용히 영원히 울리지 않는다. 켠 뒤 `DatabaseConnections` 데이터가 실제로 보이는지 확인한다(켜는 순서 10단계).

## 예산 기준 (실제 청구 총액)

- 예산 금액은 월 30달러다(Owner 승인, RPL-450).
- 비교 대상은 순 청구액(청구서 총액에 가까운 값)이다. 크레딧·환불·할인을 반영해 깎고, 세금·지원 요금·구독·선결제·반복 요금은 넣는다. 미상각(unblended) 기준이다. 코드의 `cost_types` 블록에 명시한다(제공자 기본값에 기대지 않는다).
- 크레딧이 있으면 순 청구액이 낮게 잡혀, 알림이 크레딧 적용 전 사용액 기준보다 늦게 울릴 수 있다.
- 이 설정이 AWS 콘솔의 예산 화면 값과 같은지는 이 저장소에서 확인하지 못했다(UNKNOWN). 적용 뒤 콘솔의 예산 "포함 항목" 값과 대조한다.
- 알림 세 개: 실제 비용이 24달러(80%)를 넘을 때, 실제 비용이 30달러(100%)를 넘을 때, 예상 월말 비용이 30달러를 넘을 때. 예산 알림은 AWS 조건이 "초과"라서 정확히 같은 값에서는 울리지 않는다.
- 예산은 비용 데이터 반영이 늦다. 폭주 방지는 요청 수·연결 경보에 맡기고, 예산은 월 단위 추세를 본다.
- 알림 수신: 예산 알림은 경보와 같은 주제(`dev-devai-alerts`)로 간다. 이메일 주소는 저장소·state·Jira에 적지 않는다.

## 비용

AWS 공개 가격 목록 기준이다. 2026-12-28에 서울(ap-northeast-2) 가격 목록과 요금 안내 페이지를 읽어 확인했다(가격 목록 게시일 2026-12-17). 계정의 실제 청구액은 이 문서에 없다.

| 항목 | 서울 단가 | 무료 한도 | 이 루트가 더하는 월 비용 |
|---|---|---|---|
| 표준 경보 | 경보 1개당 월 0.10달러 | 계정 전체 경보 중 10개 무료 | 신규 17개: 무료분을 모두 남길 때 0.70달러, 무료분을 쓰지 않을 때 1.70달러 (추정: 기존 단가를 그대로 쓴다. 2026-12-28 가격 페이지는 이번에 다시 읽지 않았다) |
| 예산(알림만) | 무료 | 조치형 예산만 과금(이 루트는 조치를 붙이지 않는다) | 0달러 |
| SNS 이메일 | 10만 건당 2달러 | 월 1,000건 무료 | 경보가 드물면 0달러 |
| SNS 주제·정책·요청 | 요청은 월 100만 건까지 무료 | 무료 | 0달러 |
| 기본 지표(Lambda, API Gateway, SES) | 무료 | 해당 없음 | 0달러 |

- 실제 청구 값은 계정의 기존 경보 개수에 따라 0.70~1.70달러 사이에서 정해진다(추정). 기존 경보 수는 이 저장소에서 확인하지 못했다.
- RPL-605가 새로 더하는 p99 경보 2개는 최대 월 0.20달러(추정)다. 가격 근거는 위 표와 실행서의 기존 기록을 그대로 쓴다.
- 추가되는 Aurora 연결 경보 1개는 이 합계에 이미 들어 있다. 이 루트가 새로 더하는 비용은 표준 경보 1개 기준 최대 월 0.10달러(추정)다.
- 같은 주제를 쓰는 되돌리기 재시도 경보 4개는 이 루트 밖(`platform` 루트)에 있다. 이 루트와 합치면 경보 21개이고, 무료분 10개를 빼면 월 1.10~2.10달러다(추정). 재시도 경보의 사용자 지표 3개(`DevAi/OAuthRevokeRetry` 네임스페이스)는 서울 기준 지표당 월 0.30달러이며, 이 루트가 새로 만드는 비용은 아니다.
- 문서 허브 경보(`environments/dev/document-hub`)는 dev에 코드가 이미 있다. 기본 6개이고, 추가 스위치 `document_hub_extra_alarms_enabled`까지 켜면 8개다. 이 표의 비용에는 넣지 않았다. 이 루트 밖의 경보이고, 켜지기 전에는 생기지 않는다.
- 문서 허브 루트도 `scripts/dev-terraform`이 지원한다(허용 목록: shared, platform, carelog, finance, identity-lambda, devai-alarms, operator-audit, document-hub). 적용은 Owner 승인 아래 같은 절차를 따른다.

## 별도 루트에 둔 이유

`platform` 루트는 `dev` 병합마다 자동 plan이 돌고, 그 루트 README는 SNS를 두지 않는다고 적는다(이를 막는 자동 시험은 없다).
별도 루트는 병합의 영향이 없고, 경보를 잘못 바꿔도 서비스 자원을 건드리지 않는다.
대신 자동 적용이 없어 운영자가 `scripts/dev-terraform`으로 직접 적용한다.

## 켜는 순서

실제 적용은 Owner의 별도 승인이 필요하다.

1. `platform` 루트의 세 도메인 API와 세 Lambda가 이미 있는지 확인한다. API가 없으면 plan이 멈춘다. Lambda 이름은 plan이 확인하지 않는다.
   - 멈춤: API가 없거나 이름이 둘 이상 잡히면 `platform` 루트를 먼저 맞춘다. Lambda 이름은 콘솔에서 따로 본다.
2. 적용할 역할에 이 루트의 state 키(`dev/devai-alarms/terraform.tfstate`)와 잠금 파일, CloudWatch 경보, SNS 주제, Budgets, API Gateway 조회 권한이 있는지 확인한다.
   - 멈춤: 권한이 없으면 멈추고 운영 세션에 요청한다.
3. 입력 값을 넣는다. 금액은 월 30달러(Owner 승인, RPL-450)다. 금액이 없으면 `monthly_budget_usd` 검사에서 plan이 멈춘다(켤 수 없다). 금액 0과 음수는 검사에서 거부된다.
   - 멈춤: 금액이나 Aurora 식별자를 정하지 못했으면 켜지 않는다.
   - 필요한 환경 변수 이름: `TF_VAR_aws_region`, `TF_VAR_name_prefix`(`platform` 루트와 같은 값), `TF_VAR_devai_alarms_enabled=true`, `TF_VAR_monthly_budget_usd=30`, `TF_VAR_aurora_cluster_identifier=dev-shared`(`environments/dev/shared`의 `local.name`. 이 루트는 출력으로 식별자를 내보내지 않으므로 이 이름을 직접 넣는다). 계정 ID와 역할 등 나머지 설정은 [DEV Terraform 운영 문서](../dev-terraform-operator.md)를 따른다.
   - `dev-pinned.tfvars`에는 `devai_alarms_enabled`를 넣지 않는다. 이 파일은 항상 마지막에 적용되므로 넣으면 스위치가 저장소에서 켜진다.
   - plan 실행: `scripts/dev-terraform plan devai-alarms /private/path/alarms.tfplan`. plan 파일을 보는 방법(`show`)도 같은 운영 문서에 있다.

4. plan 원본을 본다. 생성 20개(경보 17, 주제 1, 주제 정책 1, 예산 1), 변경 0, 삭제 0이고, 이메일 구독(`aws_sns_topic_subscription`)이 0개여야 한다.
   - 이미 켜진 환경에 RPL-605만 적용하면 추가 2개(p99 경보), 변경 0, 삭제 0이어야 한다. 다르면 적용하지 않는다.
   - 멈춤: 숫자가 다르거나, 삭제·교체가 있거나, 출력에 메일 주소가 보이면 적용하지 않는다. 원인을 Owner에게 보고한다.
5. Owner 승인을 받는다. 승인 대상은 4단계에서 본 plan 파일과 출력된 SHA-256이다.
   - 멈춤: 승인이 없거나 해시가 다르거나, Terraform이 plan이 오래됐다고 거부하면 새 plan을 만들어 1~4단계를 다시 한다.
6. 승인된 해시로 적용한다. 방법은 [DEV Terraform 운영 문서](../dev-terraform-operator.md)를 따른다.
   - 멈춤: 적용이 실패하면 재시도하지 않는다. 콘솔에서 생긴 자원을 확인하고 Owner에게 보고한다.
7. SNS 콘솔에서 `dev-devai-alerts` 주제에 이메일 구독을 직접 만든다. 주소는 저장소·Terraform·Jira·로그 어디에도 적지 않는다.
   - 멈춤: 주제가 없으면 6단계가 실패한 것이므로 여기서 멈춘다.
8. 받은 확인 메일의 링크를 누른다. 확인 전에는 아무 메일도 오지 않는다.
   - 멈춤: 확인 메일이 오지 않으면 스팸함과 구독 상태(대기 중)를 본다. 그래도 없으면 여기서 멈춘다.
9. 시험 알림을 한 번 보낸다. 상태만 잠깐 바꾸며 서비스에는 영향이 없다. 값을 `--region`으로 명시한다.

   ```bash
   aws cloudwatch set-alarm-state --region ap-northeast-2 --alarm-name dev-devai-api-mcp-5xx --state-value ALARM --state-reason 'notification test'
   ```

   - 멈춤: 메일이 오지 않으면 경보의 조치 대상이 주제 ARN인지 콘솔에서 본다. `alarm_notifications_enabled=false`로 적용했다면 메일이 오지 않는 것이 정상이므로 켠 뒤 다시 한다.
   - 이 시험은 경보 메일 경로만 확인한다. 예산 알림 경로(월 예산 메일)는 확인하지 않는다. 예산 메일은 실제 비용 기준이라 이 시험으로 검증할 수 없고, 별도로 확인하지 않았다(UNKNOWN).
10. 정상 요청을 몇 건 보낸 뒤 CloudWatch에서 각 API의 `Count`와 각 함수의 `Invocations`에 데이터가 보이는지 확인한다. 보이지 않으면 이름이 틀린 것이고 경보는 울리지 않는다.
    - Aurora 연결 경보도 같이 본다. `AWS/RDS`의 `DatabaseConnections`에서 `DBClusterIdentifier=dev-shared` 차원에 점이 찍히는지 본다. 점이 없으면 먼저 클러스터가 일시 중지 상태인지 본다. 중지 상태가 아닌데 점이 없으면 식별자가 틀린 것이다(이 경우 경보는 영원히 울리지 않는다).
    - 멈춤: 데이터가 없으면 경보를 믿지 않는다. 이름을 고치려면 코드 변경 PR을 거친다.
11. 되돌리기: 소리만 끄려면 `alarm_notifications_enabled=false`로 plan·apply 하고, 메일을 멈추려면 구독을 지운다. 완전히 없애는 것은 아래 "끄는 방법"을 따르며 Owner 승인이 필요하다.
    - 순서 주의: 주제를 지우기 전에 먼저 `platform` 루트의 `m20_revoke_retry_alarm_notify=false`를 적용하고, 문서 허브 `alarm_topic_arns`를 빈 목록으로 맞춘다. 순서가 틀리면 주제를 가리키던 경보 조치가 조용히 끊긴다.
      삭제 확인(`withdrawal_check_enabled`)이 켜져 있으면 목록을 비울 수 없다(`withdrawal-check.tf`의 검사가 빈 목록을 plan에서 거부한다). 둘 중 하나로 한다. (a) 먼저 삭제 확인을 끄고 비운다. 끄는 절차는 [탈퇴 계정 문서 기한 확인 실행서의 5절 되돌리기](dev-withdrawal-check.md#5-되돌리기)를 따른다. (b) 끄지 않으려면 비우지 말고 목록을 다른 주제로 바꾼다.

### 메일 주소를 Terraform에 넣지 않는 이유

`alert_email`을 쓰면 구독까지 자동으로 만들지만, 주소가 state와 저장된 plan에 평문으로 남는다.
그래서 기본은 콘솔에서 직접 구독하는 것이다. 어느 쪽이든 실제 주소를 저장소, PR, Jira에 적지 않는다.
한 번 `alert_email`로 적용한 주소는 값을 지운 뒤에도 state의 이전 버전에 남을 수 있다.

## 문서 허브·삭제 확인 경보를 같은 주제에 잇기

문서 허브 루트(`environments/dev/document-hub`)의 `alarm_topic_arns`에 이 루트의 `alert_topic_arn` 출력 값을 목록 한 개로 넣는다. 같은 입력이 삭제 확인(탈퇴 확인, `withdrawal_check_enabled`) 경보도 받는다.

- 순서: 이 루트의 주제가 먼저 있어야 출력 값이 생긴다. 주제 적용 전에는 넣을 값이 없다.
- 입력 검사: `alarm_topic_arns`는 SNS 주제 ARN 형식만 검사한다(`environments/dev/document-hub/variables.tf`). 주제 이름 접두사 검사는 없다.
- 빈 목록이면 두 가지로 갈린다. 삭제 확인(`withdrawal_check_enabled`)은 `withdrawal-check.tf`의 검사가 plan을 거부한다. 문서 허브 경보는 `alarms.tf`의 검사가 경고만 내고 수신자 없이 생성된다.
- 주제 ARN에는 계정 번호가 들어 있다. 이 문서·PR·Jira에 적지 않고, 출력 값을 그대로 넣는다.
- 문서 허브 루트도 `scripts/dev-terraform`으로 적용한다(허용 목록에 있다). 이 연결 자체도 Owner 승인을 받는다.
- 이 연결은 이 루트 적용과 별도 PR로 낸다. 이 루트에서 바뀌는 것은 입력 값뿐이며 경보 이름은 바뀌지 않는다.

## 되돌리기 재시도 경보 4개 잇기 (별도 순서)

`platform` 루트의 되돌리기 재시도 경보 4개(`dev-devai-oauth-revoke-retry-*`)는 `m20_revoke_retry_alarm_notify` 기본값 false라서 상태만 바뀌고 메일은 가지 않는다. 이 루트의 주제가 적용된 뒤에 잇는다. 순서를 바꾸지 않는다.

1. 이 루트를 위 순서대로 적용한다. 주제와 주제 정책이 생긴다.
2. `dev-pinned.tfvars`에 `m20_revoke_retry_alarm_notify = true`를 넣는 변경을 별도 PR로 낸다. 코드상 바뀌는 것은 경보 4개의 조치 대상뿐이다(생성·삭제 0이어야 한다. 실제 plan은 아직 확인하지 않았다).
3. 병합 뒤 `platform` plan을 확인하고 Owner가 `dev-infra-apply`를 승인한다.
4. 콘솔 또는 `aws cloudwatch describe-alarms --region ap-northeast-2 --alarm-names`로 4개 경보의 조치 대상이 `dev-devai-alerts` 주제인지, `ActionsEnabled`가 true인지, `StateValue`가 무엇인지 확인한다. 이미 `ALARM`이면 상태가 바뀌지 않으므로 그 경보는 메일이 오지 않는다. 이때는 원인을 직접 본다. 필요하면 한 개만 골라 시험 알림을 보낸다.

- 멈춤: 주제가 없는 상태에서 2단계 PR을 병합하지 않는다. 주제가 없을 때 AWS가 경보 조치 설정을 어떻게 응답하는지 이 저장소에서 확인하지 못했다(UNKNOWN). 그래서 순서로 막는다.
- 문서 허브 루트(`environments/dev/document-hub`)는 같은 주제를 `alarm_topic_arns` 변수로 받는다. 기본값은 빈 목록이라 이 값을 넣어야 수신자가 생긴다. 이 루트의 경보 이름은 `dev-devai-` 접두사를 쓰므로 주제 정책을 통과한다.
- 문서 허브 루트는 `scripts/dev-terraform`으로 적용한다(허용 목록에 있다). 이 주제 연결은 Owner 승인을 받은 뒤 같은 절차로 한다.

## 울리면 할 일

| 경보 | 먼저 볼 것 | 할 일 |
|---|---|---|
| Lambda `Errors`, API `5xx` | 같은 시각의 배포 여부와 함수 로그 | 직전 배포가 원인이면 이전 버전으로 되돌린다 |
| Lambda `Throttles` | 동시 실행 수와 요청 수 | 요청 폭주면 아래 줄을 따른다. 정상 증가면 동시 실행 한도 조정을 요청한다 |
| Lambda `Duration` p99 (MCP, OAuth) | 같은 시각의 배포 여부, 함수 로그, 외부 호출(식별자·DB 등) 지연 | 직전 배포가 원인이면 이전 ZIP을 다시 배포해 되돌린다. MCP·OAuth는 아직 별칭이 없어 별칭 전환으로 되돌릴 수 없다. 외부 호출이 느리면 그 서비스 상태를 본다 |
| API `Count` | 어느 API인지, 4xx 비율, 가입 수 | 공격이면 `platform` 루트의 요청 제한을 낮추거나 신규 가입을 닫는다([Identity 문서](dev-identity-lambda-e2e.md)) |
| SES 반송·불만 | SES 평판 화면, 최근 가입 주소 | 메일을 보내는 신규 가입을 먼저 닫고 원인을 찾는다. 비율이 더 오르면 AWS가 발송을 멈출 수 있다 |
| Aurora 연결 | 6시간 내내 열려 있던 연결의 주체(서비스 풀인지, 사람의 클라이언트인지) | 사람의 클라이언트면 그 연결을 닫는다. 서비스 풀이면 그 서비스의 유휴 시간·정지를 본다. 이 경보는 DB를 멈추지 않는다 |
| 월 예산 | Cost Explorer에서 서비스별 비용 | 원인 서비스를 찾아 줄인다. 예상 초과 알림은 월초에 부정확할 수 있다 |

p99 지연 경보(RPL-605)의 한계: 서버가 새로 뜨는 시간(콜드 스타트)은 Lambda `Duration`에 들어가지 않는다고 보고 본다(추정, 24시간 측정 NOT_RUN). 호출이 적으면 5분 칸의 샘플이 몇 개뿐이라 p99가 그 칸의 최대값과 비슷해진다. 값은 두 주 실측 뒤 조정한다.

회복되면 CloudWatch 경보는 "OK" 메일을 한 번 더 보낸다. 로그를 공유할 때 토큰, 인증 코드, 메일 주소를 붙이지 않는다.

## 끄는 방법

- 잠깐 조용히: `TF_VAR_alarm_notifications_enabled=false`로 plan·apply 한다. 경보는 남고 메일만 멈춘다. 예산 메일은 계속 온다.
- 바로 멈추기: SNS 콘솔에서 구독을 지운다. 예산 메일도 함께 멈춘다. `alert_email`로 만든 구독이면 다음 적용 때 다시 생긴다.
- 완전히 없애기: `devai_alarms_enabled=false`로 plan 하면 삭제 차단 검사에 걸린다. 정상이다. 먼저 위 "되돌리기 재시도 경보 4개 잇기"의 순서대로 `m20_revoke_retry_alarm_notify=false`를 적용하고 문서 허브 `alarm_topic_arns`를 비운다(삭제 확인이 켜져 있으면 먼저 끄거나 다른 주제로 바꾼 뒤 비운다). 그다음 Owner 승인을 받아 삭제할 주소를 하나씩 넘긴다. 형식은 `scripts/dev-terraform plan devai-alarms <plan> --allow-delete-address '<정확한 주소>' --approval-ref <Jira 키>`이고, 승인 참조(Jira 키 또는 결정 ID)는 필수다.

켠 뒤에는 plan마다 위 변수를 똑같이 넣는다. 빠뜨리면 전부 삭제하는 plan이 되고, 삭제 차단 검사가 막는다.

## 근거

- [HTTP API 지표와 차원](https://docs.aws.amazon.com/apigateway/latest/developerguide/http-api-metrics.html)
- [Lambda 지표](https://docs.aws.amazon.com/lambda/latest/dg/monitoring-metrics-types.html)
- [SES 평판 경보](https://docs.aws.amazon.com/ses/latest/dg/reputationdashboard-cloudwatch-alarm.html)
- [경보의 누락 데이터 처리](https://docs.aws.amazon.com/AmazonCloudWatch/latest/monitoring/alarms-and-missing-data.html)
- [예산 알림용 SNS 정책](https://docs.aws.amazon.com/cost-management/latest/userguide/budgets-sns-policy.html)
- 요금: [CloudWatch](https://aws.amazon.com/cloudwatch/pricing/), [Budgets](https://aws.amazon.com/aws-cost-management/aws-budgets/pricing/), [SNS](https://aws.amazon.com/sns/pricing/)
