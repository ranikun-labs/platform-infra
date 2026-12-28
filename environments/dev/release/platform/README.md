# DEV release/platform: Core DB 읽기 전용 점검 (platform-services #94)

## 목적
- Core(platform-core identity)의 DEV DB에 마이그레이션을 적용하기 전에 현재 상태를 읽기 전용으로 확인한다.
- 기본 범위 `narrow` (Owner 승인 범위): Flyway 이력(`identity.flyway_schema_history`)의 `version`·`success`·`checksum`과 `identity.platform_accounts`의 상태별 개수(허용 밖 값은 `기타`)만 조회한다.
- `wide` (명시 선택, 승인 범위 밖): `narrow`의 두 조회에 확장 조회를 더한다. 확장 조회는 설정 값, 열·제약·`shared_signup` 존재 여부, 현재 DB의 세션·잠금 집계를 읽는다.
- 출력하지 않는 것: pid, 사용자 이름, 접속 주소, 질의 원문, 행 값, 계정 식별 값.
- 결과는 CloudWatch 로그로만 남는다.

## 조회 범위 (RPL-548, `core_db_readonly_check_scope`)
- Owner 승인: "적용된 Migration 이력과 계정 상태별 집계만 조회한다." DB 쓰기, Migration, 신규 권한 부여, AWS Apply는 이 승인에 없다.
- `narrow` (기본값): 승인된 두 조회만 한다.
  - `identity.flyway_schema_history`의 `version`, `success`, `checksum`, `installed_rank` 열 (최근 20행).
  - `identity.platform_accounts`의 `status` 열을 상태별로 센다 (허용 밖 값은 `기타`). 행 값과 계정 식별 값은 읽지도 출력하지도 않는다.
  - 그 밖의 카탈로그·활동 정보는 읽지 않는다: 설정 값(`SHOW`), 열·제약 존재(`pg_attribute`·`pg_constraint`), `shared_signup`, 세션(`pg_stat_activity`), 잠금(`pg_locks`), 총 행 수(`platform_accounts_count`).
  - 권한 게이트(아래 3단계)는 두 범위 모두에서 그대로 실행한다. 게이트는 점검이 아니라 안전장치이므로 줄이지 않는다.
- `wide`: `narrow`에 더해 설정 값, 총 행 수, 열·제약·`shared_signup` 존재 여부, 현재 DB의 세션·열린 트랜잭션 집계(`pg_stat_activity`), 잠금 집계(`pg_locks`)를 읽는다. RPL-548 이전 점검의 출력 항목을 모두 포함한다. 별도 Owner 승인이 필요한 범위다.
- 잘못된 값(`narrow`·`wide` 외)은 plan 단계에서 거부한다.
- 점검 자체를 켜는 `core_db_readonly_check_enabled`의 기본값 `false`는 바뀌지 않는다. 꺼져 있으면 두 범위 모두 리소스 0개다.
- 두 범위의 SQL은 같은 게이트 뒤에 붙는다. `wide` SQL은 `narrow` SQL에 확장 블록을 덧붙인 것이라 `narrow`가 항상 앞부분이다.

## 이번 변경으로 생기는 것
- 기본값(`core_db_readonly_check_enabled = false`)에서는 리소스 0개이다. 비밀번호 저장소(SSM)는 Terraform이 만들지도 읽지도 않는다. 병합만으로는 AWS 리소스가 생기지 않는다.
- 상시 인프라는 없다. ECS 서비스·스케줄러·EventBridge 리소스를 만들지 않는다.
- Terraform 코드와 mock 테스트만 추가한다. 이 변경으로 plan/apply를 실행하지 않았다.

## 리소스 (enabled = true 일 때)
예상 Plan (create 9개, 기존 리소스 변경 0 가정):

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
4. **점검 문장** (게이트 통과 후, 범위에 따라 다름):
   - 두 범위 공통: `SET LOCAL`로 `lock_timeout` 3초, `statement_timeout` 30초를 건다 (이미 있던 값, RPL-548에서 바꾸지 않음). Flyway 이력(최근 20행)과 상태별 개수를 출력한다. `COMMIT`으로 끝난다.
   - `wide`에만 추가: 서버 버전·설정 값 출력, `platform_accounts` 총 행 수, 열·제약·`shared_signup` 존재 여부(카탈로그만), 현재 DB 세션·잠금 집계.
   - 질의 원문·사용자 이름·접속 주소·pid·계정 식별 값은 출력하지 않는다.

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
   GRANT SELECT (version, success, checksum, installed_rank) ON identity.flyway_schema_history TO core_readonly;
   GRANT SELECT (status) ON identity.platform_accounts TO core_readonly;
   ```
   - 쓰기·DDL·다른 스키마 권한이 없어야 한다. 게이트가 이를 다시 확인한다. 적용 후 `\dn+`, `\dp identity.*`로 확인한다 (NOT_RUN).
2. **release/platform Plan·Owner Apply**: `core_db_readonly_check_enabled = true`와 입력값으로 plan을 만들고 Owner가 apply한다 (Owner Apply Gate). 위 9개 리소스만 생긴다. SSM 파라미터는 1단계에서 이미 있어야 한다.
3. **shared 루트에서 DB 인바운드 연결**: DB 보안그룹의 인바운드는 `environments/dev/shared`의 `database_ingress_security_group_ids` 맵이 소유한다. 2단계에서 나온 점검 SG ID(`core_db_readonly_check_security_group_id`)를 그 맵에 추가하는 별도 변경을 Owner가 승인한다. 이 루트는 DB 인바운드를 만들지 않는다.
4. **별도 Owner 승인 후 RunTask**: 위 세 단계가 끝난 뒤에만 수동으로 점검 태스크를 실행한다.

점검 후 비활성으로 되돌릴지는 Owner가 정한다. 유지 시 비용은 로그 저장뿐이다.
- 되돌리기 순서 (Owner 승인 후 Core DB 관리자가 DB를 바꾼다):
  1. 점검 사용자의 권한을 회수한다: 대상 DB에서 `REVOKE SELECT (version, success, checksum, installed_rank) ON identity.flyway_schema_history FROM core_readonly;`, `REVOKE SELECT (status) ON identity.platform_accounts FROM core_readonly;`, `REVOKE USAGE ON SCHEMA identity FROM core_readonly;`, `REVOKE CONNECT ON DATABASE <db_name> FROM core_readonly;`. 또는 대상 DB에서 `DROP OWNED BY core_readonly;`로 한 번에 정리한다 (권한이 남아 있으면 `DROP ROLE`이 거부된다).
  2. 점검 사용자를 `LOGIN` 제거 또는 `DROP ROLE core_readonly;`로 없앤다. 다른 DB에 권한이 있으면 그 DB에서도 1번을 먼저 한다.
  3. shared 루트의 DB 인바운드 규칙을 제거한다 (별도 Owner 승인).
  4. `core_db_readonly_check_enabled = false`로 plan과 Owner apply한다. 9개 리소스가 삭제된다 (로그 그룹 삭제 시 로그도 함께 지워진다).
  5. 태스크 정의 개정본은 `skip_destroy = true` 때문에 남는다. 등록 해제는 수동 작업이며 Owner가 정한다.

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
- 결과: RunTask 출력의 태스크 ARN 마지막 값을 `<TASK_ID>`로 두고 `aws logs get-log-events --log-group-name /ecs/dev-core-db-readonly-check --log-stream-name psql/core-db-readonly-check/<TASK_ID>`로 읽는다 (`awslogs-stream-prefix`=`psql`, 컨테이너 이름=`core-db-readonly-check`). 종료 코드가 0인지 `describe-tasks`로 확인한다.
- 실행자 권한 초안 (이 PR은 적용하지 않음, Owner 검토 필요):
  - `ecs:RunTask` (task definition `dev-core-db-readonly-check:*`, cluster ARN, `ecs:cluster` 조건)
  - `ecs:DescribeTasks` (`task/<cluster>/*`, `ecs:cluster` 조건)
  - `iam:PassRole` (`dev-core-db-readonly-check-execution` 역할 ARN, `iam:PassedToService = ecs-tasks.amazonaws.com`)
  - `logs:GetLogEvents` (`/ecs/dev-core-db-readonly-check` 로그 그룹의 스트림, `get-log-events` 사용). `aws logs tail`은 `logs:FilterLogEvents`가 필요해서 쓰지 않는다.

## 실패·중단 조건 (하나라도 해당하면 중단하고 보고)
- 태스크 시작 실패 (시크릿 접근 거부, KMS 거부, 이미지 pull 실패): 실행 역할·시크릿 이름·KMS 키 권한·서브넷 경로를 확인한다. 같은 방식으로 재시도하지 않는다.
- CA 다운로드 실패 또는 `wget` TLS 검증 실패: DB 접속을 시도하지 않고 중단한다.
- 게이트 실패 (`gate:` 예외): 권한이 설계와 다르다는 뜻이다. 점검 SQL은 실행되지 않는다. 즉시 중단하고 DB 사용자 권한을 Owner에게 보고한다.
- 점검 SQL의 psql 종료 코드 ≠ 0: 출력 오류를 보고하고 중단한다.
- `flyway_schema_history`에 `success = false` 행이 있거나 checksum이 예상과 다르면 DB 적용을 중단하고 Owner에게 보고한다.
- 타임아웃(`statement_timeout` 30초, `lock_timeout` 3초) 발생 시 재실행하지 않고 원인을 본다.

## Finance 전용 DB 계정 1회 생성·삭제 (RPL-343, `finance-runtime-db-role.tf`)
- Finance 앱이 공용 DEV 관리자 대신 `finance_runtime` 계정을 쓰게 한다. 표 6개에 필요한 읽기·쓰기만 있고, 표 변경(DDL)과 Flyway 기록 표 권한은 없다.
- `finance_runtime_db_role.action`이 `""`(기본)이면 리소스가 0개다. `create`나 `drop`이면 태스크 정의 1개만 생긴다. 실행은 Owner 승인 후 RunTask 1회다.
- **이 태스크는 관리자 비밀로 공용 DB에 쓴다.** 한 트랜잭션이라 권한이 목록과 하나라도 다르면 전부 취소된다. 모두에게 열려 있어 이 계정도 쓸 수 있는 시퀀스나 `SECURITY DEFINER` 함수가 있어도 취소된다(시스템 스키마 제외).
- 먼저 할 것: 비밀 `ranikun/dev/finance/db-runtime`(JSON `username`=`finance_runtime`, `password`=영문·숫자·`_`·`-` 32자 이상)를 새로 만들고, Finance 실행 역할의 권한 경계와 정책 양쪽에 ARN을 넣는다.
- 순서: `create`로 적용(추가 1, 변경 0, 삭제 0) → 출력된 ARN으로 1회 실행 → 종료 코드 0과 `VERDICT=PASS` 확인 → `""`로 적용(삭제 1).
- 되돌리기: 앱을 이전 비밀로 되돌리고 태스크를 멈춘다 → `drop`으로 같은 순서. 데이터는 지우지 않는다. 열린 접속이나 다른 권한이 남아 있으면 실패하고 아무것도 바꾸지 않는다.
- `login check`에서 실패하면 계정은 이미 만들어진 상태다. `drop` 후 비밀을 고치고 다시 `create`한다.
- 앱이 쓰는 SQL이 바뀌면(새 표, 새 DELETE 등) 권한 목록도 배포 전에 함께 바꾼다.

## 비용 (추정, 공개 목록 가격 기준, 리전별 확인 UNKNOWN)
- 상시 비용: 0 (서비스·스케줄 없음). 로그 그룹 저장료만 남는다 (14일, 로그량에 따라 소액).
- 실행 비용: Fargate 과금 (초 단위). 256 CPU / 512 MiB 기준 us-east-1 목록 가격으로 약 0.0000034 USD/초, 60초 1회 실행 시 약 0.0002 USD 수준 (추정). 리전·플랫폼별 단가는 UNKNOWN.
- 이미지 pull·데이터 전송 비용: 공인 IP 경로 기준 (단가 UNKNOWN).

## 필요한 DB 권한 (RPL-548)
- 게이트가 읽는 카탈로그: `pg_roles`, `pg_auth_members`, `pg_namespace`, `pg_class`, `has_schema_privilege`·`has_database_privilege`·`has_table_privilege`·`has_any_column_privilege`. 권한 부여가 필요 없다.
- `narrow`가 읽는 열: flyway `version`, `success`, `checksum`, `installed_rank`(`ORDER BY`에 쓰임), `platform_accounts.status`. 이 열들에만 `SELECT`를 준다 (Apply 순서 1단계 예시의 열 단위 `GRANT`). 이 PR은 권한을 만들지 않는다. 사용자 생성과 `GRANT`는 Owner 승인 후 Core DB 관리자가 한다.
- 신규 부여는 점검 사용자 1개에 대한 CONNECT, `identity` 스키마 USAGE, 위 열들의 SELECT다 (테이블 전체 SELECT가 아니다). `pg_monitor`·`pg_read_all_stats`는 주지 않는다 (게이트가 실패한다).
- `pg_stat_activity`와 `pg_locks`는 모든 역할이 읽는다. `pg_monitor`·`pg_read_all_stats`는 요구하지 않는다. 역할 멤버십이라 게이트(멤버십 0개)가 실패하므로 부여하면 안 된다.
- 다른 역할 세션의 `state`, `xact_start`, `backend_type`은 권한이 없으면 NULL로 가려진다. `usename`과 `datname`은 보인다. 이 점을 이용해 가려진 세션을 `unreadable_sessions`로 센다.
- `shared_signup`과 `version`·`dev_ai_access`·CHECK는 카탈로그(`pg_attribute`·`pg_constraint`·`pg_class`)만 읽는다. SELECT 권한이 필요 없다.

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
- 다른 역할의 세션은 상태·트랜잭션 시작 시각이 가려진다. 그 수는 `unreadable_sessions`로 따로 출력하고, 보이는 세션이 없을 때 최댓값 자리에 `확인 불가`로 출력한다. 0과 같은 뜻이 아니다.
- `pg_locks`의 `virtualxid`에는 데이터베이스 정보가 없어 클러스터 전체 값이다. 트랜잭션이 있는 백엔드마다 1개를 잡으므로 실행 중인 문장과 자동 청소(autovacuum) 작업도 포함될 수 있다. 열린 트랜잭션 수와 같지 않고 상한값이다. 경과 시간은 알 수 없다. 이 환경에서 autovacuum 실행은 관찰하지 않았다 (UNKNOWN).
- 좁은 범위(`narrow`)는 총 행 수(`platform_accounts_count`)를 출력하지 않는다. 상태별 개수의 합으로 대체한다.
- 좁은 범위도 게이트가 카탈로그를 읽는다. 게이트를 줄이면 안전이 약해지므로 이 읽기는 남긴다 (권한 게이트 유지).
- 잠금 대기(`waiting`)가 0보다 큰 경우는 이 시험에서 재현하지 않았다 (NOT_RUN).
- 열린 트랜잭션 집계는 점검 순간의 스냅샷이다. 60초 기준은 고정값이다.

## 검증 (이 PR)
- 이전 PR 기록 (RPL-548 이전 HEAD, 이 문단의 숫자는 현재 HEAD 결과가 아님): `terraform fmt -check -recursive` 통과, `terraform init -backend=false`·`terraform validate` 통과, `terraform test` 18 passed (contract 4 + check 14). 게이트·READ ONLY 트랜잭션은 SQL 문자열과 순서를 확인한다 (실행은 아님).
- RPL-548 (현재 HEAD): `readonly_report_queries` 시험 추가 (문자열, 현재 DB 한정, pg_locks, 권한 없음, 출력 금지 항목, HCL 안전 문자). 이 환경에는 terraform 바이너리가 없어 fmt·validate·test는 이 HEAD에서 NOT_RUN이다. 현재 HEAD의 CI 결과는 PR 체크에서 확인한다.
- 반례 재현 (실제 PostgreSQL 16, 로컬 임시 클러스터, `tests/core-db-gate-repro.sh`, RPL-548 HEAD에서 실행): 게이트 시나리오 8개, 상태 3개(V1만·V4-V6·CHECK 없이 허용 밖 값), 다른 역할만 트랜잭션을 연 상태(P1), 다른 역할이 `platform_accounts`를 읽고 연 상태(P2, `AccessShareLock` 1개 확인), 같은 역할 세션 보임·60초 경과(P3 두 시점) 모두 기대와 일치 (15개 확인, mismatches 0). 같은 스크립트를 수정 전 SQL(HEAD 기준)에 넣으면 상태 3개와 P1·P2·P3 항목이 실패한다 (출력 헤더 이름이 달라 실패함. 수정 전 값 자체는 실행으로 확인하지 않았고, SQL 분석상 다른 역할 세션은 0과 없음으로 보인다). 게이트 DO 블록은 바꾸지 않았다.
- 인바운드 0과 서비스·스케줄 0은 정적 확인이다. 파일에 `aws_vpc_security_group_ingress_rule`, `aws_security_group_rule`, `aws_ecs_service`, `aws_scheduler_schedule`, EventBridge 리소스가 없다.
- RPL-548 범위 분리 (이 HEAD): `narrow`가 기본이고 `wide`는 명시 선택이다. tftest에 기본값 단언, narrow의 승인 두 조회만 있음 단언, wide의 기존 조회 유지와 `pid IS DISTINCT FROM pg_backend_pid()` 4곳 단언, 잘못된 범위 거부, 기본 꺼짐에서 wide여도 리소스 0개 단언을 추가했다.
- `terraform fmt`·`validate`·`test`: 이 환경에 terraform 바이너리가 없어 NOT_RUN이다 (설치하지 않음). CI 체크에서 확인한다.
- `tests/core-db-gate-repro.sh` (로컬 PostgreSQL 16, 임시 클러스터, RPL-548 이 HEAD): 게이트 8개 시나리오 기대와 일치, narrow 출력이 승인 두 조회 결과만 보여줌, wide 상태·세션·잠금 시나리오 전부 일치 (mismatches 0).
- AWS plan/apply, 실제 DB 연결, 실제 RunTask, CA 다운로드 실행, 이미지 CA 확인: NOT_RUN.

## Identity DB V4~V6 점검·적용 (RPL-548, `identity-db-task.tf`·`identity-db-task.sh`)
목적: DEV Core Identity DB에 V4~V6(계정 상태, dev AI 접근 열, shared_signup 표)을 **사람이 승인한 뒤에만** 적용한다. 자동 배포 게이트가 막고 있는 DB 변경을 한 번짜리 작업으로 옮긴 것이다. 이 PR은 코드·시험·절차만 만든다. 실행하지 않는다.

### 현재 가능한 일과 아닌 일
- 가능: 기본 꺼짐 태스크 정의 1개를 만든다. `check`는 컨테이너 1개, `migrate`는 컨테이너 3개(pre → Flyway → post)다.
- 아님: 이 PR로 DB에 아무것도 적용되지 않는다. 자원 생성(`RunTask`), 서비스, 일정, IAM 역할, 보안그룹, DB 사용자, 비밀값은 만들지 않는다.

### 입력 (`identity_db_task`, sensitive, 기본 `action = ""` → 자원 0)
- `action`: `""`(끔) · `check` · `migrate`. 다른 값은 거부한다.
- `db_host`, `db_port`, `db_name`: 접속 대상. 비밀값이 아니다.
- `check_secret_arn`: 점검용 로그인 비밀의 전체 ARN(끝 `-XXXXXX` 필수, 이 계정·리전). **DEV에서는 관리자 비밀과 같은 ARN을 쓴다.** 그래서 읽기 전용은 계정 권한이 아니라 세션·트랜잭션 설정으로 강제한다(`PGOPTIONS`의 `default_transaction_read_only=on`과 점검 SQL의 `START TRANSACTION READ ONLY`).
- `migrate_secret_arn`: identity 스키마 소유자의 기존 비밀 ARN. `migrate`가 로그인에 쓰고, 점검도 이 비밀의 username을 기대 소유자로 읽는다.
- `runtime_secret_arn`: 앱 런타임 계정의 기존 비밀 ARN. 비우면 `migrate_secret_arn`과 같은 비밀을 쓴다(DEV). username만 읽는다.
- `psql_image`: psql이 들어 있는 이미지, **digest 고정 필수**(태그 거부). pre·post·check 컨테이너가 쓴다. **UNKNOWN**: 이 이미지에 `wget`·`sha256sum`이 있는지 확인하지 않았다. 없으면 스크립트가 시작 시 멈춘다(fail closed). 확인 전에는 실행하지 않는다.
- `migrate_image`: 공식 Flyway CLI 이미지, **digest 고정 필수**(태그 거부). Flyway 컨테이너만 쓴다. **UNKNOWN**: 진입점과 명령(`migrate`) 동작을 실제 이미지로 확인하지 않았다.
- `rds_ca_sha256`: RDS 지역 CA 묶음(bundle)의 sha256, 64자 소문자 16진수, **필수 입력**. 실행 중 받은 묶음의 해시를 이 값과 비교하고, 다르면 DB 호출 전에 멈춘다. 값은 Owner가 확인해 넣는다. 이 저장소에 값을 만들어 적지 않는다(**UNKNOWN**: 현재 묶음의 해시는 확인하지 않았다).
- 사용자 이름과 비밀번호는 ECS `secrets`의 `:username::`·`:password::` 키 참조로만 주입된다. 저장소·state·명령 인자 어디에도 값이 남지 않는다. 비밀 이름도 이 저장소에 적지 않는다.
- 계정 비교: 런타임 계정과 소유자 계정 이름의 비교는 실행 중에 한다. 같으면 진행하고, 다르면 `migrate`의 pre 단계가 적용 전에 멈춘다. 계정 이름은 출력하지 않는다.
- `expected_version`: 실행 전 기대 버전 3~6. 0이면 실행하지 않는다. `migrate`는 3~5만 받는다. 6이면 적용할 것이 없다.
- `migration_commit_sha`, `migration_sha256`: V1~V6 파일을 가져올 platform-services 커밋(40자리 전체 SHA)과 파일별 sha256 여섯 개. 값은 Owner 승인 때 확정하며 이 저장소에 적지 않는다.
- `execution_role_arn`, `log_group_name`, `security_group_id`: 기존 리소스 입력. 새로 만들지 않는다. 실행 역할에 위 비밀의 `secretsmanager:GetSecretValue`가 필요하다(**UNKNOWN**: DEV 실행 역할에 이 권한이 있는지 확인하지 않았다. 없으면 실행하지 않는다).

### 실행 구조 (컨테이너 3개, 순서 강제)
- `check`: 컨테이너 1개(`identity-db-check`). 점검만 하고 끝난다.
- `migrate`: 컨테이너 3개, 같은 작업 안에서 순서를 `dependsOn SUCCESS`로 묶는다. 작업 볼륨(`identity-work`)을 공유한다.
  1. `identity-db-pre`(psql 이미지): 점검, 런타임·소유자 계정 비교, V1~V6 내려받기, 파일마다 sha256 확인. 쓰기는 작업 볼륨(쓰기 가능)에만 한다. `VERDICT=PASS`는 출력하지 않는다.
  2. `identity-db-flyway`(Flyway 이미지, pre 성공 뒤에만 시작): `migrate`를 목표 버전 6으로 실행한다. 작업 볼륨은 읽기 전용이다. 비밀은 migrate 계정의 사용자·비밀번호뿐이다.
  3. `identity-db-post`(psql 이미지, Flyway 성공 뒤에만 시작, essential): 파일 sha256을 다시 확인하고 버전 6 점검을 한다. **`VERDICT=PASS`는 이 단계에서만, 이 단계가 통과했을 때만 나온다.**
- 왜 이 구조인가: 공개 Flyway 이미지에 psql이 있다고 가정하지 않는다. 점검과 Flyway 실행을 분리하면 각 이미지가 맡은 일만 한다. Flyway 실패 뒤에는 post가 시작하지 않는다. 한 단계라도 실패하면 작업 결과는 PASS가 될 수 없다.
- Flyway 연결 설정: JDBC URL에 `socketTimeout=120`, `tcpKeepAlive=true`. `FLYWAY_INIT_SQL`에 `lock_timeout 3s`, `statement_timeout 60s`, `idle_in_transaction_session_timeout 60s`. 이것은 **문장 하나**와 **유휴 트랜잭션**의 상한이다. 작업 전체의 시간 상한이 아니다. 작업 전체는 psql 재시도 상한(컨테이너마다 900초)과 ECS 작업 시간으로 묶인다.
- `REDGATE_DISABLE_TELEMETRY=true`: Flyway의 원격 텔레메트리를 끈다.
- **UNKNOWN(ECS 의존 실패 의미)**: `dependsOn SUCCESS`가 실패 뒤 다음 컨테이너를 막는지, 그리고 essential 컨테이너 종료가 작업 결과를 어떻게 정하는지 이 PR에서 실제 ECS로 확인하지 않았다. 실행 전에 확인이 필요하다. 확인되지 않으면 실행하지 않는다.

### 점검 조건 (check와 migrate의 pre·post가 같은 SQL을 쓴다)
- 세션: `PGOPTIONS`에 `search_path=pg_catalog`, `lock_timeout=3s`, `default_transaction_read_only=on`. 점검 SQL은 `READ ONLY` 트랜잭션, `statement_timeout 30s`.
- 이력: 버전 1..E가 모두 성공, 실패 행 0, E보다 큰 행 없음, V1~V6 checksum이 platform-services `HistoryProfile.canonicalIdentityMigrations`의 값과 같음(적용 전 V1~V3도 대조). 값은 같은 커밋 파일을 줄 단위 CRC32로 계산해 여섯 개 모두 일치를 확인했다.
- `public.flyway_schema_history`를 읽을 수 없으면 없는 것으로 보지 않고 중단한다(권한 거부는 실패로 닫는다).
- 객체: 버전에 맞는 열·제약·표·함수 존재 여부, 상태 CHECK의 허용 값, `convalidated`.
- 허용 밖 상태값 0.
- 소유: migrate 계정이 `platform_accounts`의 소유자이거나 소유자 역할의 구성원(`pg_has_role(..., 'USAGE')`).
- 잠금: 현재 DB(`pg_locks.database = 현재 DB oid`)에서 다른 세션이 대상 표(`platform_accounts`, `shared_signup`)에 잠금을 잡고 있거나 기다리면 중단. 권한이 없는 계정에서 `pg_stat_activity`가 숨기는 세션은 잡지 못할 수 있다.
- 긴 트랜잭션: 60초 초과(보이는 세션만).
- 런타임 계정(E ≥ 6): schema `identity` USAGE, `flyway_schema_history` SELECT, `shared_signup`의 SELECT·INSERT·UPDATE·DELETE를 **각각** 확인한다. 하나라도 없으면 `권한 부여 필요: <항목>`으로 0이 아닌 종료다. 권한 부여(GRANT)는 이 작업이 하지 않는다(Owner 결정).
- 공개 스키마 가드(platform-services `IdentityLegacySchemaGuard`와 같은 조건): `public`에 identity 표 이름이 없고, `public.flyway_schema_history`에 레거시 identity 서명(1 `identity schema`, 2 `refresh session single account`)이 없다.
- 같은 계정 구성: DEV에서 런타임 계정과 소유자 계정이 같은 구성은 허용한다(Owner 확인). 다른 계정이면 migrate는 적용 전에 멈춘다. `platform-core/app/docs/identity-runtime-db.md`의 권한 분리와 다르므로, 같은 계정 구성은 Owner 결정에 명시적으로 포함되어야 한다.

### CLI 경로와 계약 차이
- 이 작업의 CLI 경로는 `IdentityLegacySchemaGuard`와 reconcile을 건너뛴다. `platform-core/app/docs/identity-runtime-db.md` 계약과 다르다. 그래서 가드 조건을 점검 SQL에 넣었다.
- reconcile이 없으므로 같은 계정 구성에서도 권한이 자동으로 취소되지 않는다.
- **적용 방법은 Owner 결정 전까지 `migrate` 실행 금지.** 이 PR은 방법을 확정하지 않았다.

### 파일 전달 방식
- platform-services에는 Flyway 이미지를 굽는 파이프라인이 없다. 고정 커밋의 V1~V6을 실행 중에 원시 파일 주소에서 받고, 파일마다 sha256을 입력값과 대조한다. 한 개라도 다르면 Flyway 전에 멈춘다.
- platform-services 저장소는 공개(GitHub API로 확인)이므로 토큰이 필요 없다.
- 이 저장소에 마이그레이션 SQL을 복제하지 않는다.

### 실행 전 확인 (RunTask 네트워크 포함, 하나라도 미확인이면 실행하지 않는다)
- RunTask 네트워크: 공인 IP 할당, 서브넷, 보안그룹을 실행 시 지정한다. 값은 `identity_db_task_run` 출력의 보안그룹과 기존 DEV 서브넷을 따른다. 인바운드 0이고 DB 포트만 열린 보안그룹인지 확인한다.
- 이미지: `psql_image`에 psql·wget·sha256sum이 있는지, `migrate_image`의 진입점이 Flyway인지 확인한다(위 UNKNOWN).
- `rds_ca_sha256`: Owner가 확인한 해시와 같은지 확인한다.
- 실행 역할: 세 비밀의 읽기 권한과 ECS dependsOn 실패 의미를 확인한다(위 UNKNOWN).

### 실행 흐름 (`check`와 `migrate`는 각각 승인)
1. 계획: 기대 버전·커밋·이미지 digest·CA 해시·sha256을 확정하고 Owner 승인을 받는다.
2. 태스크 정의 등록: `action = "check"`로 plan·apply 후 등록 확인(운영 세션만).
3. 점검 실행 승인 → `RunTask`(check). `VERDICT=PASS`일 때만 통과. 실패는 DB를 바꾸지 않은 상태다.
4. 결과 확인: 이력 버전, `failed` 행 0, 상태 `기타` 0, 기대 소유자 일치, 열린 긴 트랜잭션 0.
5. 스냅샷: 적용 직전 Aurora 수동 스냅샷을 만들고 ID와 시각을 기록한다(런북 §0). 스냅샷이 `available`인지 확인한다.
6. `action = "migrate"`로 바꾸고 별도 승인 → `RunTask`(migrate). pre가 같은 점검을 다시 하고, 통과할 때만 Flyway가 돌고, post가 V6 기대 점검을 한다.
7. 확인: `VERDICT=PASS`와 함께 버전 1~6 성공, 객체(열·제약·표)를 확인한다. `flyway_schema_history`를 직접 고치지 않는다.
8. 자원 제거: `action = ""`로 되돌려 태스크 정의를 등록 해제한다. 적용 뒤에는 DB 사용자 권한 정리도 확인한다.

### 멈춤 조건 (하나라도 해당하면 실행하지 않고 보고)
- `check`가 `VERDICT=FAIL`이다 (기대 버전과 실제 상태가 다르다).
- 이력에 `success = false` 행이 있다, 또는 스냅샷을 확인하지 못했다.
- 긴 트랜잭션(60초 초과)이 있다. 먼저 정리 여부를 Owner가 정한다.
- 연결이 3번 실패한다(Aurora 깨우기 실패 포함). 다시 시도하지 않고 보고한다.
- sha256 불일치, RDS CA 해시 불일치, 커밋 확인 실패, 이미지 digest 불일치.
- 런타임 계정과 소유자 계정이 다르다(migrate는 적용 전 멈춘다).

### 실패 버전별 상태 (앞 버전은 남는다. Flyway는 버전마다 따로 커밋한다)
| 실패 지점 | 상태 | 다음 행동 |
|---|---|---|
| `check`(pre 점검) 실패 | 아무것도 바뀌지 않음 | 원인 확인 후 기대 버전을 다시 정한다 |
| sha256·CA 해시 불일치 | Flyway 실행 전 중단, 변경 없음 | 커밋·해시 입력을 확인한다 |
| V4 중 실패 | 이력 행이 없으면 V4 변경만 롤백됨 | 원인이 해소되면 같은 커밋으로 재실행 가능. 실패 행이 있으면 재실행하지 않고 런북 §6 |
| V5 또는 V6 중 실패 | V4(또는 V5)까지는 남는다 | 버전별 상태를 기록하고 같은 원칙으로 판단 |
| post 실패 | 이력과 객체가 맞지 않을 수 있음 | 재실행하지 않는다. 런북 §3.1 조회 후 Owner 보고 |

### 되돌리기
- 앱만 되돌린다. DB는 그대로 둔다. 이전 이미지가 상태 값 `SUSPENDED`·`WITHDRAWN`을 처리하지 못하므로, 먼저 `status`가 이 값인 행이 0인지 확인한다(런북 §4.1). 0이 아니면 되돌리지 않는다.
- 스키마를 되돌리는 방법(열·표 삭제, 이력 수정, `flyway clean`)은 이 절차에 없다.
- 스냅샷 복원은 최후 수단이다. 같은 클러스터의 세 제품 데이터(Identity, Carelog, Finance)가 함께 과거 시점으로 돌아간다. Owner 승인 없이 하지 않는다.

### 출력 규칙 (정확히)
- 출력하지 않는 것: 비밀번호, SQL 행 값(사용자 데이터). 스크립트는 고정 라벨·개수·버전·checksum만 찍는다.
- 출력될 수 있는 것: 호스트 이름과 사용자 이름. psql 오류 줄과 Flyway 로그에 연결 대상과 계정 이름이 그대로 나온다. 이 로그를 PR·채팅에 붙이기 전에 마스킹한다.

### 점검·시험 범위
- `tests/identity-db-task.tftest.hcl` (CI 실행: `terraform test`): 기본 꺼짐(자원 0), check 계획(컨테이너 1개, 읽기 전용 PGOPTIONS, 비밀 키 참조), migrate 계획(컨테이너 3개, 순서·dependsOn·essential, 읽기 전용 작업 볼륨, Flyway 시간 제한, RDS CA 해시 전달, 평문 환경변수에 사용자·비밀번호 없음, 비밀 참조 개수), 잘못된 action·SSM 이름·비밀 접미사 없음·다른 계정 비밀·태그 이미지(psql·Flyway)·CA 해시 누락·잘못된 CA 해시·기대 버전 0·migrate 6·sha256 여섯 개 미만·입력 누락 거부.
- `tests/identity-db-task-script.sh` (**로컬 전용, CI 미연결**): 가짜 psql·wget·flyway로 stage 순서(pre → Flyway → post)를 재현한다. 17개 시나리오 전부 통과(실행 결과 pass=17 fail=0). 확인 항목: 연결 재시도, pre 실패 시 Flyway·post 안 돎, sha256 불일치 시 적용 안 함, Flyway 실패 시 post 안 돎, post 실패 시 PASS 없음, pre는 `VERDICT=PASS`를 출력하지 않음, 비밀이 실행 폴더 전체(모든 케이스)에 없음, 다른 런타임 계정 거부, 기대 버전 6 거부, CA 다운로드 실패·CA 해시 불일치 시 DB 호출 전 중단. 변형(post 점검 제거, sha256 비교 제거)에서 해당 시나리오가 실패함을 확인했다.
- `tests/identity-check-pg.sh` (**로컬 전용, CI 미연결**): 로컬 임시 PostgreSQL 16(127.0.0.1, 시험용, 종료 후 삭제)에서 점검 SQL을 스크립트에서 추출해 실행한다. 운영과 같은 `PGOPTIONS`를 쓴다. 17개 시나리오 전부 통과.
- NOT_RUN: AWS plan·apply, 실제 DB 접속, RunTask, RDS CA 묶음 실제 다운로드·해시 확인, 이미지의 psql·wget·sha256sum 포함 여부, Flyway 이미지 진입점, ECS dependsOn 실패 의미, 실행 역할의 비밀 읽기 권한, RunTask 네트워크 실제 값, 실제 DEV 계정 권한 확인. CI 실행 번호는 이 PR에서 확인하지 않았다(NOT_RUN).
