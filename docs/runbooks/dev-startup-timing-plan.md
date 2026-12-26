# DEV 기동 시간 계측 계획 (Gateway·Carelog)

목적: DEV 서비스를 깨운 뒤 사용 가능해지기까지 걸리는 시간을 구간별로 나눠 재서, 어느 구간이 긴지 실측으로 확인한다. 이 문서는 병목 원인을 정하지 않는다. 실측 전에는 어떤 구간도 원인으로 단정하지 않는다.

상태: 계획만 작성했다. 실측은 AWS 읽기 권한이 있는 세션에서 해야 하므로 **NOT_RUN**이다.

## 구간

| # | 구간 | 시작 신호 | 끝 신호 | 어디서 읽나 | 필요한 읽기 권한 | 반복 |
|---|---|---|---|---|---|---|
| 1 | 기동 요청 | 대수 변경 요청 시각: CloudTrail `UpdateService` 이벤트 시각 | desiredCount가 1 이상으로 처음 관측된 시각 | CloudTrail 이벤트, `ecs describe-services`를 5초 간격으로 폴링, 서비스 이벤트 | `cloudtrail:LookupEvents`, `ecs:DescribeServices` | 3회 이상 |
| 2 | ECS Task 시작 | 1번 끝 | Task `createdAt` | `ecs describe-tasks` `createdAt` | `ecs:ListTasks`, `ecs:DescribeTasks` | 3회 이상 |
| 3 | 이미지 다운로드 | Task `pullStartedAt` | Task `pullStoppedAt` | `ecs describe-tasks` | 2번과 같음 | 3회 이상 |
| 4 | Spring Boot 시작 | Task `startedAt` | 앱 준비 로그 줄 | 앱 로그 그룹 `FilterLogEvents`(Spring Boot 시작 완료 줄) | `logs:FilterLogEvents`(해당 로그 그룹) | 3회 이상 |
| 5 | DB 연결·Aurora 재개 | 앱의 DB 연결 시도 로그 줄 | DB 연결 성공 로그 줄, 또는 Aurora 재개 지표 `ServerlessDatabaseCapacity`가 0보다 커진 첫 시각(RDS 이벤트로 교차 확인) | 앱 로그, CloudWatch `AWS/RDS` `ServerlessDatabaseCapacity`, RDS 이벤트 | `logs:FilterLogEvents`, `cloudwatch:GetMetricStatistics`, `rds:DescribeEvents` | 3회 이상 |
| 6 | Target Group Health | Task 등록 시각 | Health `healthy` 시각 | `elbv2 describe-target-health` | `elasticloadbalancing:DescribeTargetHealth` | 아래 "대체 신호" 참고 |
| 7 | 최초 정상 응답 | 요청 전송 시각 | 공개 주소가 2xx·3xx를 응답한 시각 | 공개 주소에 인증 없는 GET(시간 기록만, 응답 본문은 저장하지 않음) | 없음 | 1분 간격 재시도 |

## Target Group 확인 결과

- `environments/dev/platform/variables.tf`의 `enable_alb` 기본값은 `true`다.
- 실제 DEV 예시 설정(`dev-live-preserve.auto.tfvars.example`)은 `enable_alb = false`이고 "Live DEV has no public ALB"라고 적혀 있다. 공개 경로는 Cloudflare Tunnel 하나다.
- 따라서 DEV에 Target Group이 있는지는 **적용된 tfvars에 따라 다르고, 이 저장소만으로는 확인할 수 없다 (UNKNOWN)**.
- Target Group이 없으면 6번 구간은 측정하지 않는다. 대신 "Tunnel 커넥터 연결 시각"(cloudflared 로그의 연결 등록 줄)을 대체 신호로 쓰고, 이 신호는 Target Group과 같은 의미가 아니라고 표에 따로 적는다.

## 기록 규칙

- 구간마다 시작·끝 시각을 UTC로 적고 차이를 초 단위로 적는다.
- `deployments[].createdAt`은 기동 요청 시각으로 쓰지 않는다. 대수만 바꾸면 새 배포가 생기지 않으므로 그 값은 과거 배포 시각일 수 있다.
- 한 번의 깨우기 실측을 한 행으로 쓴다. 3회 이상 반복해 최솟값·중앙값·최댓값을 적는다.
- 신호를 읽지 못하면 값을 추정하지 않고 UNKNOWN으로 적는다.
- 계정 번호, 주소 전체, 토큰, 응답 본문은 문서와 출력에 남기지 않는다.

## 결과 표 (실측 후 채움)

| 실측 시각(UTC) | 1 기동 요청 | 2 Task 시작 | 3 이미지 | 4 Spring Boot | 5 DB·Aurora | 6 Target Health | 7 최초 응답 | 비고 |
|---|---|---|---|---|---|---|---|---|
| (NOT_RUN) | | | | | | | | |

## 다음 단계

1. AWS 읽기 권한이 있는 세션에서 Gateway와 Carelog를 각각 3회 깨워 위 표를 채운다.
2. 가장 긴 구간의 원인은 실측 값을 본 뒤 따로 확인한다. 이 문서에서 원인을 말하지 않는다.
3. 측정 과정에서 쓰는 권한은 읽기 전용만 쓴다. 새 IAM 권한이나 알람 변경이 필요하면 별도 승인을 받는다.
