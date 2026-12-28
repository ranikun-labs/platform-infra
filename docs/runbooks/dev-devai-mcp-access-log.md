# DEV MCP API 접근 로그와 429 측정 (RPL-450)

목적: MCP 사용 한도(분당 약 120회 근사)에 걸려 429가 얼마나 나오는지 측정한다. 지금은 HTTP API 접근 로그가 꺼져 있고 지표도 429를 따로 세지 않아 측정할 수 없다.

코드: `environments/dev/platform/devai-mcp-access-log.tf`, 적용 대상은 `devai-mcp-domain.tf`의 MCP `$default` 단계뿐이다. OAuth·문서 허브 API는 건드리지 않는다.
기본은 꺼짐이다(`devai_mcp_access_log_enabled = false`). 꺼짐이면 로그 그룹도 단계 설정도 생기지 않는다.

## 기록 항목

| 항목 | 내용 |
|---|---|
| `requestTime` | 요청 시각 |
| `status` | 응답 상태 코드(429 포함) |
| `routeKey` | 경로 키(`ANY /mcp`). 실제 경로가 아니다 |
| `integrationStatus` | 통합 상태 |
| `responseLatency` | 응답 지연 |

기록하지 않는다: IP, 계정 번호, 토큰, 쿼리 문자열, 실제 path, User-Agent, requestId, identity·authorizer 정보. 형식에 이 항목이 들어가면 시험(`tests/devai-mcp-access-log.tftest.hcl`)이 실패한다.

로그 그룹: `/aws/apigateway/<name_prefix>-devai-mcp-domains`, 보관 14일. API 이름 규칙을 그대로 따랐다.

## 429 측정: Logs Insights 조회문

429는 metric filter로 세지 않는다. 필터는 과금되는 사용자 지표를 새로 만든다. 대신 아래 조회문을 로그 그룹에서 실행한다(시간 범위를 측정 기간으로 맞춘다).

```
fields status
| filter ispresent(status)
| stats count(*) as requests by status, bin(5m)
```

429 비율은 `status = "429"` 건수를 전체 건수로 나눈다. 같은 5분 칸에서 두 값을 비교한다.

## 예상 비용 (계산식)

월 비용 ≈ (월 요청 수 × 로그 1건 크기) ÷ 10⁹ × 수집 단가(GB당) + 저장 용량 × 보관 단가

- 월 요청 수: Owner가 정한 측정 목표치를 쓴다. 이 저장소에는 적지 않는다(비공개).
- 로그 1건 크기: 실측 전까지 UNKNOWN이다. 측정 기간에 로그 그룹의 수집량을 보고 대입한다.
- 단가: AWS 공개 가격표(CloudWatch Logs, 서울)를 그때 읽어 넣는다. 이 문서에는 수치를 적지 않는다.
- 고객 지표(metric filter)를 쓰지 않으므로 지표 비용은 0이다.

## 켜는 순서 (Owner 승인 후)

1. 적용 입력(operator tfvars 또는 `TF_VAR_*`)에 `devai_mcp_domains_enabled=true`와 `devai_mcp_access_log_enabled=true`를 넣는다. 이 값을 `dev-pinned.tfvars`에 넣지 않는다. 그 파일은 저장소에서 스위치를 켜는 것이 된다.
2. plan 결과를 본다. 기대 변경: 로그 그룹 생성 1개, MCP `$default` 단계 변경 1개(접근 로그 설정 추가). 그 밖의 변경이 있으면 적용하지 않는다.
3. Owner 승인 후 적용한다.
4. 정상 요청을 몇 건 보낸 뒤 로그 그룹에 항목이 생기는지, 형식 필드가 위 다섯 개뿐인지 확인한다.

## 되돌리기

- 변수를 `false`로 되돌려 plan하면 로그 그룹 삭제와 단계 설정 제거가 포함된다. 삭제는 삭제 차단 검사에 걸리므로, 보관할 로그가 있으면 먼저 내보내고 Owner 승인을 받아 정확한 주소를 허용한다.

## 적용 역할 권한 (확인 결과)

- 이 저장소에서 platform 적용 역할(`dev-infra-apply` environment의 역할)의 권한 정의를 찾지 못했다(UNKNOWN). 그래서 "정확히 무엇이 없는지"를 여기서 확정하지 못했다.
- 이 변경이 요구하는 최소 권한(추정): `logs:CreateLogGroup`, `logs:PutRetentionPolicy`, `logs:TagResource`, `logs:ListTagsForResource`, `logs:DescribeLogGroups`, 되돌리기용 `logs:DeleteLogGroup`. 대상은 `arn:aws:logs:<region>:<계정>:log-group:/aws/apigateway/<name_prefix>-devai-mcp-domains`(및 `:*`)로 한정한다.
- API Gateway가 이 로그 그룹에 쓰려면 로그 리소스 정책(`logs:PutResourcePolicy`)이 필요한지는 이 저장소에서 확인하지 못했다(UNKNOWN). 적용 때 거부되면 그 권한이 필요한지 본다.
- 권한 추가는 이 PR에 넣지 않고 보고 후 결정한다.

## 시험

- `tests/devai-mcp-access-log.tftest.hcl`: 꺼짐이면 로그 그룹과 단계 설정 0, MCP 스위치가 꺼져 있으면 아무것도 생기지 않음, 켜면 보관 14일과 정확한 이름, 다른 API에 설정이 없음, 형식 필드가 정확히 다섯 개, 금지 항목 없음.
