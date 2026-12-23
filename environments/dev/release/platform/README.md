# DEV release/platform: Core DB 읽기 전용 점검 (platform-services #94)

## 목적
- Core(platform-core identity)의 DEV DB에 마이그레이션을 적용하기 전에 현재 상태를 읽기 전용으로 확인한다.
- 확인 내용: Flyway 이력(`identity.flyway_schema_history`)의 버전·성공 여부·checksum, 서버 버전, `lock_timeout`·`statement_timeout`, `identity.platform_accounts` 행 수 `count(*)`.
- 결과는 CloudWatch 로그로만 남는다. 행 값·개인정보는 출력하지 않는다.

## 이번 변경으로 생기는 것
- 기본값(`core_db_readonly_check_enabled = false`)에서는 리소스 0개이다. 비밀번호 저장소(SSM)는 Terraform이 만들지도 읽지도 않는다. 병합만으로는 AWS 리소스가 생기지 않는다.
- 상시 인프라는 없다. ECS 서비스·스케줄러·EventBridge 리소스를 만들지 않는다.
- Terraform 코드와 mock 테스트만 추가한다. 이 변경으로 plan/apply를 실행하지 않았다.

## 리소스 (enabled = true 일 때)
예상 Plan (create 8개, 기존 리소스 변경 0 가정):

| 주소 | action |
|---|---|
| `aws_security_group.core_db_check[0]` | create (인바운드 0개, 전용) |
| `aws_vpc_security_group_egress_rule.core_check_https[0]` | create (아웃바운드 TCP 443 → 0.0.0.0/0) |
| `aws_vpc_security_group_egress_rule.core_check_dns_udp[0]` | create (아웃바운드 UDP 53 → VPC CIDR) |
| `aws_vpc_security_group_egress_rule.core_check_dns_tcp[0]` | create (아웃바운드 TCP 53 → VPC CIDR) |
| `aws_vpc_security_group_egress_rule.core_check_db[0]` | create (아웃바운드 DB 포트 → DB 보안그룹 참조) |
| `aws_cloudwatch_log_group.core_db_check[0]` | create (`/ecs/dev-core-db-readonly-check`, 14일 보존) |
| `aws_iam_role.core_db_check_execution[0]` | create (ECS 실행 역할, task role 없음) |
| `aws_iam_role_policy.core_db_check_execution[0]` | create (SSM 파라미터 1개 `ssm:GetParameters`, `aws/ssm` 키 `kms:Decrypt`(`kms:ViaService = ssm.<region>`), 로그 스트림 쓰기) |
| `aws_ecs_task_definition.core_db_check[0]` | create (Fargate, awsvpc, 256 CPU / 512 MiB) |

- 출력 `core_db_readonly_check_task_family`: 비활성 시 null, 활성 시 `dev-core-db-readonly-check`.
- 출력 `core_db_readonly_check_security_group_id`: 비활성 시 null.
- 기존 `module.release` 리소스 변경은 mock 테스트에서만 확인했다. 실제 plan 결과는 NOT_RUN이다.
- plan 단계에서 SSM이나 Secrets Manager를 조회하지 않는다. 파라미터 ARN은 이름·리전·계정에서 문자열로 만든다.

## 입력 (`core_db_readonly_check`, sensitive)
- `image`: 기본값 `postgres@sha256:38fc304aa5b136f221507ef048367b45c83eb46f171b72bb944de128966a79d6`.
  - 공식 `postgres:16-alpine`의 멀티 아키텍처 index digest다. Aurora dev-shared 엔진 16.15(메이저 16)와 맞춘다.
  - 근거: 2026-12-15 Docker Hub 레지스트리 manifest 조회 결과 `docker-content-digest` = `sha256:38fc304a…`. linux/amd64 하위 manifest는 `sha256:5d522d05…`이다. X86_64 Fargate는 amd64 하위 manifest로 풀린다.
  - 태그는 거부한다.
- `vpc_id`, `vpc_cidr_ipv4`(DNS 허용 범위), `subnet_ids`(공인 IP 서브넷, 인터넷 게이트웨이 경로가 있는 기존 서브넷), `db_security_group_id`: 활성화 시 필수.
- `db_host`, `db_port`(기본 5432), `db_name`: 활성화 시 필수. 호스트명만 허용 (스킴·계정·경로 거부).
- `db_password_parameter_name`: 활성화 시 필수. **ARN이 아니라 `/`로 시작하는 SSM 파라미터 이름**이다 (예: `/dev/platform/core-db-check/password`). Terraform은 이 파라미터를 만들지도 읽지도 않고, 이름으로 ARN 문자열만 만든다. 값은 state에 들어가지 않는다.
- `expected_db_user`: 활성화 시 필수. 점검 전용 읽기 전용 DB 사용자 이름(일반 식별자). 게이트는 세션 사용자가 이 값과 다르면 실패한다. 이 값은 비밀이 아니므로 `PGUSER` 일반 환경변수로도 쓴다.
- `execution_permissions_boundary_arn` (기본 null): 실행 역할에 붙일 기존 boundary ARN 입력. 기존 boundary를 재사용하지 않았다. `release-boundaries`의 `core_task`는 Core ECS task용이라 맞지 않는다. 새 boundary는 만들지 않는다. 값은 **UNKNOWN(미지정)**이다.
- `log_retention_days` (기본 14): 1·3·5·7·14·30만 허용.

### 켜기·입력 방식
- 이 root에는 고정 입력 파일이 없다. 활성화 값은 운영자가 검토한 tfvars 또는 `-var`로 넘긴다. 기본 false가 코드에 고정돼 있어 누락하면 꺼진 상태가 된다.

## 점검 실행 내용 (컨테이너 명령 순서)
1. RDS CA 번들을 고정 URL(`https://truststore.pki.rds.amazonaws.com/<aws_region>/<aws_region>-bundle.pem`)에서 `wget`으로 받는다. 실패하면 중단한다 (fail-closed).
2. **psql 세션 1개** (`psql -v ON_ERROR_STOP=1 -c`): `START TRANSACTION READ ONLY` 트랜잭션 안에서 게이트 DO 블록을 먼저 실행하고, 통과한 경우에만 점검 문장이 이어진다. 게이트가 예외를 내면 남은 문장은 건너뛰고 트랜잭션이 롤백되며 psql이 비정상 종료한다.
3. **게이트 검사** (위반 시 `gate:` 예외):
   - 세션 사용자가 `expected_db_user`와 다르다.
   - 세션 사용자가 superuser, CREATEROLE, CREATEDB 속성을 가진다.
   - 세션 사용자가 어떤 Role의 멤버라도 된다 (`pg_auth_members`에 행이 1개라도 있음). `rds_superuser`, `pg_write_all_data` 같은 predefined `pg_*` Role 포함, INHERIT·NOINHERIT·SET 여부와 무관. **계약: 전용 점검 사용자는 Role 멤버십이 0개여야 한다.**
   - 세션 사용자가 `identity` 스키마를 만들 수 있다 (`has_schema_privilege` CREATE) 또는 DB에 CREATE 권한이 있다.
   - `identity` 테이블에 INSERT, UPDATE, DELETE, TRUNCATE 권한이 있다 (`has_table_privilege`), 또는 컬럼 INSERT·UPDATE 권한이 있다 (`has_any_column_privilege`).
   - 세션 사용자가 `identity` 스키마 또는 `identity` 테이블의 소유자다 (`nspowner`, `relowner`). 소유자는 자기 권한을 REVOKE해도 다시 GRANT할 수 있으므로 직접 소유를 막는다.
   - 멤버십이 0개이므로 도달 가능한 Role이 없다. Role 도달성(`pg_has_role`)과 ACL 순회는 쓰지 않는다. PUBLIC에 부여된 쓰기 권한은 `has_*_privilege`가 이미 포함한다.
4. **점검 문장** (게이트 통과 후): `SET LOCAL`로 `lock_timeout` 3초, `statement_timeout` 30초를 건다. 서버 버전, 설정 값, Flyway 이력(최근 20행), `platform_accounts` 행 수 1개만 출력한다. `COMMIT`으로 끝난다.

### 게이트 반례 재현 (실제 PostgreSQL 16)
- 스크립트: `environments/dev/release/platform/tests/core-db-gate-repro.sh`. 임시 PostgreSQL 16 클러스터를 띄우고 `.tf`의 실제 세션 SQL을 읽어 사용자 이름만 바꿔 실행한다. CI에 연결하지 않는다 (수동 실행).
- 결과 (`9ce8d33` 이후 수정본 기준):
  - (a) 컬럼 INSERT만 가진 사용자: 실패 (`direct write privilege ... column`).
  - (b) 소유 Role의 멤버: 실패 (`session user has role membership`).
  - (c) NOINHERIT이지만 쓰기 Role로 SET 가능한 사용자: 실패 (`session user has role membership`).
  - (h) `identity` 테이블 소유자가 자기 INSERT·UPDATE·DELETE·TRUNCATE를 REVOKE한 사용자: 실패 (`session user owns an identity table`).
  - (g) `pg_write_all_data`를 NOINHERIT + SET으로 받은 사용자: 실패 (`session user has role membership`).
  - (e) `rds_superuser` 멤버: 실패 (`session user has role membership`).
  - (d) 정상 읽기 전용 사용자: 통과, 점검 행 출력 확인.
  - (f) 통제: 세션 사용자와 기대 사용자 이름이 다르면 실패.
- 재현은 게이트 로직의 반례만 검증한다. 실제 RDS Aurora의 역할 구성(`rds_superuser` 등)과 PUBLIC 권한 설정은 다를 수 있으므로 활성화 후 실제 DB에서 한 번 더 확인해야 한다 (NOT_RUN).

### 비밀번호 주입
- 비밀번호는 SSM Parameter Store Standard SecureString(`aws/ssm` 키)에 있고, ECS가 그 파라미터 ARN을 `PGPASSWORD` 환경변수로 **주입**한다 (태스크 정의의 `secrets.valueFrom`, JSON 필드 참조 없음).
- 태스크 정의, Terraform state, 로그에는 비밀번호 값이 없다. 태스크 정의에는 파라미터 ARN 참조만 있다.
- `PGUSER`는 비밀이 아니므로 `expected_db_user` 값을 일반 환경변수로 넣는다.
- 실행 역할 권한: 그 파라미터 1개에 대한 `ssm:GetParameters`, `aws/ssm` 키 `kms:Decrypt`(`kms:ViaService = ssm.<region>.amazonaws.com`), 로그 스트림 쓰기.

## Apply 순서 (Owner Gate, 각 단계 별도 승인)
1. **전용 DB 사용자·SSM 파라미터·(boundary) 준비**: Core DB 관리자가 이 저장소 밖에서 읽기 전용 사용자를 만들고, Owner가 AWS 콘솔(Systems Manager > Parameter Store)에서 `db_password_parameter_name`과 같은 이름의 **Standard 티어 SecureString**(KMS 키 `alias/aws/ssm`)을 직접 만들어 비밀번호만 넣는다. Terraform이 만들지 않는다. 권한 예시 (값은 placeholder):
   ```sql
   CREATE ROLE core_readonly LOGIN CONNECTION LIMIT 2;  -- 비밀번호는 시크릿 생성 절차로 설정
   ALTER ROLE core_readonly SET default_transaction_read_only = on;
   GRANT CONNECT ON DATABASE <db_name> TO core_readonly;
   GRANT USAGE ON SCHEMA identity TO core_readonly;
   GRANT SELECT ON identity.flyway_schema_history, identity.platform_accounts TO core_readonly;
   ```
   - 쓰기·DDL·다른 스키마 권한이 없어야 한다. 게이트가 이를 다시 확인한다. 적용 후 `\dn+`, `\dp identity.*`로 확인한다 (NOT_RUN).
2. **release/platform Plan·Owner Apply**: `core_db_readonly_check_enabled = true`와 입력값으로 plan을 만들고 Owner가 apply한다 (Owner Apply Gate). 위 8개 리소스만 생긴다. SSM 파라미터는 1단계에서 이미 있어야 한다.
3. **shared 루트에서 DB 인바운드 연결**: DB 보안그룹의 인바운드는 `environments/dev/shared`의 `database_ingress_security_group_ids` 맵이 소유한다. 2단계에서 나온 점검 SG ID(`core_db_readonly_check_security_group_id`)를 그 맵에 추가하는 별도 변경을 Owner가 승인한다. 이 루트는 DB 인바운드를 만들지 않는다.
4. **별도 Owner 승인 후 RunTask**: 위 세 단계가 끝난 뒤에만 수동으로 점검 태스크를 실행한다.

점검 후 비활성으로 되돌릴지는 Owner가 정한다. 유지 시 비용은 로그 저장뿐이다.

## 네트워크 (공인 IP 서브넷 + 전용 보안그룹, 인바운드 0)
- 기존 서비스와 같은 방식이다. 태스크는 **공인 IP 서브넷**에서 `assignPublicIp=ENABLED`로 실행한다. 서브넷 ID는 RunTask 때 넘긴다 (입력 `subnet_ids`, 값은 운영 레포 변수).
- 전용 보안그룹 `aws_security_group.core_db_check`는 **인바운드 규칙이 없다.** 이 루트에는 인바운드 리소스가 정의돼 있지 않다.
- 아웃바운드는 4개만 둔다. NAT·VPC endpoint는 쓰지 않는다.
  1. TCP 443 → `0.0.0.0/0`: Docker Hub 이미지 pull, RDS CA 번들 다운로드.
  2. UDP·TCP 53 → `vpc_cidr_ipv4`: VPC 리졸버 DNS.
  3. DB 포트 → `db_security_group_id`(참조): Core DB에만 연결한다.
- **한계**: 443 아웃바운드는 `0.0.0.0/0` 전체다. 보안그룹은 호스트 이름으로 제한할 수 없다.
- 이미지 pull과 CA 다운로드가 실패하면 태스크는 fail-closed로 중단된다 (DB에 연결하지 않음).
- `wget`이 TLS 검증을 하려면 이미지에 CA 인증서가 있어야 한다. 이는 UNKNOWN이다 (활성화 후 첫 실행에서 확인).

## 실행 절차 (4단계 이후)
- 네트워크: 전용 보안그룹 1개와 공인 IP 서브넷을 사용한다. `assignPublicIp=ENABLED`. 실제 값은 운영 레포 변수에서 확인한다.
  ```
  aws ecs run-task --cluster <DEV_CLUSTER> --task-definition dev-core-db-readonly-check --launch-type FARGATE \
    --network-configuration "awsvpcConfiguration={subnets=[<PUBLIC_SUBNET_IDS>],securityGroups=[<CORE_DB_CHECK_SG>],assignPublicIp=ENABLED}"
  ```
- 결과: `aws logs tail /ecs/dev-core-db-readonly-check --since 30m`. 종료 코드가 0인지 `describe-tasks`로 확인한다.
- 실행자 권한 초안 (이 PR은 적용하지 않음, Owner 검토 필요):
  - `ecs:RunTask` (task definition `dev-core-db-readonly-check:*`, cluster ARN, `ecs:cluster` 조건)
  - `ecs:DescribeTasks` (`task/<cluster>/*`, `ecs:cluster` 조건)
  - `iam:PassRole` (`dev-core-db-readonly-check-execution` 역할 ARN, `iam:PassedToService = ecs-tasks.amazonaws.com`)
  - 로그 읽기(`logs:GetLogEvents`, `/ecs/dev-core-db-readonly-check`)는 별도 검토한다.

## 실패·중단 조건 (하나라도 해당하면 중단하고 보고)
- 태스크 시작 실패 (시크릿 접근 거부, KMS 거부, 이미지 pull 실패): 실행 역할·시크릿 이름·KMS 키 권한·서브넷 경로를 확인한다. 같은 방식으로 재시도하지 않는다.
- CA 다운로드 실패 또는 `wget` TLS 검증 실패: DB 접속을 시도하지 않고 중단한다.
- 게이트 실패 (`gate:` 예외): 권한이 설계와 다르다는 뜻이다. 점검 SQL은 실행되지 않는다. 즉시 중단하고 DB 사용자 권한을 Owner에게 보고한다.
- 점검 SQL의 psql 종료 코드 ≠ 0: 출력 오류를 보고하고 중단한다.
- `flyway_schema_history`에 `success = false` 행이 있거나 checksum이 예상과 다르면 DB 적용을 중단하고 Owner에게 보고한다.
- 타임아웃(`statement_timeout` 30초, `lock_timeout` 3초) 발생 시 재실행하지 않고 원인을 본다.

## 비용 (추정, 공개 목록 가격 기준, 리전별 확인 UNKNOWN)
- 상시 비용: 0 (서비스·스케줄 없음). 로그 그룹 저장료만 남는다 (14일, 로그량에 따라 소액).
- 실행 비용: Fargate 과금 (초 단위). 256 CPU / 512 MiB 기준 us-east-1 목록 가격으로 약 0.0000034 USD/초, 60초 1회 실행 시 약 0.0002 USD 수준 (추정). 리전·플랫폼별 단가는 UNKNOWN.
- 이미지 pull·데이터 전송 비용: 공인 IP 경로 기준 (단가 UNKNOWN).

## 알려진 한계 (PR Known limitations)
- 실행 role boundary 없음: 실행 역할의 permissions boundary는 기본 null이다 (UNKNOWN). 실행 역할 정책은 시크릿 1개 읽기와 이 점검 로그 쓰기만 허용한다.
- 점검 전용 boundary 분리를 제안한다 (Owner 결정): enabled 시 필수로 두고 `carelog` migrate 방식을 따른다. 비용은 0이다 (IAM 정책). `release-boundaries`를 관리자 로컬 apply로 만들어야 한다.
- KMS `Decrypt`는 `aws/ssm` 키 ARN을 모르므로 리전·계정의 `key/*`에 `kms:ViaService = ssm.<region>` 조건만 건다. 같은 계정의 다른 키로 SSM을 통해 풀 수 있는 범위는 SSM 쪽 `GetParameters` 1개 파라미터 제한이 막는다.
- 파라미터가 없거나 이름이 다르면 task 시작이 실패한다 (비밀 값 노출 없음). 활성화 후 첫 RunTask 때 확인한다 (NOT_RUN).
- 443 아웃바운드는 `0.0.0.0/0`이다 (호스트 제한 불가). 인바운드는 없다.
- DB 쪽 인바운드는 shared 루트 소유다. 이 루트에 없으므로 활성화 후 shared 루트 변경이 필요하다 (Owner Gate, Apply 순서 3단계).
- 게이트와 점검 SQL은 mock으로 실행할 수 없다. 테스트는 SQL 문자열과 순서만 확인한다. 실제 동작은 NOT_RUN이다.
- CA 번들은 실행 때마다 받으며 고정 해시가 없다. 이미지의 CA 존재는 UNKNOWN이다.
- KMS 사용 여부는 UNKNOWN이다. KMS 문장의 내용은 mock으로 검증할 수 없었다 (구문만 validate 통과).
- 게이트는 `pg_auth_members`로 멤버십 0개를 요구하므로 Role 이름(`rds_superuser`)에 의존하지 않는다.

## 검증 (이 PR)
- `terraform fmt -check -recursive`: 통과.
- `terraform init -backend=false`, `terraform validate`: 통과.
- `terraform test` (mock provider, AWS 호출 없음): 18 passed (contract 4 + check 14). 게이트·READ ONLY 트랜잭션은 SQL 문자열과 순서를 확인한다 (실행은 아님).
- 게이트 반례 재현 (실제 PostgreSQL 16.15, 로컬 임시 클러스터): 위 결과 8개 시나리오 모두 기대와 일치 (mismatches 0). 이 PR은 게이트 SQL을 바꾸지 않아 재실행하지 않았다 (NOT_RUN, 이전 PR #81 결과 유지).
- 인바운드 0과 서비스·스케줄 0은 정적 확인이다. 파일에 `aws_vpc_security_group_ingress_rule`, `aws_security_group_rule`, `aws_ecs_service`, `aws_scheduler_schedule`, EventBridge 리소스가 없다.
- AWS plan/apply, 실제 DB 연결, 실제 RunTask, CA 다운로드 실행, 이미지 CA 확인: NOT_RUN.

# DEV release/platform: Finance DB Flyway 기록 읽기 전용 점검 (RPL-343)

## 목적
- Finance DEV DB의 `flyway_schema_history`(V1~V5, 모두 success=true, 기대 checksum 일치)를 읽기 전용으로 확인한다.
- 다음 DB 마이그레이션을 검증할 때는 `finance-db-readonly-check.tf`의 `finance_expected`(기대값)와 쿼리 대상 스키마만 바꿔 재사용한다.
- 이 PR은 파일만 추가한다. 기본값 꺼짐이라 merge해도 AWS 리소스가 생기지 않는다.

## 재사용 판단
- 선택: (a) 같은 root에 Finance 전용 파일을 따로 둔다 (`finance-db-readonly-check.tf`).
- 이유: Core 파일을 일반화하면 Core의 게이트·쿼리·변수 이름을 건드려 Core 점검(platform-services #94, 테스트 18개)의 검증된 상태를 흔든다. 두 파일을 따로 두면 Core는 그대로이고, Finance는 쿼리·기대값·스키마 입력만 다르다.
- 비용: 보안 그룹·태스크 정의·IAM 골격이 두 벌이 된다. 다음 DB 점검이 3개 이상 생기면 그때 공통 module로 뽑는다.

## 리소스 (enabled = true 일 때)
| 리소스 | 내용 |
|---|---|
| `aws_security_group.finance_db_check[0]` | 인바운드 없음. 이그레스는 443, DNS 53(UDP/TCP, VPC CIDR), DB 포트(DB 보안그룹 참조)만 |
| `aws_cloudwatch_log_group.finance_db_check[0]` | `/ecs/dev-finance-db-readonly-check`, 기본 14일 |
| `aws_iam_role.finance_db_check_execution[0]` | 실행 역할만. 태스크 역할 없음 (psql이 AWS API를 호출하지 않음) |
| `aws_iam_role_policy.finance_db_check_execution[0]` | 문장 3개: SSM `GetParameters`(비밀번호 파라미터 1개), KMS `Decrypt`(SSM 경유만), 로그 쓰기(이 로그 그룹만) |
| `aws_ecs_task_definition.finance_db_check[0]` | Fargate awsvpc, `family = dev-finance-db-readonly-check`, postgres:16-alpine digest 고정 |

- 출력 `finance_db_readonly_check_task_family`: 비활성 시 null, 활성 시 `dev-finance-db-readonly-check`.
- 출력 `finance_db_readonly_check_security_group_id`: 비활성 시 null.
- 상시 서비스, 스케줄, 공개 경로는 없다. 공용 DB 설정과 기존 리소스는 바꾸지 않는다.

## 입력 (`finance_db_readonly_check`, sensitive)
- `schema_name`: Finance 스키마 이름 (소문자 식별자). 쿼리 대상이며 비활성 시 필요 없다.
  - finance-harness-be는 스키마와 기록 표 이름을 따로 설정하지 않는다. 표 이름은 Flyway 기본값 `flyway_schema_history`이고, 스키마는 접속 주소·DB 사용자의 기본 스키마를 따른다(PostgreSQL 기본값은 `public`). 실제 DEV 값은 접속 설정에서 확인해 넣는다 (UNKNOWN).
- `expected_db_user`: 전용 읽기 전용 DB 사용자 이름. 게이트가 세션 사용자와 같은지 확인한다.
- `db_password_parameter_name`: SSM SecureString 파라미터 이름(`/`로 시작, ARN 아님). 값은 state에 들어가지 않는다.
- 나머지(`vpc_id`, `vpc_cidr_ipv4`, `subnet_ids`, `db_security_group_id`, `db_host`, `db_name`, `db_port`, `image`, `execution_permissions_boundary_arn`, `log_retention_days`)는 Core 점검과 같다.

## 점검 내용 (컨테이너 명령 순서)
1. 점검 대상(`TARGET` host·db·schema·user)을 한 줄 출력한다. 비밀번호는 출력하지 않는다. 이어서 `wget`으로 RDS CA 번들을 받는다 (실패하면 중단).
2. psql 1회 세션(`ON_ERROR_STOP=1`, `START TRANSACTION READ ONLY`, 접속 대기 60초, `lock_timeout` 3초, `statement_timeout` 30초).
3. 게이트(`DO` 블록): 세션 사용자 = `expected_db_user`, 슈퍼유저·CREATEROLE·CREATEDB 없음, 역할 멤버십 0개, 스키마 USAGE와 `flyway_schema_history` SELECT 있음(없으면 실패), 스키마 소유 없음, CREATE 없음, 스키마 테이블·컬럼에 쓰기 권한 없음. 하나라도 어기면 중단한다.
4. 쿼리 1개: `flyway_schema_history`를 `installed_rank` 순으로 읽고, 행마다 기대 목록(version·checksum·success=true)과 비교해 PASS/FAIL을 붙인다. 행 수와 distinct version 수가 기대 개수와 같아야 PASS다.
   - Flyway가 스키마를 직접 만들었으면 버전 없는 첫 행(type=SCHEMA, rank 0, checksum 없음)이 하나 있다. 이 행만 `SCHEMA`로 출력하고 개수에서 뺀다. 버전이 없는 다른 행(반복 실행 스크립트, 기준선 등)은 FAIL이다.
5. 출력을 파일에 모아 `VERDICT=PASS`(psql 종료 0 + PASS 행 수 = 기대 개수 + FAIL 행 0개)이거나 `VERDICT=FAIL`(종료 코드 1)을 로그에 남긴다.
- 출력에는 점검 대상 한 줄과 rank·버전·checksum·success·판정(PASS/FAIL/SCHEMA)만 나온다. 업무 데이터 행은 조회하지 않는다.

## DB 사용자 생성 SQL (예시, 실제 이름은 자리표시자 대신 Owner가 정한다)
```sql
CREATE ROLE <readonly_user> LOGIN CONNECTION LIMIT 2;  -- 비밀번호는 시크릿 생성 절차로 설정 (SQL에 쓰지 않는다)
ALTER ROLE <readonly_user> SET default_transaction_read_only = on;
GRANT USAGE ON SCHEMA <schema_name> TO <readonly_user>;
GRANT SELECT ON <schema_name>.flyway_schema_history TO <readonly_user>;
```
- 필요한 권한은 스키마 USAGE와 `flyway_schema_history` SELECT 두 가지다.
- 이 SQL로 만든 사용자가 PostgreSQL 16의 기본 권한(PUBLIC 포함)에서 점검을 통과하는 것은 재현 스크립트로 확인했다. 실제 DB의 권한은 다를 수 있다.
- DB 접속(CONNECT)은 DB 기본 권한(PUBLIC)으로 이미 있는지 확인한다 (UNKNOWN). 없으면 `GRANT CONNECT ON DATABASE <db_name> TO <readonly_user>;`가 필요하다. 이 한 줄은 접속 권한이고, 위 두 권한 외의 쓰기·조회 권한이 아니다.
- 권한을 더 주면 게이트가 실패한다. 게이트는 쓰기 권한이 있으면 실패하도록 되어 있다.

## 비밀번호 파라미터
- 이름 예: `/dev/finance/db-check/password` (실제 이름은 Owner가 정한다). SecureString으로 만들고, 값은 이 저장소·PR·로그에 쓰지 않는다.
- 태스크는 ECS `secrets`로 `PGPASSWORD`에만 주입한다. 태스크 정의에는 값이 없다.

## 순서 (단계마다 Owner 승인)
1. **DB 사용자 생성**: 위 SQL로 읽기 전용 사용자를 만들고 비밀번호를 SSM 파라미터에 넣는다.
2. **Apply**: 켜는 plan이 추가 9, 변경 0, 삭제 0일 때만 적용한다. 다르면 중단하고 보고한다.
3. **DB 접근 허용**: Finance 서비스의 기존 보안그룹이 이미 DB에 허용돼 있으면, RunTask에 점검 보안그룹 대신 그 보안그룹을 넘겨 공용 변경을 생략할 수 있다. 아니면 shared 루트의 `database_ingress_security_group_ids`에 점검 보안그룹 허용 규칙 1개가 필요하다. 실제 허용 여부는 UNKNOWN이다.
4. **실행 1회**: 아래 RunTask를 한 번 실행하고 로그로 판정한다.

## 실행 (Owner 승인 후에만, RunTask)
```bash
aws ecs run-task --cluster <DEV_CLUSTER> --task-definition dev-finance-db-readonly-check --launch-type FARGATE \
  --network-configuration "awsvpcConfiguration={subnets=[<PUBLIC_SUBNET_IDS>],securityGroups=[<CHECK_SG_ID>],assignPublicIp=ENABLED}"
```
- 성공 기준: 종료 코드 0이고 로그에 `VERDICT=PASS`가 있다. 로그는 `aws logs tail /ecs/dev-finance-db-readonly-check --since 30m`.
- 성공으로 보려면 로그 첫 줄 `TARGET host=… db=… schema=… user=…`의 host·db·schema가 Finance 앱의 실제 접속 설정과 같아야 한다. 다르면 다른 DB를 본 것이므로 PASS여도 인정하지 않는다. user는 점검 전용 사용자다.
- 접속 시간 초과(60초)의 원인은 둘 중 하나다: DB가 멈췄다가 깨어나는 중이거나, 보안그룹이 막고 있다.
- `VERDICT=FAIL`, 게이트 실패, CA 다운로드 실패, 파라미터 읽기 실패는 모두 실패로 보고 중단한다.
- 실행 권한(`ecs:RunTask`, `iam:PassRole`, 로그 읽기)은 Owner가 정한 범위로 따로 준다.

## 자동 plan·apply 여부
- `dev` push 시 자동 plan·apply는 이 root에 없다. `dev-platform-plan.yml`은 `environments/dev/platform/**` 등, `dev-shared-plan.yml`은 `environments/dev/shared/**` 변경에만 반응한다.
- `terraform-validate.yml`은 PR에서 `release/platform` 루트의 fmt·validate·test를 돌린다 (AWS 자격증명 없음).

## 검증 (이 PR)
- `terraform fmt -check -recursive`: 통과.
- `terraform init -backend=false`, `terraform validate`: 통과.
- `terraform test` (mock provider, AWS 호출 없음): 전체 27개 통과 (contract 4개 + Core 14개 + Finance 9개).
- 실제 PostgreSQL 16 재현 (`tests/finance-db-gate-repro.sh`, 로컬 Docker, AWS 호출 없음, CI에는 없음): 43개 경우 모두 기대와 일치 (mismatches 0).
  - terraform이 만든 태스크 정의에서 이미지·명령·SQL을 그대로 꺼내 실행하고, V1~V5는 실제 Flyway로 적용한다.
  - 로컬에서 바꾼 것: CA 파일은 로컬 HTTP 서버에서 받고(HTTPS 다운로드는 확인 범위 밖), DB 인증서는 임시로 만든 것이다. DB 연결의 `verify-full` 검사는 그대로 동작한다.
  - 접속에 15초가 걸리는 경우도 통과한다. Aurora가 깨어나는 상황을 로컬에서 흉내 낸 것이다.
  - 실행: `FINANCE_MIGRATIONS_DIR=<finance-harness-be>/src/main/resources/db/migration bash tests/finance-db-gate-repro.sh`
- 꺼진 상태(disabled) 리소스 0개와 출력 null: `disabled_creates_nothing`으로 확인 (plan 기준, 실제 `plan` 요약 0/0/0은 NOT_RUN).
- 인바운드 0: 정적 확인 (파일에 `ingress` 블록과 인바운드 규칙 리소스가 없다). mock plan에서는 SG `ingress` 집합이 알려지지 않아 테스트로 단정하지 않는다.
- NOT_RUN: 실제 AWS plan·apply, 실제 DEV DB 연결과 checksum 대조, 실제 RunTask, 실제 RDS CA 번들 다운로드.

# DEV release/platform: Finance DB Flyway 기록 1회 점검, DB 사용자 없이 (RPL-343)

## 목적과 조건
- 위 "Flyway 기록 읽기 전용 점검"과 같은 질문을 DB 사용자를 새로 만들지 않고 한 번 확인한다 (`finance-db-oneshot-check.tf`).
- **"최소 읽기 권한"과 다른 점**: 기존 공용 DEV 관리자 비밀로 접속한다. 이 계정은 쓰기도 할 수 있다. 그래서 켜기와 실행은 Owner가 이 차이를 알고 승인한 뒤에만 한다.
- 기본값은 꺼짐이고, 꺼져 있으면 리소스가 0개다. 켜면 태스크 정의 1개만 생긴다. 새 역할·보안그룹·로그 그룹·비밀은 만들지 않는다.

## 쓰기를 막는 두 겹
1. 읽기 전용 트랜잭션: `START TRANSACTION READ ONLY`. 세션 기본값도 읽기 전용이다.
2. 권한 낮추기: 접속 직후 `SET LOCAL ROLE pg_read_all_data`로 바꾼다. 이후에는 읽기 권한만 있다.
- 둘 중 하나라도 확인되지 않으면 조회하지 않고 `VERDICT=FAIL`로 끝난다. 관리자 권한으로 계속하는 대체 경로는 없다.
- RDS 관리자가 `pg_read_all_data`로 바꿀 수 있는지는 AWS 문서에서 확인하지 못했다 (UNKNOWN). 거부되면 `permission denied to set role "pg_read_all_data"`로 실패한다. 이때 SQL을 고쳐 다시 실행하지 말고 Owner에게 보고한다.
- `pg_read_all_data`는 모든 표를 읽을 수 있는 역할이다. 조회 대상을 `flyway_schema_history` 하나로 제한하는 것은 권한이 아니라 고정된 SQL이다.
- 두 겹 모두 SQL이 고정돼 있다는 전제에 기댄다. SQL 변경은 권한 변경과 같은 깊이로 검수한다.

## 입력 (`finance_db_oneshot_check`, sensitive)
- `db_host`, `db_name`, `schema_name`: Finance 앱의 실제 접속 설정과 같은 값.
- `admin_secret_arn`: `ranikun/dev/shared-db-admin`의 정확한 ARN만 받는다. JSON 키는 `username`, `password`다.
- `execution_role_arn`, `log_group_name`: 기존 Finance 실행 역할과 로그 그룹만 받는다.
- `security_group_id`: 이미 DB에 허용된 Finance 보안그룹. RunTask에 넘길 값이다.

## 실행 (Owner 승인 후에만, 1회)
```bash
aws ecs run-task --cluster <DEV_CLUSTER> --task-definition dev-finance-db-oneshot-check --launch-type FARGATE --count 1 \
  --network-configuration "awsvpcConfiguration={subnets=[<PUBLIC_SUBNET_IDS>],securityGroups=[<FINANCE_SG_ID>],assignPublicIp=ENABLED}"
```
- 로그: `/ecs/ranikun-finance-dev-api`의 `db-oneshot-check/` 스트림.
- 성공 기준: 종료 코드 0, `VERDICT=PASS`, 첫 줄 `TARGET`의 host·db·schema가 Finance 앱의 실제 접속 설정과 같다.
- `missing:`은 스키마나 표가 없다는 뜻이고, `gate:`는 안전 조건이 맞지 않아 멈췄다는 뜻이다. 접속 시간 초과(60초)는 DB가 깨어나는 중이거나 보안그룹이 막은 것이다.
- `--overrides`로 명령이나 환경변수를 바꿔 실행하지 않는다.
- 되돌리기: `finance_db_oneshot_check_enabled = false`로 적용하면 태스크 정의가 해제된다. DB에는 되돌릴 것이 없다.

## 검증
- `terraform test`: 전체 34개 통과 (기존 27개 + 1회 점검 7개).
- 실제 PostgreSQL 16 재현 (`tests/finance-db-oneshot-repro.sh`, 로컬 Docker, CI에는 없음): 35개 경우 모두 기대와 일치. superuser가 아니라 RDS 관리자와 비슷하게 만든 계정을 썼고, 그 계정의 역할 구성은 가정이다.
- NOT_RUN: 실제 AWS plan·apply, RunTask, 실제 DB 접속, 실제 RDS에서의 역할 전환.
