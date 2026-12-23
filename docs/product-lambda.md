# 제품 Lambda 준비 구성: Finance·Carelog (RPL-643, Draft)

목표: Finance(RPL-637)와 Carelog(RPL-638) API를 Lambda에서 켜고 되돌릴 수 있게 Terraform 구성을 기본 꺼짐으로 준비한다. ECS 서비스와 Aurora는 그대로 둔다. 같은 구성을 PostgreSQL 중간 단계와 나중의 DynamoDB 단계 양쪽에서 쓴다.

현재 상태: Terraform 코드와 mock 시험만 있다. AWS apply, backend 연결, plan(실제 상태), Secret 값 주입, Gateway 라우팅 변경, 배포는 하지 않았다. 켜기는 아래 "켜기 전 필요한 것"이 모두 끝난 뒤에만 한다.

## 1. 구조

| 경로 | 역할 |
|---|---|
| `modules/product-lambda` | 함수, 게시 버전, alias `live`, 실행 역할, 로그 그룹, 전용 HTTP API, route별 호출 권한, 예약 동시성 검사 |
| `environments/dev/finance-lambda` | Finance 값 고정(java21, `labs.ranikun.finance...`), state key `dev/finance-lambda/terraform.tfstate` |
| `environments/dev/carelog-lambda` | Carelog 값 고정(java17, `carelog.carelog...`), state key `dev/carelog-lambda/terraform.tfstate` |

- `enabled = false`(기본)이면 두 루트 모두 자원 0개다.
- 기존 `environments/dev/finance`, `carelog`, `shared`, `identity-lambda`, `finance-bootstrap`은 바꾸지 않았다.
- 호출 경로: 호출자 → Gateway(실행 역할) → 전용 HTTP API(route별 AWS_IAM) → alias `live` → 함수.
- Gateway 호출 허용 정책은 output(`gateway_invoke_policy_json`)으로만 낸다. Gateway 역할에 붙이는 것은 별도 변경이다.

### 1.1 기본값과 안전 장치

| 항목 | 값 | 이유 |
|---|---|---|
| 실행 시간 | 29초 | HTTP API 통합 제한 30초 안에 둔다 |
| 메모리 | 1024 MB | RPL-536 측정값 |
| 패키지 | zip을 S3 경유 | Finance zip 약 72 MB |
| SnapStart | 꺼짐 | 스냅샷에 초기화 중 적재된 비밀이 남을 수 있다 |
| VPC | 꺼짐(`vpc_subnet_ids` 비어 있음) | NAT를 만들지 않는다 |
| 경로 | 정확한 route만(`METHOD /api/v1/<path>`) | `ANY`, `$default`, `{proxy+}`, 와일드카드 거부 |
| 호출 권한 | route마다 1개, 그 API의 실행 ARN과 alias로 한정 | `*` principal과 API 전체 권한 없음 |
| 실행 역할 | 권한 경계(`dev-boundary`) 적용, 정책은 관심사별 인라인, 자원은 정확한 ARN | 와일드카드 자원 없음(로그 그룹의 `:*`는 예외로 로그 스트림 범위) |
| 비밀 | ARN과 읽기 권한만. 값은 state와 환경변수에 넣지 않는다 | 비밀 전달 방식 미해결 |
| 비밀 이름 | `ranikun/dev/<제품>/` 접두사만 허용 | 다른 제품 비밀 읽기 차단(시험으로 확인) |
| 동시성 | 필수 입력. PostgreSQL이면 `2 × reserved_concurrency ≤ db_connection_limit` | 연결 풀 2개 × 동시성이 DB 연결 예산을 넘지 않게 한다 |
| 비밀 준비 확인 | `secret_delivery_ready = true` 아니면 `enabled = true`가 실패 | 비밀 전달이 준비되지 않은 상태로 켜지지 않게 한다 |

## 2. 켜는 순서 (Owner 승인 후)

1. 확인: 2절 "켜기 전 필요한 것"의 항목이 모두 끝났는지 본다.
2. 게시: 제품 zip을 S3에 올리고 SHA-256(base64)을 계산한다. 새 zip은 새 버전을 낸다.
3. 값 확인: `enabled = false` 상태로 plan을 떠서 0개 생성인지 확인한다. (plan은 Owner가 실행 허가한 뒤에만 한다.)
4. 비밀: Owner가 비밀 값을 비밀 저장소에 넣는다. Terraform에는 ARN만 넣는다.
5. 켜기: `enabled = true`, `secret_delivery_ready = true`로 apply한다. alias `live`가 최신 게시 버전을 가리킨다.
6. 호출 확인: AWS_IAM 서명 없이 호출하면 403이어야 한다. 서명된 요청으로 route 응답을 확인한다.
7. Gateway 연결: Gateway 역할에 `gateway_invoke_policy_json`을 붙이고, 제품 경로 하나만 Lambda로 보낸다. (별도 상태, 별도 승인)
8. 점진 전환: 경로 단위로 늘린다. 전체 전환 뒤에도 ECS는 바로 지우지 않는다.

## 3. 되돌리는 순서

1. 호출 경로 먼저: Gateway의 제품 경로를 ECS로 되돌린다. (Gateway 변경, 별도 승인)
2. 버전 되돌리기: `alias_version`에 이전 게시 버전 번호를 넣어 apply한다. alias만 바뀌고 함수 코드는 그대로다.
3. 기능 끄기: `enabled = false`로 apply하면 함수·API·역할이 삭제된다. 1번이 끝난 뒤에만 한다. 이 순서를 어기면 Gateway가 없는 API를 가리킨다.
4. ECS 복귀 확인: ECS 서비스가 그대로 살아 있는지 확인한다(이 구성은 ECS를 바꾸지 않는다).

## 4. 제한

- HTTP API 통합 제한 30초. 함수 제한 29초로 맞췄다. 이보다 긴 작업은 이 경로에 두지 않는다.
- Aurora Serverless v2는 0 ACU에서 깨어나는 데 약 15초가 걸린다(RPL-437). 오래 멈춘 뒤에는 30초를 넘을 수 있어 API 제한과 부딪힐 수 있다. 이 값은 측정하지 않았다(UNKNOWN).
- 예약 동시성은 계정의 미예약 동시성 풀을 줄인다. 계정 한도 값은 확인하지 않았다(UNKNOWN).
- 각 Lambda 인스턴스는 연결 풀 2개를 쓴다고 가정한다. 실제 풀 크기는 앱 설정으로 확인해야 한다(UNKNOWN).
- API에 스로틀, 접근 로그, CORS 설정은 넣지 않았다. 브라우저 호출이 필요하면 별도 변경이 필요하다.

## 5. 켜기 전 필요한 것 (순서대로)

1. **비밀 전달 방식(차단 항목).** 현재 핸들러는 환경변수로 비밀을 읽는다. 이 구성은 환경변수에 비밀을 넣지 않으므로 전달 경로가 정해질 때까지 `enabled = true`가 실패한다. Owner가 방식(예: 실행 시 비밀 조회 또는 ECS와 같은 주입)을 정하고 `secret_delivery_ready`를 true로 바꿔야 한다.
2. **권한 경계 정책(차단 항목).** 제품별 `dev-boundary` 정책 ARN이 있어야 한다. Finance 부트스트랩의 실행 경계(`…-execution`)는 ECS 실행 역할용 내용(이미지 pull, ECS 로그 스트림)이라 Lambda 실행 역할에 그대로 쓰면 권한이 맞지 않는다. Carelog ECS 경계는 tfvars로 지정되는 값이며, Lambda용 경계는 저장소에서 확인하지 않았다(NOT_CHECKED). Owner 또는 관리자 경로에서 Lambda용 경계를 정한 뒤 ARN을 넣는다.
3. **Owner 값.** 예약 동시성, Aurora 연결 예산(`db_connection_limit`, Aurora `max_connections` 확인 필요), route 목록(제품 검토), 비밀 ARN 목록을 정한다.
4. **VPC 연결(Aurora 접속에 필수).** 현재 구성은 non-VPC다. Aurora에 닿으려면 다음이 필요하다.
   - Lambda 보안 그룹 → 공유 `database` 보안 그룹의 인바운드 규칙 1개(포트 5432). `shared`의 보안 그룹은 이번에 바꾸지 않았다. 이 규칙은 `shared`의 `database_ingress_security_group_ids`로 추가하는 별도 변경이다.
   - 함수가 ENI를 만들 권한: Owner가 승인한 관리형 정책(예: `AWSLambdaVPCAccessExecutionRole`)을 `vpc_execution_policy_arn`으로 넣는다. 이 정책은 AWS 관리형 와일드카드 자원을 쓰므로 여기서 직접 쓰지 않았다.
   - NAT는 만들지 않는다. 대신 Secrets Manager와 CloudWatch Logs에 닿을 VPC 인터페이스 엔드포인트가 필요하다. **고정비가 발생한다. 금액은 확인하지 않았다(NOT_MEASURED).**
5. **Gateway 호출 정책 연결.** `gateway_invoke_policy_json`을 Gateway 역할에 붙이는 별도 상태 변경. 이번에 하지 않았다.
6. **CI/CD apply 권한.** 새 Lambda·API·역할 이름을 apply 역할이 만들 수 있는지 확인하지 않았다(NOT_CHECKED). 현재 부트스트랩 경계는 ECS 이름 기준이다. 권한 확장은 관리자 경로다.
7. **zip 게시 경로.** Finance·Carelog 빌드가 S3에 zip을 올리고 해시를 넘기는 절차가 아직 없다.
8. **Identity 등 다른 Lambda와의 관계.** 이 구성은 identity-lambda와 공용 API를 건드리지 않는다. 같은 도메인 경로를 쓰는 경우 API 경로 우선순위를 따로 확인해야 한다.

## 6. Owner 승인 목록

- 전체 켜기(`enabled = true`) 각 제품별
- 비밀 전달 방식 확정과 `secret_delivery_ready`
- 권한 경계 정책 생성 또는 지정
- 예약 동시성 값, Aurora 연결 예산
- VPC 연결(보안 그룹 규칙, 관리형 ENI 정책, 엔드포인트 고정비)
- Gateway 역할에 호출 정책 연결
- 운영(PROD) 적용은 이 구성의 범위가 아니다. 운영 DB·클러스터 변경은 별도 승인이다.

## 7. 비용

확인한 값이 없다(NOT_MEASURED). 발생 가능한 고정비는 VPC 인터페이스 엔드포인트다. 호출당 비용(Lambda, API Gateway)과 로그 비용은 측정하지 않았다.

## 8. 검증(이번 변경)

- `modules/product-lambda`: `terraform test` 9건 통과(mock provider, AWS 호출 0).
- `environments/dev/finance-lambda`: `terraform test` 3건 통과.
- `environments/dev/carelog-lambda`: `terraform test` 3건 통과.
- `terraform fmt -check -recursive`: 저장소 전체 통과.
- CI(`terraform-validate.yml`): 두 루트를 matrix에 추가하고 모듈 시험 단계를 추가했다. 기존 항목은 바꾸지 않았다. apply 워크플로에는 넣지 않았다.
- 실행하지 않음(NOT_RUN): 실제 AWS plan·apply, backend 연결, Gateway 연결 시험, 실제 호출 시험.
