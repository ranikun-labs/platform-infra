# DEV MCP API 접근 로그와 429 측정 (RPL-450)

목적: MCP 사용 한도(분당 약 120회 근사)에 걸려 429가 얼마나 나오는지 측정한다. 지금은 HTTP API 접근 로그가 꺼져 있고 지표도 429를 따로 세지 않아 측정할 수 없다.

코드: `environments/dev/platform/devai-mcp-access-log.tf`, 적용 대상은 `devai-mcp-domain.tf`의 MCP `$default` 단계뿐이다. OAuth·문서 허브 API는 건드리지 않는다.
기본은 꺼짐이다(`devai_mcp_access_log_enabled = false`). 꺼짐이면 로그 그룹도 단계 설정도 생기지 않는다.

## 기록 항목

| 항목 | 내용 |
|---|---|
| `requestTime` | 요청 시각 |
| `requestId` | 요청마다 생기는 임의 ID. AWS HTTP API 로그 형식의 최소 필수 항목이라 넣는다 |
| `status` | 응답 상태 코드(429 포함) |
| `routeKey` | 경로 키(`ANY /mcp`). 실제 경로가 아니다 |
| `integrationStatus` | 통합 상태 |
| `functionStatus` | 함수(앱)가 낸 상태 코드(`$context.integration.status`). 함수 429와 게이트웨이 제한을 가른다 |
| `responseLatency` | 응답 지연 |

`requestId`는 앱 로그에 같은 ID가 있으면 두 기록을 이어 볼 수 있다.

기록하지 않는다: IP, 계정 번호, 토큰, 쿼리 문자열, 실제 path, User-Agent, identity·authorizer 정보, `extendedRequestId`. 형식에 이 항목이 들어가면 시험(`tests/devai-mcp-access-log.tftest.hcl`)이 실패한다.

로그 그룹: `/aws/apigateway/<name_prefix>-devai-mcp-domains`, 보관 14일. API 이름 규칙을 그대로 따랐다.

## 429 측정: Logs Insights 조회문

429는 metric filter로 세지 않는다. 필터는 과금되는 사용자 지표를 새로 만든다. 대신 아래 조회문을 로그 그룹에서 실행한다(시간 범위를 측정 기간으로 맞춘다).

```
fields status, integrationStatus, functionStatus
| filter ispresent(status)
| stats count(*) as requests by status, integrationStatus, functionStatus, bin(5m)
```

429 비율은 `status = "429"` 행의 건수를 전체 건수로 나눈다. 같은 5분 칸에서 두 값을 비교한다.

429 출처 해석(실측 전 예상이며 확정이 아니다. 실측 결과로 확인한다):

| 조건 | 해석 |
|---|---|
| `status` 429, `functionStatus` 429 | 함수(앱)가 낸 429: MCP 사용 한도 |
| `status` 429, `functionStatus` 없음, `integrationStatus` 없음 | API Gateway 단계 제한(throttle). 함수까지 가지 않았다 |
| `integrationStatus`가 있고 `functionStatus` 없음 | Lambda 쪽 거부(throttle) 가능성. 상태 코드가 429인지 5xx인지 실측으로 본다 |

429 측정의 주 지표는 함수 429다. 게이트웨이 제한은 기본 단계 제한(rate 10, burst 20)에서 나온다.

## 예상 비용 (계산식)

월 비용 ≈ (월 요청 수 × 로그 1건 크기) ÷ 10⁹ × 수집 단가(GB당) + 저장 용량 × 보관 단가

- 월 요청 수: Owner가 정한 측정 목표치를 쓴다. 이 저장소에는 적지 않는다(비공개).
- 로그 1건 크기: 실측 전까지 UNKNOWN이다. 측정 기간에 로그 그룹의 수집량을 보고 대입한다.
- 단가: AWS 공개 가격표(CloudWatch Logs, 서울)를 그때 읽어 넣는다. 이 문서에는 수치를 적지 않는다.
- 고객 지표(metric filter)를 쓰지 않으므로 지표 비용은 0이다.

## 켜는 순서 (Owner 승인 후)

1. 켜는 입력은 CI가 읽는 `environments/dev/platform/dev-pinned.tfvars`에 넣는다. 로컬 tfvars만 바꾸면 다음 CI plan이 로그 그룹 삭제로 판단해 막히므로 쓰지 않는다. `devai_mcp_domains_enabled = true`는 이미 pinned에 있다. 추가할 줄은 `devai_mcp_access_log_enabled = true` 하나다.
   - 이 변경은 Owner 승인 PR로만 한다. 이 PR(코드 기본값 `false`)에는 켜는 줄을 넣지 않았다.
2. plan 결과를 본다. 기대 변경: 로그 그룹 생성 1개, MCP `$default` 단계 변경 1개(접근 로그 설정 추가). 그 밖의 변경이 있으면 병합하거나 적용하지 않는다.
3. Owner 승인 후 병합하고 적용한다.
4. 정상 요청을 몇 건 보낸 뒤 로그 그룹에 항목이 생기는지, 형식 필드가 위 일곱 개뿐인지 확인한다.

## 되돌리기

- 변수를 `false`로 되돌려 plan하면 로그 그룹 삭제와 단계 설정 제거가 포함된다. 삭제는 삭제 차단 검사에 걸리므로, 보관할 로그가 있으면 먼저 내보내고 Owner 승인을 받아 정확한 주소를 허용한다.

## 적용 역할 권한 (확인 결과)

- 실제 platform 적용은 단일 적용 역할이 한다(결정 문서: `docs/decisions/0001-dev-ci-single-admin-role.md`).
- 이 역할은 로그 그룹 생성·보관·태그, 로그 전달(`logs:CreateLogDelivery`, `logs:UpdateLogDelivery`), 로그 리소스 정책(`logs:PutResourcePolicy`, `logs:DescribeResourcePolicies`)을 이미 허용받았다. 따라서 이 변경에 IAM 추가는 없다.
- 확인 방법: 정책 시뮬레이션(읽기 전용)으로 확인했다.
- 실제 적용 결과는 아직 없다(NOT_RUN). 적용 때 이 권한으로 로그 그룹과 단계 설정이 만들어지는지 본다.
- AWS 쪽에서 로그 전달 구성과 CloudWatch Logs 리소스 정책이 추가되거나 수정될 수 있다. 이 저장소의 plan에는 그 변화가 나타나지 않는다(UNKNOWN). 적용 뒤 콘솔과 `aws logs describe-resource-policies`로 대조한다.
- 되돌리기 권한:
  - `logs:DeleteLogDelivery`: 로그 전달 구성을 지울 때 필요하다. 허용 여부는 이 저장소에서 확인하지 못했다(NOT_RUN).
  - `logs:DeleteResourcePolicy`: 리소스 정책을 지울 때 필요하다. 허용 여부는 이 저장소에서 확인하지 못했다(NOT_RUN).

## 시험

- `tests/devai-mcp-access-log.tftest.hcl`: 꺼짐이면 로그 그룹과 단계 설정 0, MCP 스위치가 꺼져 있으면 아무것도 생기지 않음, 켜면 보관 14일과 정확한 이름, 다른 API에 설정이 없음, 형식 전체(키와 값 7개)가 기대 map과 같음, 금지 항목(확장 request ID·IP·계정·identity 등) 없음, 켠 상태에서 MCP 단계 제한(rate 10, burst 20) 유지.
