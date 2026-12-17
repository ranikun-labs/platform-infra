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

## DevAI Grant CLI DB 사용자 bootstrap (RPL-537)

### 목적과 범위
- DevAI 자격 부여 CLI(platform-services PR #100)가 DEV Aurora에 접속할 **전용 최소 권한 DB 사용자 1개**(`dev_ai_grant_cli`)와 그 **전용 Secret 1개**(`ranikun/dev/devai-grant/db-cli`)를 만든다.
- Owner 승인 범위: 이 사용자·권한·Secret의 생성. 기존 관리자 Secret 재사용안은 종료했다.
- 부여 권한은 아래 5개뿐이다 (platform-services 커밋 31c4c82 매핑 기준, 실행된 SQL이 아니라 추론). 그 밖의 DELETE·INSERT·DDL·다른 스키마·다른 제품 데이터·관리자 권한은 없다.
  - `CONNECT` on DEV DB
  - `USAGE` on schema `identity`
  - `SELECT` on `identity.platform_accounts`
  - `UPDATE (status, version, dev_ai_access, primary_email, updated_at)` on `identity.platform_accounts`

### 이 root가 만드는 것 (enabled = true)
- 기본값 `devai_grant_db_bootstrap_enabled = false`: 리소스 0개다. 병합만으로는 AWS에 아무것도 생기지 않는다.
- enabled일 때 예상 추가 12개 (**예상치이며 실제 plan 결과가 아니다. 실제 plan은 NOT_RUN**):

| 주소 | action |
|---|---|
| `aws_secretsmanager_secret.devai_grant_db[0]` | create (`ranikun/dev/devai-grant/db-cli`, 기본 AWS 관리 키, `recovery_window_in_days = 0`, **secret_version 없음**) |
| `aws_security_group.devai_grant_db_bootstrap[0]` | create (인바운드 0개) |
| `aws_vpc_security_group_egress_rule.devai_grant_https[0]` | create (TCP 443 → 0.0.0.0/0) |
| `aws_vpc_security_group_egress_rule.devai_grant_dns_udp[0]` / `devai_grant_dns_tcp[0]` | create (DNS 53 → VPC CIDR) |
| `aws_vpc_security_group_egress_rule.devai_grant_db[0]` | create (DB 포트 → DB 보안그룹 참조) |
| `aws_cloudwatch_log_group.devai_grant_db_bootstrap[0]` | create (`/ecs/dev-devai-grant-db-bootstrap`, 14일) |
| `aws_iam_role.devai_grant_db_bootstrap_execution[0]` / `_task[0]` | create (실행 역할 / 작업 역할) |
| `aws_iam_role_policy.devai_grant_db_bootstrap_execution[0]` | create (관리자 Secret `GetSecretValue` 1개 ARN, 로그 쓰기) |
| `aws_iam_role_policy.devai_grant_db_bootstrap_task[0]` | create (grant Secret `PutSecretValue`, `DescribeSecret` 2개 action, 1개 ARN) |
| `aws_ecs_task_definition.devai_grant_db_bootstrap[0]` | create (`dev-devai-grant-db-bootstrap`, Fargate, awsvpc, 256/512) |

- 기존 리소스 변경: 없음 (이 root는 기존 리소스를 참조만 한다).
- 출력: `devai_grant_db_secret_arn` (Secret ARN, 값 아님), `devai_grant_db_bootstrap_task_family`.

### 보안 설계
- **Terraform은 비밀번호를 모른다.** `aws_secretsmanager_secret_version`이 없다. 비밀번호는 bootstrap 컨테이너 안에서만 생성되고, Secret 값은 컨테이너가 `PutSecretValue`로 쓴다. state·로그·tfvars·Git에 값이 없다.
- **관리자 Secret은 bootstrap 태스크에만 주입된다.** ECS `secrets`의 `valueFrom`으로 `username`, `password` 키만 `PGUSER`·`PGPASSWORD`에 넣는다. 관리자 Secret ARN은 CLI 운영자 역할(`environments/dev/platform`)·CLI 역할 어디에도 없다.
- **작업 역할은 그 Secret 한 개만 쓴다** (`GetSecretValue`, `PutSecretValue`(AWSPENDING), `DescribeSecret`, `UpdateSecretVersionStage`). 실행 역할은 관리자 Secret 한 개만 읽는다. grant Secret은 실행 역할이 읽지 않는다. 작업 역할은 관리자 Secret을 읽지 않는다 (ECS 주입은 실행 역할로만).
- **KMS 권한 없음**: 두 Secret 모두 기본 AWS 관리 키(`aws/secretsmanager`)를 쓴다. 그래서 `kms:Decrypt` 문장은 어느 역할에도 없다. 고객 관리 키로 바꾸면 KMS 문장을 추가해야 한다 (이 PR 범위 밖).
- **비밀번호는 argv에 없다.** psql은 `\getenv`로 환경변수에서 읽는다. `set -x`가 없고, 비밀번호를 출력하지 않는다. Secret 값은 `file://`로 넘기며 임시 파일은 종료 trap에서 지운다.
- **쓰기 순서 계약 (R4)**: 아래 "실행 모드와 불변조건" 절을 따른다. 요약: 잠금을 쥔 채 AWSPENDING으로 먼저 쓰고, DB 커밋 뒤 로그인 검증을 통과하면 AWSCURRENT를 옮긴다.

### 절차 (Owner Gate, 각 단계 별도 승인)
1. **release-boundaries 먼저 apply** (관리자 로컬 apply, Owner 승인). `dev-platform-devai-grant-operator` boundary에 grant Secret 읽기 1개 ARN이 추가된다. 1 change(in-place), 0 add, 0 destroy가 예상치다 (NOT_RUN).
2. **release/platform apply, `devai_grant_db_bootstrap_enabled = true`** (Owner Apply Gate). Secret이 빈 상태로 생긴다. `devai_grant_db_secret_arn` 출력을 확인한다. 관리자 Secret ARN(`admin_secret_arn`)은 Owner가 정한 DEV 관리자 Secret의 **정확한 ARN(6자 suffix 포함)** 이어야 한다. 후보는 (a) RDS 관리 마스터 Secret(`environments/dev/shared` 출력 `database_master_secret_arn`), (b) `ranikun/dev/shared-db-admin`(finance README 기준 Carelog가 쓰는 DEV 관리자 Secret)이다. **어느 쪽인지는 Owner 결정이며 이 PR에서 고르지 않았다 (UNKNOWN).**
3. **shared root에서 DB 인바운드 허용** (Owner 승인): DB 보안그룹 인바운드를 `environments/dev/shared`의 `database_ingress_security_group_ids`에 bootstrap 보안그룹 ID를 추가하는 별도 변경. 이 root는 DB 인바운드를 만들지 않는다.
4. **RunTask 1회** (Owner 별도 승인). `MODE`는 반드시 override로 준다 (`create` → 이후 `verify`). 명령 형태만 적는다 (값은 넣지 않는다):
   ```
   aws ecs run-task --cluster <DEV_CLUSTER> --task-definition dev-devai-grant-db-bootstrap --launch-type FARGATE \
     --network-configuration "awsvpcConfiguration={subnets=[<PRIVATE_SUBNET_IDS>],securityGroups=[<BOOTSTRAP_SG>],assignPublicIp=DISABLED}" \
     --overrides '{"containerOverrides":[{"name":"devai-grant-db-bootstrap","environment":[{"name":"MODE","value":"create"}]}]}'
   ```
   - 결과: `aws logs tail /ecs/dev-devai-grant-db-bootstrap --since 30m` (PASS/FAIL 줄만 나온다). 종료 코드는 `describe-tasks`로 확인한다.
   - 실패하면 같은 방식으로 재시도하지 않는다. 원인을 보고한다 (아래 "실패 시").
5. **Secret 확인**: `aws secretsmanager describe-secret --secret-id ranikun/dev/devai-grant/db-cli`로 버전 존재 여부만 확인한다. **값을 조회하지 않는다.**
6. **platform root 활성화** (Owner 승인): `environments/dev/platform`에 `devai_grant_operator_enabled`과 `devai_grant_db_secret_arn`(= 2단계 출력)을 넣어 plan·apply한다. 기존에 켜져 있으면 operator 정책만 in-place 변경된다 (NOT_RUN).

### 실행 모드와 불변조건 (R4, RPL-534 반복 실패 정지 후 재설계)
R2 지적 3건이 R3에도 열려 있어 건별 패치를 멈추고, 아래 불변조건에 맞춰 스크립트 흐름을 다시 짰다. 아키텍처(ECS 1회성 태스크, 관리자 Secret 주입, 실행·작업 역할 분리, `DenyBootstrapTaskLaunch`, 5개 열, 멤버십 검사, 평문 저장 방지)는 그대로다.

**모드는 `MODE` 환경변수로만 받는다** (RunTask `containerOverrides`). 태스크 정의에는 `MODE`가 없다. 값이 없거나 다르면 아무것도 호출하지 않고 종료 1. 자동 추론과 회전 모드는 없다.

| 모드 | 조건 | 하는 일 |
|---|---|---|
| `create` | 역할 `dev_ai_grant_cli`가 없고, Secret에 라벨 붙은 버전이 0개 | 잠금 → 사전 검사(역할 없음, 버전 없음, 로그 억제 가능) → `PutSecretValue` AWSPENDING (ClientRequestToken = 실행 ID) → 관리자 트랜잭션(잠금 재확인, 로그 억제, `CREATE ROLE`, GRANT, I5 검사, COMMIT) → 역할로 로그인 검증 → AWSCURRENT 승격 |
| `verify` | AWSCURRENT가 정확히 1개 | 쓰기 없음. AWSCURRENT로 로그인, I5 검사, 행동 검증(모두 ROLLBACK) |
| `recover-pending` | AWSPENDING이 정확히 1개이고 그 비밀번호로 로그인·I5 통과 | 잠금 → 승격만. 비밀번호를 바꾸지 않는다 |

**불변조건 ↔ 코드 ↔ 테스트** (코드는 `devai-grant-db-bootstrap.tf`의 `devai_grant_bootstrap_script`·`devai_grant_facts_sql`. 테스트 종류: [실제 SQL] = `tests/devai-grant-bootstrap-pg-check.sh`(실제 PostgreSQL 16 + 가짜 aws), [가짜 aws 흐름]·[fixture 파싱] = `tests/devai-grant-bootstrap-sh-check.py`, [정적] = `tests/devai-grant-db-bootstrap.tftest.hcl` `bootstrap_script_contract`)

| 불변조건 | 코드 | 테스트 |
|---|---|---|
| I1 fail-closed: 연결 실패, 파싱 0건·여러 건, 권한 판정 불명, 로그 억제 실패, 잠금 세션 끊김이면 DB·Secret을 바꾸지 않고 0 아닌 코드로 종료. 경고 후 진행 경로 0개 | 모든 분기가 `step_fail`(종료 1). `|| true`는 `printenv MODE`·정리(kill, wait) 3곳뿐. facts SQL에 NOTICE-only 판정 없음 | [가짜 aws 흐름] 각 실패 케이스: 종료 코드, `FAIL step=`, 그 뒤 쓰기 호출 없음. [정적] `FINDING`·`not suppressed (` 문자열 없음, `|| true` 3회 |
| I2 모드: `MODE`만, create·verify·recover-pending | 스크립트 첫 부분 `case "$MODE"` | [가짜 aws 흐름] MODE 없음·빈 값·`rotate`·`CREATE` → 종료 1, 호출 0개. create 사전 조건(역할 있음, 버전 있음), recover-pending AWSPENDING 0개·2개 → 실패. [정적] |
| I3 인증 실패 판정: SQLSTATE 28P01만 | `login_check`: psql 종료 2이고 28P01의 서버 메시지 `FATAL:  password authentication failed for user "dev_ai_grant_cli"`일 때만 `auth-failed`. 나머지는 `error`. 어느 쪽도 쓰기로 이어지지 않는다 | [실제 SQL] 틀린 비밀번호 → `sqlstate=28P01`, 서버 로그에 `28P01` 기록 확인. 거부된 연결 → `error`, 28P01 아님. [가짜 aws 흐름] 연결 시간 초과 → 28P01 아님 |
| I4 단일 실행: coprocess psql 세션의 `pg_try_advisory_lock(537537)`, 쓰기 3곳 직전 생존·`pg_locks` 확인, ClientRequestToken = 실행 ID | `lock_open`(FIFO 2개로 띄운 psql coprocess), `lock_assert`(프로세스 생존 + 같은 세션에서 `pg_locks`에 자기 pid 잠금 1행), DB 트랜잭션 안에서 잠금 보유 pid를 다시 확인, `--client-request-token "$RUN_ID"` 후 VersionId = 실행 ID 확인 | [실제 SQL] 두 실행 교차: A가 잠금 보유 중 B는 `lock-busy`·쓰기 0, A는 성공. 잠금 백엔드를 `pg_terminate_backend`로 끊으면 다음 잠금 세션 단계에서 멈추고 put 없음·역할 없음. [가짜 aws 흐름] put·DB·승격 직전 각각 세션 종료, `pg_locks` 0행 → 그 쓰기 없음 |
| I5 권한: 허용 집합 밖 유효 권한이면 FAIL | `devai_grant_facts_sql`: `has_table/column/sequence/function/schema/database_privilege`(PUBLIC 포함), 열 검사에 SELECT 포함, 함수는 EXECUTE와 스키마 USAGE가 모두 있을 때(실제 실행 가능; 직접 호출할 수 없는 trigger 함수는 제외), SECURITY DEFINER(trigger 포함, 예외 없음), 소유 객체, 역할 속성, 멤버십, TEMP, CREATE. 모두 `RAISE EXCEPTION` | [실제 SQL] 심은 권한 6종이 verify를 FAIL로 만든다: PUBLIC 테이블 SELECT, 다른 테이블 열 SELECT, identity 함수 EXECUTE(PUBLIC 기본값), public의 SECURITY DEFINER, PUBLIC TEMP, public CREATE. 스키마 USAGE 없는 함수와 일반 trigger 함수(Identity Flyway V3와 같은 형태, 직접 호출 시 0A000)는 세지 않음, SECURITY DEFINER trigger는 FAIL. 허용 SQL 성공, 거부 SQL 7종 42501 |
| I6 로그: `SET LOCAL log_statement='none'` 성공 때만 비밀번호 문장 실행 | 쓰기 전 잠금 세션에서 사전 검사(`none:panic` 확인). 트랜잭션 안에서는 최상위 문장 `SET LOCAL log_statement`·`log_min_error_statement`(실패 → ON_ERROR_STOP → ROLLBACK) 뒤 값 확인, 그다음 `CREATE ROLE ... PASSWORD`. psql 출력은 `VERBOSITY=terse`라 문장을 되풀이하지 않는다 | [실제 SQL] 슈퍼유저 성공, 비슈퍼유저 42501. 비슈퍼유저 관리자로 create → `log-suppress-preflight`, put 없음, 역할 없음. `log_statement=all` 서버에서 create 후 서버 로그에 `CREATE ROLE dev_ai_grant_cli` 없음 |
| I7 승격: `DescribeSecret`의 `VersionIdsToStages` 객체를 jq로 파싱, AWSCURRENT 0개 또는 1개 | `describe_secret`·`stage_ids`(객체가 아니거나 값이 배열이 아니면 오류), `promote_to`(1개면 `--remove-from-version-id`, 2개 이상이면 FAIL, 승격 후 다시 읽어 정확히 1개인지 확인) | [fixture 파싱] AWS 문서 예시 구조(`tests/fixtures/describe-secret-aws-doc-example.json`): AWSCURRENT 1개(+AWSPREVIOUS, AWSPENDING) → 올바른 remove 대상, 0개 → remove 없음, 2개 → FAIL, 배열 모양·문자열 값 → FAIL. 가짜 aws는 실제 규칙(다른 버전에 붙은 라벨을 remove 없이 옮기면 거부)을 따른다 |

**실패 지점별 상태** (각 실패는 `FAIL step=<이름>`을 stderr에 남기고 종료 1)

| 실패 step | DB | Secret | 다음 행동 |
|---|---|---|---|
| `mode`, `install-tools`, `fetch-rds-ca`, `lock-connect`, `lock-busy`, `create-precheck-*`, `describe-secret-*`, `parse-*`, `log-suppress-preflight` | 그대로 | 그대로 | 원인 확인 후 재실행 |
| `lock-check-before-put-pending-secret`, `put-pending-secret` | 그대로 | 그대로 (put 거부 시) | 재실행 |
| `lock-check-before-db-create-role`, `db-create-role` | 롤백되어 그대로 | AWSPENDING 1개가 남음 | `create`는 버전이 있어 거부한다. Owner 승인으로 AWSPENDING 라벨을 떼고(`update-secret-version-stage --remove-from-version-id`) 다시 `create` |
| `verify-login-as-dev_ai_grant_cli` | 역할 생성됨 | AWSPENDING만 | Owner Gate. 원인 확인 전 승격하지 않는다 |
| `lock-check-before-promote-awscurrent`, `promote-awscurrent`, `after-promote` | 역할 생성됨 | AWSPENDING | `MODE=recover-pending` |
| `verify-login`, `recover-login` (`sqlstate=28P01` 또는 오류) | 그대로 | 그대로 | 쓰기 없음. 보고 |

**PUBLIC 권한 (정책: 실패로 멈춘다, 이 태스크는 PUBLIC을 바꾸지 않는다)**
- `has_*_privilege`는 PUBLIC에 준 권한을 포함한다. 허용 집합 밖이면 `FAIL ...`로 종료 1, 트랜잭션은 롤백된다.
- **TEMP는 PostgreSQL 기본값으로 PUBLIC에 있다.** 기본 설정 DB에서는 `FAIL OWNER_GATE TEMP`가 나고 create는 DB 변경 없이 멈춘다 (AWSPENDING 1개는 남음, 위 표).
- **함수 EXECUTE도 기본값으로 PUBLIC에 있다.** identity 스키마나 public 스키마에 사용자 함수(확장 함수 포함)가 있으면 `FAIL function executable by the role`로 멈춘다.
- 스키마 public의 USAGE는 PostgreSQL 15+ 기본값이고 그 자체로는 아무 객체도 열지 않으므로 판정에서 뺐다. public 안의 테이블·열·함수·SECURITY DEFINER는 모두 검사한다.
- 다른 데이터베이스의 CONNECT(PUBLIC 기본값)는 검사하지 않는다 (대상 DB 밖).
- Owner 결정 (질문): DEV DB에서 PUBLIC의 TEMP 회수를 허용할지.
  - (a) 허용: DEV DB에서 `REVOKE TEMP ON DATABASE <db> FROM PUBLIC`를 별도 변경으로 한다. 범위: 전역 권한 변경이라 DEV 한정. 영향: 다른 역할의 임시 테이블 사용이 막힌다.
  - (b) 허용하지 않음: bootstrap을 멈춘 채 둔다. 그러면 CLI 역할을 만들 수 없다.
  - **추천 (a)**: TEMP는 세션 임시 테이블만 만들며 영구 데이터를 쓰지 못하므로 회수 위험이 낮다. 그래도 전역 변경이라 Owner 승인이 필요하다.
- public 스키마 CREATE는 PostgreSQL 15 이상 기본값에서 PUBLIC에 없다. 옛 DB라면 같은 실패가 난다.

### 검증 기대값 (bootstrap 로그의 PASS/FAIL/INFO 줄, 값 없음)
- 시작: `INFO mode=<모드> run_id=<uuid>`, 잠금 모드면 `PASS step=lock-acquired`
- create: `PASS step=put-pending-secret (AWSPENDING only)` → `PASS step=db-create-role (committed)` → I5 `PASS effective privileges = allowed set only (...)` → 행동 검증 줄 → `PASS step=verify-login-as-dev_ai_grant_cli` → `PASS step=promote-awscurrent (value not shown)` → `PASS complete: create finished`
- 행동 검증 줄: `PASS SELECT ... FOR UPDATE and UPDATE of the 5 allowed columns`, `PASS UPDATE disallowed column denied`, `PASS DELETE denied`, `PASS INSERT denied`, `PASS CREATE TABLE denied`, `PASS CREATE TEMP TABLE denied`, `PASS CREATE ROLE denied`, `PASS SELECT other identity table denied`
- verify: `PASS verify: AWSCURRENT login and allowed privileges only; nothing written`
- recover-pending: `PASS recovery: AWSPENDING promoted; password not changed`
- 로그인 결과: `INFO login_result=pass|auth-failed|error psql_rc=<n>`

### 실패 시 (중단 조건)
- 위 "실패 지점별 상태" 표를 따른다. 같은 모드로 자동 재시도하지 않는다.
- `PGUSER`/`PGPASSWORD` 주입 실패(관리자 Secret 접근 거부): 실행 역할과 관리자 Secret ARN을 확인하고 중단한다.
- `log-suppress-preflight`: 관리자 계정이 `log_statement`를 바꿀 수 없다는 뜻이다. 비밀번호 문장을 실행하지 않았다. Owner 결정 전까지 중단한다.
- I5 FAIL: 권한이 설계와 다르다. PUBLIC 권한은 이 태스크가 바꾸지 않는다. 권한 상태를 Owner에게 보고한다.

### 롤백
1. CLI 사용 중단: `devai_grant_operator_enabled = false`로 platform root를 apply한다 (Owner 승인).
2. DB 권한 회수와 역할 삭제: 같은 bootstrap 태스크 정의를 **1회성 실행**하면서 명령을 다음 SQL로 바꾼다 (이 PR에는 별도 태스크 정의를 만들지 않는다. 실행 전 검토 필요):
   ```sql
   REVOKE UPDATE (status, version, dev_ai_access, primary_email, updated_at) ON identity.platform_accounts FROM dev_ai_grant_cli;
   REVOKE SELECT ON identity.platform_accounts FROM dev_ai_grant_cli;
   REVOKE USAGE ON SCHEMA identity FROM dev_ai_grant_cli;
   REVOKE CONNECT ON DATABASE <db_name> FROM dev_ai_grant_cli;
   DROP ROLE dev_ai_grant_cli;
   ```
   - `DROP ROLE`은 남은 권한이 있으면 실패한다. 실패하면 권한을 더 찾아 회수하고 중단한다.
3. Secret 삭제: `release/platform`의 `devai_grant_db_bootstrap_enabled = false` apply로 Secret이 삭제된다 (`recovery_window_in_days = 0`이라 즉시 삭제, 같은 이름을 바로 다시 만들 수 있다). **즉시 삭제이므로 되돌릴 수 없다.** 복구가 필요하면 bootstrap을 다시 실행한다.
4. PR을 되돌린다 (revert).
- DB shared 인바운드 규칙은 2단계 역순으로 제거한다.

### 알려진 한계 (Known limitations)
- **hbm2ddl validate 권한 미정**: Identity 기동 시 `hbm2ddl validate`가 다른 테이블을 읽는다면 `SELECT`가 더 필요할 수 있다. **DEV 드라이런 후 결정한다 (UNKNOWN).** 지금은 PR #100 SQL의 5개 권한만 부여한다.
- **관리자 Secret 선택은 Owner 결정**(위 2단계 후보 a/b). 이 PR은 입력 변수만 받는다.
- **CLI 의존성**: 운영자 정책이 grant Secret을 허용하지만, CLI(PR #100)가 아직 Secret에서 읽지 않는다. CLI 변경이 머지·배포되기 전까지 이 Secret은 사용되지 않는다.
- **aws-cli는 이미지에 없어 `apk add`로 설치한다.** 버전을 고정하지 않는다 (UNKNOWN). 이미지 digest는 고정돼 있다.
- **RDS CA 번들은 실행 때마다 받는다** (고정 해시 없음). 기존 Core 점검과 같은 방식이다.
- **권한 드리프트**: `create`는 역할이 이미 있으면 거부하고, 드리프트는 `verify`가 FAIL로 알린다. 자동 정리(REVOKE)는 하지 않는다.
- **회전 없음 (R4, I2)**: 비밀번호를 바꾸는 모드는 `create`(역할·버전이 모두 없을 때) 하나뿐이다. 주기적 교체는 이 PR 범위 밖이다.
- **28P01 판별 방식**: libpq는 접속 단계 오류에 SQLSTATE를 출력하지 않는다(`VERBOSITY=verbose`여도 같다, 실제 PG16에서 확인). 그래서 28P01일 때 서버가 보내는 메시지(`password authentication failed for user`, PostgreSQL `auth_failed()`의 `ERRCODE_INVALID_PASSWORD`)로 판별한다. 서버 `lc_messages`가 영어가 아니면 판별은 `error`로 떨어진다(fail-closed). 어떤 판별 결과도 쓰기로 이어지지 않는다.
- **잠금 확인과 쓰기 사이 틈**: `lock_assert`와 Secrets Manager 쓰기 사이에 세션이 끊기는 틈은 남는다. DB 트랜잭션은 안에서 잠금 보유 pid를 다시 확인한다. PutSecretValue는 ClientRequestToken(실행 ID)으로 같은 실행의 재시도만 같은 버전이 된다.
- **AWSPENDING 라벨**: 승격 뒤 AWSPENDING 라벨은 같은 버전에 남는다. 다음 `recover-pending`은 그 버전이 이미 AWSCURRENT라서 거부한다.
- **Secret 삭제는 즉시**(`recovery_window_in_days = 0`): DEV 롤백 선택이다. 실수로 끄면 복구할 수 없다.
- **443 아웃바운드는 `0.0.0.0/0`**: 보안그룹은 호스트 이름으로 제한할 수 없다 (기존 점검과 동일).
- 실제 PostgreSQL 16(로컬 스크래치)에서 SQL을 실행했다. 실제 Aurora, plan, apply, RunTask는 NOT_RUN이다.

- **로그인 검증은 COMMIT 뒤**: PostgreSQL은 커밋되지 않은 역할로 다른 세션이 로그인하게 할 수 없다. 트랜잭션 안에서는 I5 카탈로그 검사만 한다. 로그인 검증이 실패하면 역할은 생겼고 AWSCURRENT는 없다 (Owner Gate).
- **PUBLIC 권한 미확인**: 정적으로 알 수 없다 (UNKNOWN). RunTask 로그의 `FAIL OWNER_GATE` 줄로 확인한다. TEMP가 기본값으로 PUBLIC에 있으면 bootstrap은 멈춘다 (위 PUBLIC 절, Owner 결정 필요).
- **네트워크 (정적 확인)**: 이 저장소에는 VPC 엔드포인트(`aws_vpc_endpoint`)가 없다. `environments/dev/shared`의 NAT(`enable_nat_gateway`, 기본 true)가 나가는 길이다. ECR·Secrets Manager·CloudWatch Logs·RDS CA URL 접속은 이 NAT를 거친다. 그래서 RunTask는 **private 서브넷 + `assignPublicIp=DISABLED`**로 실행한다. NAT가 꺼져 있거나 private 서브넷이 없으면 실패한다 (UNKNOWN: DEV 실제 상태 확인 필요). bastion, NAT 추가, ECS Exec은 만들지 않는다.
- **Aurora에서 log_statement 억제 가능 여부 미확인 (UNKNOWN)**: PostgreSQL에서는 superuser만 바꿀 수 있다. RDS 관리자(`rds_superuser`)가 거부되면 create는 쓰기 전에 `log-suppress-preflight`로 멈춘다. `log_min_duration_statement`·pgaudit은 이 태스크가 바꾸지 않는다 (Owner 확인 필요).
- **advisory lock**: bootstrap 실행끼리만 막는다. 다른 세션이 같은 역할을 쓰는 것은 막지 않는다.

### 증거 (PR 본문과 같은 내용)

**1. 권한 근거 (platform-services #100, 커밋 `31c4c82ce3b3ef8270420d036c35f6948b0c2305`)**
- UPDATE 대상 5개 컬럼은 `PlatformAccountEntity`의 `@Column`에서 온다. 이 커밋에서 `updatable`이 기본값(참)인 컬럼이다.
  - status: https://github.com/ranikun-labs/platform-services/blob/31c4c82ce3b3ef8270420d036c35f6948b0c2305/platform-core/identity/src/main/java/com/ranikunlabs/platform/identity/adapter/persistence/entity/PlatformAccountEntity.java#L30-L31
  - version, dev_ai_access, primary_email, updated_at: 같은 파일 `#L34-L53`
  - 제외 컬럼: `id`와 `created_at`은 `updatable = false` (`#L26-L27`, `#L48-L49`)
- 행 잠금 `SELECT ... FOR UPDATE` 근거: https://github.com/ranikun-labs/platform-services/blob/31c4c82ce3b3ef8270420d036c35f6948b0c2305/platform-core/identity/src/main/java/com/ranikunlabs/platform/identity/adapter/persistence/repository/PlatformAccountJpaRepository.java#L16-L22 (`PESSIMISTIC_WRITE`)
- **추론 명시**: SQL 문장은 Hibernate가 만든다. 이 README의 5개 컬럼 목록은 매핑에서 추론한 것이고, 실행된 SQL 문자열을 본 것은 아니다 (NOT_RUN).
- 이 커밋 제목은 RPL-447 수정이다. 앞선 PR 본문이 인용한 `431ac05`와 다르다. Owner 지정에 따라 `31c4c82`를 기준으로 쓴다.

**2. 평문 Secret 위치**
- 있는 곳:
  - 컨테이너 환경변수 `GRANT_PW` (셸 변수, export): psql `\getenv`와 검증의 `PGPASSWORD`에 쓴다. argv에는 없다.
  - 컨테이너 임시 파일 `/tmp/grant-work/grant-secret.json` (umask 077, 디렉터리 700, put 직후와 종료 trap에서 삭제)
  - Secrets Manager: AWSPENDING 버전, 그다음 AWSCURRENT 버전
- 없는 곳:
  - argv: `aws ... --secret-string file://...` (파일 경로만). psql은 `\getenv`로 읽고, 검증은 `PGPASSWORD=` 환경 접두어만 쓴다.
  - 로그: `set -x` 없음. PASS/FAIL 줄에 값이 없다. awslogs는 stdout과 stderr만 받는다.
  - Terraform state·출력: 비밀번호 리소스(`secret_version`)가 없다. 태스크 정의에는 Secret ARN과 관리자 Secret 키 참조만 있다. 출력은 Secret ARN뿐이다.
  - tfvars·Git·Jira·Confluence: 값이 없다.
- 남는 위험: 같은 컨테이너의 프로세스는 환경변수를 읽을 수 있다 (`/proc/<pid>/environ`). 컨테이너 안에는 이 스크립트 외 프로세스가 없다.

**3. IAM 상한과 실효 권한 (운영자 역할)**
- 실효 권한 = 운영자 역할 정책 ∩ boundary. 둘 다 허용해야 실행된다.
- 운영자 정책 허용: `GetSecretValue`가 grant Secret ARN 1개. Deny는 SSM 쓰기(`DenyTargetParamWrite`), IAM(`DenyIam`), `sts:AssumeRole`(`DenyRoleChaining`), `*prod*` 리소스(`DenyProdNamedResources`), 그리고 bootstrap 태스크 실행 경로(`DenyBootstrapTaskLaunch`: `ecs:RunTask`, `ecs:StartTask`, `ecs:ExecuteCommand`, `iam:PassRole`)다. 운영자 정책에는 ECS·PassRole 허용이 없고, 테스트가 이를 고정한다.
- `DenyProdNamedResources`에 `secretsmanager:*`와 `arn:aws:secretsmanager:*:*:secret:*prod*`를 추가한 근거: 운영자 역할이 이름에 `prod`가 든 Secret(예: 운영 DB 자격증명)을 읽지 못하게 하려는 것이다. 이전에는 DynamoDB·SSM·rds-db만 막았다.
- boundary 허용: `GetSecretValue`가 `ranikun/dev/devai-grant/db-cli-??????` 패턴 1개. `?`는 문자 1개라서 이름의 6자 suffix만 맞고 다른 Secret은 맞지 않는다. 관리자 Secret은 어느 쪽에도 없다.
- 결과: 운영자 역할은 grant Secret 1개를 읽을 수 있다. 쓰기와 관리자 Secret 읽기는 불가하다. KMS 문장은 없다 (기본 AWS 관리 키).
- bootstrap 역할(실행·작업)은 boundary를 쓰지 않는다 (입력 기본값 null). 이 역할의 실효 권한은 위 두 정책뿐이다.

**4. PROD**
- 이 PR은 PROD 리소스를 만들거나 바꾸지 않는다. 대상은 DEV 계정, DEV 클러스터(`dev-shared`), DEV Aurora 입력이다.
- 운영자 역할 Deny `DenyProdNamedResources`에 `secretsmanager:*`와 `arn:aws:secretsmanager:*:*:secret:*prod*`를 추가했다. 운영자 역할로는 `*prod*` 이름의 Secret을 읽을 수 없다.

**5. OFF 상태 (리소스 0개)**
- bootstrap: `tests/devai-grant-db-bootstrap.tftest.hcl`의 `run "disabled_creates_nothing"` (23행 근처). Secret, 태스크 정의, 보안그룹, 로그그룹, 역할, 정책 0개를 assert한다.
- 운영자: `platform/tests/devai-grant-operator.tftest.hcl`의 `run "off_by_default_creates_nothing"` (52행 근처).

### 검증 (이 PR, R4)
- 증거 종류를 구분한다: [실제 SQL] 실제 PostgreSQL 16, [fixture 파싱] AWS 문서 구조 fixture, [가짜 aws 흐름] fake aws·psql.
- [실제 SQL] `tests/devai-grant-bootstrap-pg-check.sh`: 스크래치 디렉터리에서 비root 사용자(`postgres`)로 initdb·pg_ctl을 실행하고, 실제 psql로 렌더링된 스크립트를 돌린다 (aws만 가짜). 34 PASS.
- [가짜 aws 흐름]+[fixture 파싱] `tests/devai-grant-bootstrap-sh-check.py`: 153 PASS.
- `terraform fmt -check -recursive`, `terraform validate`, `terraform test`(release/platform, platform, release-boundaries): 결과는 PR 본문.
- NOT_RUN: 실제 Aurora, plan·apply, RunTask, 실제 Secrets Manager 호출, DEV DB 조회.
