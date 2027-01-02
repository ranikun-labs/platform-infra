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
| SnapStart | 켜짐(Java 기본값). 끄려면 `snap_start_disabled_reason` 필수 | Java는 기본 적용(RPL-647). Finance·Carelog는 초기화 비밀·DB 연결 때문에 끈다(13절) |
| VPC | 꺼짐(`vpc_subnet_ids` 비어 있음) | NAT를 만들지 않는다 |
| 경로 | 제품별 접두사(Finance `/finance/`, Carelog `/api/v1/`)로 시작하는 route만. 한 칸짜리 `{name}` 변수만 허용 | `ANY`, `$default`, `{proxy+}`, `*`, `..`, 빈 세그먼트, 끝 슬래시, `internal` 세그먼트 거부 |
| 호출 권한 | route마다 1개, 그 API의 실행 ARN과 alias로 한정 | `*` principal과 API 전체 권한 없음 |
| 실행 역할 | 권한 경계(`dev-boundary`) 적용, 정책은 관심사별 인라인, 자원은 정확한 ARN | 와일드카드 자원 없음(로그 그룹의 `:*`는 예외로 로그 스트림 범위) |
| 비밀 | ARN과 읽기 권한만. 이 구성은 비밀 값을 받지 않는다. 위치 맵(`protected_value_refs`)을 `APP_PROTECTED_VALUE_REFS`로 전달(9절) | 앱이 그 계약을 읽는 코드는 제품 쪽 작업이다. `secret_delivery_ready`가 확인 전까지 차단 |
| 환경변수 | 제품 루트의 비밀 아닌 이름 목록(`environment_allowed_keys`)에 있는 키만 허용. 목록 밖 키는 켜기 단계에서 거부. 값에 `://사용자:비밀번호@`(사용자 없는 `://:비밀번호@` 포함) 또는 JDBC `password=`·`pwd=`가 있으면 허용된 키라도 거부(오류 메시지에 값을 출력하지 않음) | 이름과 패턴 검사는 비밀을 모두 잡지 못한다. 비밀이 아닌 모양의 값은 통과할 수 있다(알려진 한계) |
| 비밀 계정·리전 | 비밀 ARN과 DynamoDB 테이블 ARN은 이 스택의 계정과 리전과 같아야 한다. `?`, `*`, `..`, `//` 거부 | 다른 계정·리전 자원 읽기 차단(시험으로 확인) |
| 비밀 이름 | `ranikun/dev/<제품>/` 접두사만 허용 | 다른 제품 비밀 읽기 차단(시험으로 확인) |
| 동시성 | 필수 입력. PostgreSQL이면 `reserved_concurrency × db_pool_size ≤ db_connection_limit` | 실행 환경 수(동시성) × 환경당 최대 풀 크기가 DB 연결 예산을 넘지 않게 한다 |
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
2. 버전 되돌리기: 배포 도구의 되돌리기(`mode=rollback`, 이전 게시 버전 번호)로 `live`를 옮긴다. `alias_version`을 바꿔 apply하는 옛 방법은 이제 동작하지 않는다. 별칭은 `ignore_changes`로 배포 도구가 소유하고, `alias_version`은 처음 만들 때만 쓴다(첫 생성 때는 비운다). 함수 코드(`s3_bucket`·`s3_key`·`s3_object_version`·`source_code_hash`)는 첫 생성 뒤 배포 도구가 소유한다(RPL-647, document-hub와 같은 방식). 첫 생성 때만 입력한 S3 키와 해시를 쓰고, 그 뒤 Terraform plan은 이 필드를 무시한다. 설정(환경 변수, 메모리, SnapStart 등)은 계속 Terraform이 소유한다. 설정만 바꿔 apply하면 `publish = true`로 새 버전이 생기지만 `live`는 옮겨지지 않는다. 옮기는 것은 배포 도구다. 그 시점에 `$LATEST`에는 배포 도구가 마지막으로 올린 코드가 있으며, 입력 zip과 다를 수 있다. 배포 도구를 켜기 전에 배포 역할과 되돌리기를 준비한다(`enabled = true` 전).
3. 기능 끄기: `enabled = false`로 apply하면 함수, API, 실행 역할과 **CloudWatch 로그 그룹도 삭제된다**. 1번과 2번이 끝난 뒤에만 한다. 이 순서를 어기면 Gateway가 없는 API를 가리킨다.
   - 로그가 필요하면(장애 조사, 감사) `enabled = false`를 하지 않는다. 함수를 끄는 대신 1번(Gateway 복귀)만 하고 로그 그룹을 남긴다.
   - 로그 보존 방식(보존 기간, 내보내기, 삭제 전 보관)은 **Owner 미정**이다. 정해질 때까지 로그 그룹을 지우는 apply는 승인 없이 하지 않는다.
4. ECS 복귀 확인: ECS 서비스가 그대로 살아 있는지 확인한다(이 구성은 ECS를 바꾸지 않는다).

## 4. 제한

- HTTP API 통합 제한 30초. 함수 제한 29초로 맞췄다. 이보다 긴 작업은 이 경로에 두지 않는다.
- Aurora Serverless v2는 0 ACU에서 깨어나는 데 약 15초가 걸린다(RPL-437). 오래 멈춘 뒤에는 30초를 넘을 수 있어 API 제한과 부딪힐 수 있다. 이 값은 측정하지 않았다(UNKNOWN).
- 예약 동시성은 계정의 미예약 동시성 풀을 줄인다. 계정 한도 값은 확인하지 않았다(UNKNOWN).
- 실행 환경 하나는 Hikari 풀 하나(최대 `db_pool_size` 연결)를 쓴다. 실행 환경 수의 상한은 `reserved_concurrency`다. 실제 풀 크기는 앱 설정으로 확인해야 한다(UNKNOWN).
- API에 스로틀, 접근 로그, CORS 설정은 넣지 않았다. 브라우저 호출이 필요하면 별도 변경이 필요하다.
- 로그 그룹 보존: 보존 방식은 Owner 미정이다(3절).
- SnapStart: 기본 켜짐(RPL-647). 끌 때는 사유 문자열이 필수다. 사유가 사실인지는 코드가 검사하지 않는다(알려진 한계, Owner 검토 절차에 의존).
- 연결 예산: PostgreSQL이면 `reserved_concurrency × db_pool_size ≤ db_connection_limit`을 plan에서 강제한다(10절). 풀 크기는 입력이고 앱 환경변수로 전달하지만, 앱 설정과 실제로 맞는지는 확인하지 않았다(UNKNOWN). 다른 제품과 ECS의 연결 합계는 보지 않는다.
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
2. **권한 경계 정책(차단 항목).** 제품별 `dev-boundary` 정책 ARN이 있어야 한다. 후보 정의는 `release-boundaries/lambda-exec-boundary.tf`(finance·carelog만, 제품 경로·자기 함수 로그 그룹으로 제한)다. Finance 부트스트랩의 실행 경계(`…-execution`)는 ECS 실행 역할용 내용(이미지 pull, ECS 로그 스트림)이라 Lambda 실행 역할에 그대로 쓰면 권한이 맞지 않는다. Carelog ECS 경계는 tfvars로 지정되는 값이며, Lambda용 상한은 `lambda-exec-boundary.tf`에 finance·carelog 것이 있다. AWS에 적용됐는지는 확인하지 않았다(NOT_RUN). Owner 또는 관리자 경로에서 적용한 뒤 ARN을 넣는다.
   - 지원 범위: 이 상한은 아직 VPC를 쓰지 않는 `db_type = none` 함수만 지원한다. PostgreSQL(VPC 필수)과 DynamoDB 함수는 권한이 없어 생성 또는 실행에서 실패할 것으로 본다(실제 AWS 확인은 하지 않음). 계획은 통과하므로 계획 성공을 근거로 삼지 않는다. 상한에 권한을 추가하는 PR을 먼저 병합하고 적용한다.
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
- CI(`terraform-validate.yml`): 두 루트를 matrix에 추가했다. 모듈 시험 단계는 matrix의 `finance-lambda` 항목에서만 한 번 실행된다(`if: matrix.root == 'finance-lambda'`). 다른 항목에서는 모듈 시험이 돌지 않는다. 기존 항목은 바꾸지 않았다. apply 워크플로에는 넣지 않았다.
- 실행하지 않음(NOT_RUN): 실제 AWS plan·apply, backend 연결, Gateway 연결 시험, 실제 호출 시험.

## 9. 비밀값 전달 (protected values)

**계약.** 모듈은 값을 다루지 않는다. 제품 루트가 `protected_value_refs`(Spring 속성 이름 → Secrets Manager ARN 또는 `ARN#JSON키`)를 넘기면, 모듈이 그것을 환경변수 `APP_PROTECTED_VALUE_REFS`(JSON 객체)로 만든다. 앱은 시작할 때 이 위치를 읽어 비밀 값을 가져오고, 하나라도 못 읽으면 시작을 멈춘다. 환경변수와 state에는 위치만 있고 값은 없다.

**plan에서 강제하는 것.**
- 위치로 쓰는 모든 ARN은 `secret_arns`에 정확히 같은 문자열로 있어야 한다(함수 precondition).
- `secret_arns`의 모든 이름은 `ranikun/dev/<제품>/` 접두사로 시작해야 한다(정책 precondition). 그래서 위치 맵도 같은 제품 안으로 제한된다.
- ARN은 와일드카드(`*`, `?`)와 `..`, `//`를 거부한다. 속성 이름은 Spring 속성 형식만 허용한다.
- 제품 루트의 `environment`에 모듈 소유 이름(`APP_PROTECTED_VALUE_REFS`, `SPRING_DATASOURCE_HIKARI_MAXIMUM_POOL_SIZE`, `SPRING_DATASOURCE_HIKARI_MINIMUM_IDLE`, `SPRING_DATASOURCE_HIKARI_IDLE_TIMEOUT`)을 넣으면, 위치 맵과 풀 설정이 생성되는지와 무관하게 거부한다. 두 루트의 허용 목록에는 이 이름을 넣지 않는다.
- 이름에 `secret`, `passw`, `pwd`, `private_key`, `signing_key`, `credential`, `api_key`, 또는 `_KEY`로 끝나는 이름(예: `JWT_KEY`)은 허용 목록에 있어도 평문 `environment`로 거부한다.

**권한.**
- 읽기: `secretsmanager:GetSecretValue`를 `secret_arns`의 정확한 ARN에만 준다. 와일드카드 자원 없음.
- KMS: 비밀이 고객 관리 KMS 키로 암호화되어 있으면 `secret_kms_key_arn`에 그 키 ARN 하나를 넣는다. 그러면 `kms:Decrypt`만 그 키에 주고, 조건 `kms:ViaService = secretsmanager.<리전>.amazonaws.com`을 붙인다. 키 리전이 스택 리전과 다르면 거부한다. AWS 관리형 키(`aws/secretsmanager`)는 이 권한이 필요 없다는 것이 일반 동작이며, **실제 AWS에서 확인 필요**.

**켜는 조건 (모두 충족해야 `enabled = true`).**
1. `secret_delivery_ready = true`: 앱이 `APP_PROTECTED_VALUE_REFS`를 읽는 코드가 준비됐다는 Owner 확인. 모듈은 기본 `false`로 막는다.
2. 비밀 값은 Owner가 비밀 저장소에 직접 넣는다. 저장소, state, 환경변수에 넣지 않는다.
3. 앱 Writer가 위치 계약(이 절의 형식)과 시작 실패 동작을 구현했다고 확인했다.
4. 11절의 DEV 검증 계획 중 AWS 실행과 DB 연결 항목이 통과했다.

**캐싱.** 앱은 실행 환경 수명 동안 한 번만 읽고 메모리에 둔다(앱 계약, 구현 확인 UNKNOWN). 같은 실행 환경에서 다시 읽지 않는다.

**교체 절차.**
- (a) 같은 ARN에 새 버전을 게시하면, 기존 실행 환경은 다음 시작 때까지 옛 값을 쓴다.
- (b) 즉시 반영이 필요하면 함수 설정을 한 번 바꿔 새 실행 환경을 만든다(예: 환경변수 값 갱신). 새 실행 환경이 새 버전을 읽는다.
- 교체 후 11절의 되돌리기 항목으로 옛 값 복구가 가능한지 확인한다.

**로그 노출 금지.** 앱은 비밀 값과 위치 JSON 전체를 로그에 쓰지 않는다. 실패 메시지에는 속성 이름만 쓴다(앱 계약). 이 모듈은 환경변수 값을 오류 메시지에 출력하지 않는다.

**콜드 스타트 영향.** 실행 환경 시작 때 비밀 조회가 추가된다. 조회 시간과 콜드 스타트 증가량은 **측정 전 UNKNOWN**이다.

**VPC와 엔드포인트.** Aurora 접속 때문에 함수는 VPC 안에 있다. 이 상태에서 Secrets Manager API에 닿으려면 VPC 인터페이스 엔드포인트가 필요하다(NAT는 만들지 않는다). 엔드포인트는 시간당 고정 비용이 생기며 **금액은 NOT_MEASURED**다. 엔드포인트 생성은 shared 변경이므로 별도 승인이다.

**Parameter Store 이전(RPL-636)과의 관계.** 나중에 비밀 위치를 Parameter Store로 옮기더라도, 앱이 읽는 계약(`APP_PROTECTED_VALUE_REFS`의 속성 이름 → 위치 형식)은 바꾸지 않는 방향으로 설계했다. SSM 파라미터 참조는 아래 규칙으로 지원한다. 앱 계약(속성 이름 → 위치)은 두 형태에서 같다. RPL-636의 범위와 일정은 이 저장소에서 확인하지 않았다(UNKNOWN). 전환 방식은 RPL-636에서 정한다.

**SSM 참조 (RPL-636).** 위치 값은 Secrets Manager ARN(`#키` 가능) 또는 같은 계정·리전의 SSM 파라미터 ARN(`arn:aws:ssm:<리전>:<계정>:parameter/ranikun/<env>/<제품>/<키>`, `#키` 불가) 둘 중 하나다. SSM 참조는 `ranikun/dev/<제품>/` 경로 접두사만 허용하고, `?`, `*`, `..`, `//`, `#키`는 거부한다.
- Parameter 결정(RPL-636, Owner): 환경별·서비스별 경로를 분리한다. 일반 ENV 값은 SSM Standard String을 기본으로 한다. 일반 Secret은 SSM Standard SecureString을 우선 검토한다. RDS 자동 Rotation 등 별도 수명주기 관리가 필요한 Secret은 Secrets Manager를 유지한다.
- 이 문서 변경은 기존 /dev/... 파라미터를 옮기지 않는다. 옮길지는 정해지지 않았다(Owner 결정 아님).
- 현재 제품 Lambda의 APP_PROTECTED_VALUE_REFS는 SecureString만 받는다. String 파라미터를 넣으면 앱이 시작하지 않는다(Finance·Carelog 코드 확인). 일반 ENV는 지금 environment 입력으로 넘긴다. String을 읽는 경로는 아직 없다.
- SSM 설정 관리와 GitHub 배포 환경(Environment)을 혼동하지 않는다(Owner). 이 문서의 적용: 앱이 실행 중 읽는 비밀값은 SSM 또는 Secrets Manager에서 읽는다. 배포 도구가 쓰는 GitHub 환경 secret(예: DEV_PLATFORM_TFVARS_JSON)은 이 규칙의 대상이 아니다.
- 여러 서비스 공용 경로(/ranikun/dev/shared/<이름>)는 ECS 실행서(docs/runbooks/dev-ecs-execution-boundary.md)의 규칙이다. 이 모듈을 쓰는 제품 Lambda는 자기 ranikun/dev/<제품>/ 경로만 참조할 수 있고, 모듈 검사가 이를 강제한다.
- IAM: 참조된 파라미터 ARN에만 `ssm:GetParameters`를 준다. Put, Delete, GetParametersByPath, 경로 와일드카드는 없다.
- 복호화: `kms:Decrypt`를 `ssm` 경유와 `kms:EncryptionContext:PARAMETER_ARN`(참조된 ARN) 조건으로 제한한다. 자원은 `key/*`다. 계정별 aws/ssm 키 ARN을 모듈이 알 수 없어서 플랫폼 선례(core-db-readonly-check)와 같은 방식이다.
- 이 모듈의 Terraform에는 보호값의 ARN만 전달한다. 보호값을 읽는 data source나 값 관리 리소스를 추가하면 실제 값이 state에 저장될 수 있다.
- Finance와 Carelog의 Lambda 진입점은 `GetParameters`로 읽는다. 단일 `GetParameter`를 쓰는 Wake Lambda의 정책과는 별도다.
- 실행 역할 권한 경계(`dev-boundary/ranikun-<제품>-dev-execution`)는 관리자 경로에서 만들어지며, 이 저장소에는 finance·carelog 상한 정의만 있다(`environments/dev/release-boundaries/lambda-exec-boundary.tf`, RPL-647). 적용 전 같은 이름이 AWS에 이미 있는지 확인한다. 경계에도 같은 이름의 `ssm:GetParameters`와 같은 조건의 `kms:Decrypt`를 추가해야 실제로 허용된다. 상한 정의에는 SSM·KMS 권한이 있고, AWS 적용은 하지 않았다(**관리자 작업, NOT_RUN**).
- SSM 참조가 없으면 secrets 정책에 SSM 문장이 없다. 정책 바이트 단위 동일성은 시험하지 않았다.

### DEV 설정 참조와 이전 순서

| 이름 또는 참조 | 저장소에서 확인한 사용처 | 관리 위치 |
| --- | --- | --- |
| `AWS_REGION`, `DEV_AWS_ACCOUNT_ID` | [ECS 배포](../.github/workflows/dev-ecs-release.yml), [Lambda 배포](../.github/workflows/dev-lambda-release.yml) | GitHub 배포 변수. 양쪽에서 같은 이름으로 참조한다. 환경별 실제 등록 범위를 확인한 뒤 중복 여부를 판단한다. |
| `DEV_LAMBDA_ARTIFACT_BUCKET`, `DEV_LAMBDA_RELEASE_ENABLED` | [Lambda 배포](../.github/workflows/dev-lambda-release.yml) | GitHub 배포 변수. 버킷 참조와 배포 허용 스위치다. |
| `DEV_SHARED_TFVARS_JSON`, `DEV_PLATFORM_TFVARS_JSON`, `DEV_PLAN_ROLE_ARN` | [Shared Plan](../.github/workflows/dev-shared-plan.yml), [Platform Plan](../.github/workflows/dev-platform-plan.yml) | 두 JSON은 각각의 환경 Secret이며 일반 설정만 담는다. Plan 역할 ARN은 양쪽에서 같은 변수 이름을 사용한다. |
| `GH_SETTINGS_APP_ID`, `GH_SETTINGS_APP_PRIVATE_KEY`, `GH_SETTINGS_AWS_ROLE_ARN` | [GitHub 설정 Plan](../.github/workflows/dev-github-settings-plan.yml), [GitHub 설정 Apply](../.github/workflows/dev-github-settings-apply.yml) | App ID는 식별자지만 현재 워크플로는 Secret 이름으로 참조한다. Private key는 Secret, 역할 ARN은 변수다. 사용처를 함께 바꿀 수 있을 때 ID의 위치를 검토한다. |
| `APP_PROTECTED_VALUE_REFS` | 제품 Lambda의 보호값 로더 | Terraform에는 위치 참조만 전달한다. 앱은 실행 시 SSM SecureString 또는 Secrets Manager에서 값을 읽는다. |

이 표는 워크플로의 참조 이름을 대조한 결과다. GitHub repository·environment·organization에 실제 등록된 이름과 중복은 별도 확인이 필요하다. 일반 앱 설정은 SSM Standard String을 기본으로 검토하되, 제품 Lambda가 String을 읽을 수 있기 전까지 기존 `environment` 입력을 사용한다.

Terraform State 점검은 보호값을 읽는 data source, `aws_ssm_parameter.value`, `aws_secretsmanager_secret_version.secret_string` 및 값을 주입하는 Lambda 환경변수를 대상으로 한다. 저장소의 [DB 적용 SHA](../environments/dev/release/platform/db_applied_sha.tf)와 [Grant Operator 설정](../environments/dev/platform/devai-grant-operator.tf)은 일반 String을 관리하는 사례다. 리소스 유형만으로 보호값 노출 여부를 판단하지 않고 데이터 출처를 확인한다.

다음 DEV Lambda 후보는 [Wake](../environments/dev/ecs-wake/README.md)다. 기존 소스 선택 스위치와 개별 ARN 권한을 사용한다. 변경 전 해당 ARN에 대한 유효 IAM·KMS 권한과 권한 경계를 확인하고, 원래 Secret을 유지한 상태에서 전환과 되돌리기를 계획한다. SecureString 값 복사, 삭제·회전, AWS 적용은 각각 Owner 승인 뒤 실행한다.

## 10. Aurora 연결과 풀

**확인한 dev 구성 (`environments/dev/shared`, 읽기만).**
- Aurora PostgreSQL Serverless v2. 엔진 버전은 변수. 최소 0 ACU(자동 일시 중지 기본 900초), 최대 기본 2 ACU(RPL-174 값, DEV 시크릿으로 주입).
- 서브넷: private 서브넷 2개(`aws_subnet.private`)에 DB 서브넷 그룹. NAT는 기본 꺼짐.
- DB 보안 그룹: 공유 `database` 보안 그룹. 인바운드는 `database_ingress_security_group_ids`(이름 → SG ID 맵)로 추가한다. 이 모듈은 SG를 만들지 않는다.
- 최대 연결 수: 레포에 `max_connections` 설정이 없다(기본 파라미터 그룹). **실제 값은 UNKNOWN**(AWS 조회 안 함). 연결 수가 ACU나 메모리에 따라 정해진다는 점은 일반 지식이며, 공식 계산식은 이 세션에서 확인하지 않았다(실제 AWS 확인 필요).

**검사 (plan에서 강제).**
- PostgreSQL이면 `db_pool_size`(1~10, 필수)와 `db_connection_limit`(Owner 값)이 있어야 한다.
- `reserved_concurrency × db_pool_size ≤ db_connection_limit`. 예약 동시성은 동시에 뜰 수 있는 실행 환경 수의 상한이다.
- PostgreSQL이면 VPC 입력(서브넷, SG, ENI 관리형 정책)도 필수다. Aurora가 private이기 때문이다.

**앱으로 전달.** 모듈은 `SPRING_DATASOURCE_HIKARI_MAXIMUM_POOL_SIZE`(= `db_pool_size`), `SPRING_DATASOURCE_HIKARI_MINIMUM_IDLE=0`, `SPRING_DATASOURCE_HIKARI_IDLE_TIMEOUT=60000`을 설정한다. 이 값들은 설정 값이며 측정 결과가 아니다. 앱 쪽 설정(`lambda` 프로파일의 minimum-idle 0, idle-timeout 60초)과 `SPRING_DATASOURCE_HIKARI_*` 우선 규칙은 검수 보고로 전해 받은 내용이고, 이 저장소에서 대조하지 않았다(**UNKNOWN until checked**).

**URL 계약.** PostgreSQL이면 루트가 연결 주소를 검사한다. Finance는 `FINANCE_DB_URL`, Carelog는 `SPRING_DATASOURCE_URL`에 `sslmode=verify-full`과 `sslrootcert=/var/task/rds-ca.pem`이 query parameter로 있어야 하며, 없으면 plan이 실패한다. 값은 오류에 출력하지 않는다. CA 경로는 Lambda ZIP 루트의 `rds-ca.pem`을 `/var/task/rds-ca.pem`으로 읽는 것으로 확정했다(Carelog `lambda/resources/application-lambda.yml`, Finance `ProtectedValueEnvironmentPostProcessor.kt`). `/run/rds-ca.pem`은 ECS 전용이라 Lambda 루트는 거부한다(시험 있음). ECS 루트(`environments/dev/carelog`)의 `database_tls` 기본값은 바꾸지 않았다.

**Scale-to-Zero와의 관계.** Aurora는 min 0 ACU에서 유휴 시간(900초) 뒤 멈춘다. 연결이 남아 있으면 멈추지 못한다. 최소 유휴 0은 풀이 미리 연결을 만들어 두지 않게 한다. 하지만 최소 유휴 0만으로는 연결이 바로 닫히지 않는다. 그래서 유휴 타임아웃 60초를 함께 둔다(Hikari가 60초 유휴 뒤 연결을 닫는다). 다만 Lambda는 호출 사이에 실행 환경을 얼리므로(freeze), 타임아웃 시계는 실행 환경이 깨어 있는 동안만 돈다. 얼어 있는 동안 열린 연결이 Aurora 자동 중지를 막는지는 **실측 항목(UNKNOWN)**이다. 시험 계획 11절에서 측정한다.

**RDS Proxy.** 이번 구성에 넣지 않았다. 필요해지는 조건: 동시 실행 수 × 풀 크기가 예산을 넘고 예산을 올릴 수 없을 때, 또는 콜드 시작 때 연결 폭주가 Aurora를 압박할 때. 충돌 가능성: 프록시는 DB 쪽 연결 수를 줄이지만 비용과 별도 VPC 구성이 든다. 0 ACU 자동 일시 중지와 조합하면 재개 지연과 프록시 연결 유지 정책을 함께 확인해야 한다(확인 필요, UNKNOWN).

**네트워크 변경 (이 PR 밖, Owner 승인 필요).** Lambda SG → 공유 database SG 인바운드 5432 규칙은 `shared`의 `database_ingress_security_group_ids`로 추가해야 한다. 이 PR은 shared를 바꾸지 않았다.

**보지 않는 것.** 다른 제품과 ECS의 연결 합계. Aurora 예산은 제품별 `db_connection_limit`으로만 본다.

## 11. DEV 실제 검증 계획

원칙: **실제 사용자 데이터에 시험 데이터를 넣지 않는다.** DEV DB에는 실제 사용자가 있을 수 있다. 그래서 검증은 **읽기**와 **전용 시험 식별자**로만 한다. 시험 데이터 쓰기는 별도 Owner 승인 없이는 하지 않는다. 아래 항목은 이 PR에서 실행하지 않았다(NOT_RUN).

| 항목 | 방법 | 통과 기준 | 중단 조건 | 필요한 Owner 승인 |
|---|---|---|---|---|
| AWS 실행 | 제품 하나만 `enabled = true`로 plan 검토 후 apply | plan 변경이 이 모듈 자원에만 있고 shared·platform·ECS 변경이 0 | plan에 경계 밖 변경, 권한 오류 | DEV 계정 apply |
| 콜드 스타트 | 시험 호출 N회(N은 Owner 확정), CloudWatch REPORT 로그의 초기화 시간과 첫 응답 시간 | 기준값은 측정 후 정함(현재 UNKNOWN). 첫 응답이 API 제한 29초 안 | 첫 응답이 29초에 근접하거나 시작 실패 반복 | 시험 호출 실행 |
| DB 연결 | 시험 계정으로 health 경로 호출, 연결 수 측정 | 시작 실패 0, 연결 수 ≤ `db_connection_limit` | 연결 예산 초과, Aurora 재개 실패 | DEV DB 접속 시험 |
| 사용자 격리 | 시험 사용자 두 명(시험 데이터)으로 각자 자기 데이터만 읽는지, 상대 ID 호출이 거부되는지 | 교차 접근 0건 | 교차 접근 1건이라도 발생 → 즉시 함수 끄기(3절 순서) | 시험 사용자 생성 |
| 비용 | 시험 기간 Lambda 요청·시간·로그, VPC 엔드포인트 비용을 비용 도구로 확인 | 예상 대비 기록 완료. 금액은 측정 후 기록(NOT_MEASURED) | 예산 알람 초과 | 비용 한도 승인 |
| 되돌리기 | (a) Gateway를 ECS로 되돌려 ECS 응답 확인 (b) 배포 도구 되돌리기(`mode=rollback`)로 `live`를 이전 게시 버전으로 옮겨 확인. `alias_version` 방식은 쓰지 않는다. 배포 도구는 켜기 전까지 쓸 수 없다(켜기는 별도 Owner 승인) | 두 경로 모두 Owner가 정한 시간 안에 복구 | 되돌리기 실패 → ECS 경로를 유지하고 Lambda 경로를 막는다 | Gateway 변경, alias 변경 |

**Owner 승인 목록 (실행 전).** DEV 계정에 apply, 시험 계정·시험 사용자 생성, Gateway 라우팅 연결, 비용 한도, Aurora 접속 허용(보안 그룹 규칙), VPC 엔드포인트 생성(고정 비용).

## 12. IPv6 나가기 옵션 (RPL-636, 기본 꺼짐)

- 스위치: 모듈 `ipv6_egress_enabled`(기본 `false`). 루트 finance-lambda·carelog-lambda에는 기본 `false` 변수만 연결했다.
- 켜면 두 가지가 함께 들어간다: `vpc_config.ipv6_allowed_for_dual_stack = true`, 함수 환경 변수 `AWS_USE_DUALSTACK_ENDPOINT = "true"`.
- 제품 쪽 환경 변수로 `AWS_USE_DUALSTACK_ENDPOINT`를 넣을 수 없다(예약 이름, 켠 상태와 끈 상태 모두 거부).
- VPC 서브넷이 없으면 거부한다(IPv6 나가기는 VPC 함수에만 있다).
- 꺼짐이면 새 인자가 계획에 나오지 않는다(`ipv6_allowed_for_dual_stack`은 null).
- 함수 보안 그룹은 이 모듈이 만들지 않는다. 켜기 전에 보안 그룹에 IPv6 443 egress 규칙이 있어야 한다(호출하는 쪽 입장에서 IPv6 경로가 열리는 조건).
- `AWS_USE_DUALSTACK_ENDPOINT`는 SDK의 모든 AWS 호출에 적용된다. 같은 함수가 쓰는 다른 서비스(Secrets Manager, DynamoDB, Aurora 연결)의 듀얼스택 지원은 켜기 전에 확인한다. 확인 결과 없이 켜지 않는다.
- 함수가 IPv6 경로를 쓰려면 서브넷이 듀얼스택이어야 한다. 서브넷 쪽은 `environments/dev/shared`의 네트워크 스위치(런북 `docs/runbooks/dev-ipv6-ssm-path-test.md`)가 맡는다.
- 되돌리기: 환경 변수 제거와 `ipv6_egress_enabled = false`를 함수 쪽 PR로 먼저 되돌린 뒤, 런북 7절 순서로 네트워크 쪽을 되돌린다.
- 이번 변경은 적용하지 않았다. AWS 호출, plan 실행 없음. 적용과 Owner 승인은 런북 9절 목록을 따른다.

## 13. SnapStart (RPL-647)

### 13.1 AWS 공식 문서로 확인한 사실

출처: SnapStart 문서(`lambda/latest/dg/snapstart.html`), 동시 실행 문서(`lambda/latest/dg/configuration-concurrency.html`). 확인일 2026-12-29.

- 지원 런타임: Java 11 이상, Python 3.12 이상, .NET 8 이상. 문서의 지원 목록에 없는 관리형 런타임(예: Node.js)은 지원 대상이 아니다.
- 게시된 버전과 그 버전을 가리키는 별칭에서만 동작한다. `$LATEST`에는 쓸 수 없다.
- provisioned concurrency, Amazon EFS, Amazon S3 Files, 512 MB 초과 임시 저장소와 함께 쓸 수 없다.
- 문서는 Java 관리형 런타임에 SnapStart 추가 요금이 없다고 적는다. 같은 문서는 스냅샷 캐시 유지 요금과 복원 요금을 설명하므로, 비용을 판단할 때 두 문장을 함께 본다.
- 예약 동시 실행을 0으로 두면 호출을 차단한다. 유휴 상태로 바뀌는 것이 아니다(동시 실행 문서).

### 13.2 초기화 규칙

스냅샷에 비밀값, 열린 연결, 난수 상태가 남지 않게 한다. 비밀값은 호출 시점에 읽고, 연결은 복원 뒤 다시 만들고, 난수 시드와 고유 값은 초기화 뒤에 새로 만든다.

### 13.3 모듈과 루트의 동작

- 모듈 기본값은 켜짐이다. 모듈 런타임은 `java17`·`java21`만 받으므로(변수 검증), 이 모듈을 쓰는 함수는 모두 Java다.
- `snap_start = false`이면 `snap_start_disabled_reason`이 비어 있지 않아야 계획이 통과한다. `snap_start = true`이면 사유를 넣을 수 없다.
- Finance·Carelog 루트는 꺼짐이고 사유를 기록했다. 두 함수는 아직 만들어지지 않았다는 것이 Main 보고 기준이며, 이 저장소 변경은 AWS를 읽지 않았다.
- 근거(사유 문자열에 기록, 확인한 파일과 줄):
  - Finance: `src/lambda/kotlin/labs/ranikun/finance/lambda/StreamLambdaHandler.kt:40-47`(동반 객체 초기화에서 Spring 컨텍스트 생성), `ProtectedValueEnvironmentPostProcessor.kt:40,112`(시작 때 SSM 값 읽기), `src/lambda/resources/application-lambda.yml:11-20`(DB 데이터소스 설정).
  - Carelog: `carelog-be/src/lambda/java/carelog/carelog/lambda/StreamLambdaHandler.java:33-45`(정적 초기화에서 Spring 컨텍스트 생성), `carelog-be/src/lambda/resources/application-lambda.yml:15,45`(DB 데이터소스와 내부 비밀 설정).
  - 확인 기준 저장소 상태: finance-harness-be origin/dev, carelog-be origin/dev.
- 끄는 사유는 사실 검사가 아니다. 사유가 맞는지는 Owner 검토 절차에 남는다.
