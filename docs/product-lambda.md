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

### 1.2 경로 규칙 (Gateway가 보내는 주소 기준)

Gateway가 이 API로 보내는 주소가 route 키와 같아야 한다. 아래 값은 platform-services dev 코드에서 확인한 사실이다(코디네이터 확인 사항, 이 저장소에서 재검증하지 않음).

| 제품 | Gateway 공개 주소 | Gateway가 보내는 주소(upstream) | `route_path_prefix` | route 예 |
|---|---|---|---|---|
| Finance | `/api/finance/**` (stripPrefix 1) | `/finance/...` | `/finance/` | `GET /finance/journals/{journalId}` |
| Carelog | `/api/**` (그대로 전달) | `/api/v1/...` | `/api/v1/` | `GET /api/v1/relations/{relationPublicId}/journals/{journalPublicId}` |

- 접두사는 루트가 고정한다. 다른 접두사의 route는 거부한다.
- `{name}`은 세그먼트 전체 하나만 허용하고 이름은 영문·숫자·`_`만 쓴다. `{proxy+}`, `*`, `$default`, `ANY`, `..`, 빈 세그먼트, 끝 슬래시는 거부한다.
- Carelog의 `internal` 경로(예: `/internal/identity/claims`, `/api/v1/internal/...`)는 route로 등록하지 못한다. 이 API는 공개 경로만 받는다.
- Carelog 핸들러가 `/api/v1`을 스스로 제거하도록 별도로 고치는 중이다. 그러므로 도메인 base path 매핑은 이 구성에서 필요 없다. API route는 Gateway가 보내는 주소(`/api/v1/...`)를 그대로 쓴다.

### 1.1 기본값과 안전 장치

| 항목 | 값 | 이유 |
|---|---|---|
| 실행 시간 | 29초 | HTTP API 통합 제한 30초 안에 둔다 |
| 메모리 | 1024 MB | RPL-536 측정값 |
| 패키지 | zip을 S3 경유 | Finance zip 약 72 MB |
| SnapStart | 꺼짐 | 스냅샷에 초기화 중 적재된 비밀이 남을 수 있다 |
| VPC | 꺼짐(`vpc_subnet_ids` 비어 있음) | NAT를 만들지 않는다 |
| 경로 | 제품별 접두사(Finance `/finance/`, Carelog `/api/v1/`)로 시작하는 route만. 한 칸짜리 `{name}` 변수만 허용 | `ANY`, `$default`, `{proxy+}`, `*`, `..`, 빈 세그먼트, 끝 슬래시, `internal` 세그먼트 거부 |
| 호출 권한 | route마다 1개, 그 API의 실행 ARN과 alias로 한정 | `*` principal과 API 전체 권한 없음 |
| 실행 역할 | 권한 경계(`dev-boundary`) 적용, 정책은 관심사별 인라인, 자원은 정확한 ARN | 와일드카드 자원 없음(로그 그룹의 `:*`는 예외로 로그 스트림 범위) |
| 비밀 | ARN과 읽기 권한만. 이 구성은 비밀 값을 받지 않는다 | 비밀 전달 방식 미해결 |
| 환경변수 | 제품 루트의 비밀 아닌 이름 목록(`environment_allowed_keys`)에 있는 키만 허용. 목록 밖 키는 켜기 단계에서 거부. 값에 `://사용자:비밀번호@`(사용자 없는 `://:비밀번호@` 포함) 또는 JDBC `password=`·`pwd=`가 있으면 허용된 키라도 거부(오류 메시지에 값을 출력하지 않음) | 이름과 패턴 검사는 비밀을 모두 잡지 못한다. 비밀이 아닌 모양의 값은 통과할 수 있다(알려진 한계) |
| 비밀 계정·리전 | 비밀 ARN과 DynamoDB 테이블 ARN은 이 스택의 계정과 리전과 같아야 한다. `?`, `*`, `..`, `//` 거부 | 다른 계정·리전 자원 읽기 차단(시험으로 확인) |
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
3. 기능 끄기: `enabled = false`로 apply하면 함수, API, 실행 역할과 **CloudWatch 로그 그룹도 삭제된다**. 1번과 2번이 끝난 뒤에만 한다. 이 순서를 어기면 Gateway가 없는 API를 가리킨다.
   - 로그가 필요하면(장애 조사, 감사) `enabled = false`를 하지 않는다. 함수를 끄는 대신 1번(Gateway 복귀)만 하고 로그 그룹을 남긴다.
   - 로그 보존 방식(보존 기간, 내보내기, 삭제 전 보관)은 **Owner 미정**이다. 정해질 때까지 로그 그룹을 지우는 apply는 승인 없이 하지 않는다.
4. ECS 복귀 확인: ECS 서비스가 그대로 살아 있는지 확인한다(이 구성은 ECS를 바꾸지 않는다).

## 4. 제한

- HTTP API 통합 제한 30초. 함수 제한 29초로 맞췄다. 이보다 긴 작업은 이 경로에 두지 않는다.
- Aurora Serverless v2는 0 ACU에서 깨어나는 데 약 15초가 걸린다(RPL-437). 오래 멈춘 뒤에는 30초를 넘을 수 있어 API 제한과 부딪힐 수 있다. 이 값은 측정하지 않았다(UNKNOWN).
- 예약 동시성은 계정의 미예약 동시성 풀을 줄인다. 계정 한도 값은 확인하지 않았다(UNKNOWN).
- 각 Lambda 인스턴스는 연결 풀 2개를 쓴다고 가정한다. 실제 풀 크기는 앱 설정으로 확인해야 한다(UNKNOWN).
- API에 스로틀, 접근 로그, CORS 설정은 넣지 않았다. 브라우저 호출이 필요하면 별도 변경이 필요하다.
- 로그 그룹 보존: 보존 방식은 Owner 미정이다(3절).
- SnapStart: `snap_start = true`를 막는 승인 장치가 코드에 없다. 켜기 전 Owner 검토는 절차로만 막는다(알려진 한계).
- 연결 예산: `2 pools × reserved_concurrency ≤ db_connection_limit`은 pools=2를 코드 상수로 가정한다. 앱 설정과 대조하지 않았고, 다른 제품과 ECS의 연결 합계는 보지 않는다.
- 시험 범위: `terraform test`는 mock provider로 계획 값만 본다. 실제 IAM 평가, 실제 API Gateway 라우팅, 실제 Secrets Manager 조회는 확인하지 않았다.

### 4.1 ARN 형식과 출처

| ARN | 형식 | 출처 | 확인 상태 |
|---|---|---|---|
| lambda permission `source_arn` | `<api 실행 ARN>/$default/<METHOD><등록 경로>` (`{name}`은 그대로) | AWS Lambda 개발자 안내 "API Gateway에서 Lambda 호출"의 `arn:aws:execute-api:<region>:<acct>:<api-id>/<stage>/<METHOD>/` 형식(REST 예시) | 형식의 큰 틀만 확인. `$default` 대 `default` 표기와 HTTP API의 `{name}` 자리표시자 표기는 **실제 AWS에서 확인 필요** |
| Gateway 호출 정책 `Resource` | `<api 실행 ARN>/$default/<METHOD><경로, {name}을 *로>` | 위와 같은 형식 + IAM 와일드카드 규칙 | 와일드카드 `*`가 `/`를 포함한다는 규칙은 이 세션에서 문서로 확인하지 못했다(**실제 AWS에서 확인 필요**). 대신 등록된 route가 없는 경로는 API에 도달하지 않으므로 정책 범위는 등록된 route 수준으로 제한된다 |

- AWS 콘솔 문서 본문은 이 세션에서 열리지 않았다(동적 페이지). 위 "확인 필요" 항목은 단언하지 않는다.
- 이 결정은 실제 호출 시험에서 확인해야 한다. 확인 전에는 켜지 않는다.

## 5. 켜기 전 필요한 것 (순서대로)

1. **비밀 전달 방식(차단 항목).** 현재 핸들러는 환경변수로 비밀을 읽는다. 이 구성은 비밀 값을 받지 않고, 환경변수는 비밀 아닌 이름 목록과 값 검사만 통과시키므로 전달 경로가 정해질 때까지 `enabled = true`가 실패한다. Owner가 방식(예: 실행 시 비밀 조회 또는 ECS와 같은 주입)을 정하고 `secret_delivery_ready`를 true로 바꿔야 한다.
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

- `modules/product-lambda`: `terraform test` 34건 통과(mock provider, AWS 호출 0). 경로·접두사·internal·끝 슬래시·{proxy+} 거부, 두 제품 실제 주소, 두 ARN 문자열, 계정정보 URL(사용자 없는 형태 포함), `pwd=`를 포함한다.
- `environments/dev/finance-lambda`: `terraform test` 3건 통과.
- `environments/dev/carelog-lambda`: `terraform test` 3건 통과.
- 검수 수정 전후: 이전 HEAD에서는 ENCRYPTION_KEY, DATABASE_URL(계정정보 포함), 허용 키의 계정정보 URL이 모두 통과했다(시험이 "Missing expected failure"로 실패). 수정 후에는 모두 거부된다.
- `terraform fmt -check -recursive`: 저장소 전체 통과.
- CI(`terraform-validate.yml`): 두 루트를 matrix에 추가하고 모듈 시험 단계를 추가했다. 기존 항목은 바꾸지 않았다. apply 워크플로에는 넣지 않았다.
- 실행하지 않음(NOT_RUN): 실제 AWS plan·apply, backend 연결, Gateway 연결 시험, 실제 호출 시험.
