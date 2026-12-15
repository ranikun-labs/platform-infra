# DEV release/platform: Core DB 읽기 전용 점검 (platform-services #94)

## 목적
- Core(platform-core identity)의 DEV DB에 마이그레이션을 적용하기 전에 현재 상태를 읽기 전용으로 확인한다.
- 확인 내용: Flyway 이력(`identity.flyway_schema_history`)의 버전·성공 여부·checksum, 서버 버전, `lock_timeout`·`statement_timeout`, `identity.platform_accounts` 행 수 `count(*)`.
- 결과는 CloudWatch 로그로만 남는다. 행 값·개인정보는 출력하지 않는다.

## 이번 변경으로 생기는 것
- 기본값(`core_db_readonly_check_enabled = false`)에서는 리소스 0개다. 병합만으로는 AWS 리소스가 생기지 않는다.
- 상시 인프라는 없다. 서비스·스케줄·공개 경로·인바운드 규칙을 만들지 않는다.
- Terraform 코드와 mock 테스트만 추가한다. 이 변경으로 plan/apply를 실행하지 않았다.

## 리소스 (enabled = true 일 때)
예상 Plan (create, 기존 리소스 변경 0 가정):

| 주소 | action |
|---|---|
| `aws_cloudwatch_log_group.core_db_check[0]` | create (`/ecs/dev-core-db-readonly-check`, 14일 보존) |
| `aws_iam_role.core_db_check_execution[0]` | create (ECS 실행 역할, task role 없음) |
| `aws_iam_role_policy.core_db_check_execution[0]` | create (DB 비밀값 `GetSecretValue` 1개 + 로그 스트림 쓰기) |
| `aws_ecs_task_definition.core_db_check[0]` | create (Fargate, awsvpc, 256 CPU / 512 MiB) |

- 출력 `core_db_readonly_check_task_family`: 비활성 시 null, 활성 시 `dev-core-db-readonly-check`.
- 기존 `module.release` 리소스 변경은 mock 테스트에서만 확인했다. 실제 plan 결과는 NOT_RUN이다.

## 입력
- `core_db_readonly_check_enabled` (bool, 기본 false)
- `core_db_readonly_check` (object, sensitive): `image`(digest 고정 필수, 태그 거부), `db_host`(호스트명만, 계정·URL 거부), `db_port`, `db_name`, `db_secret_arn`(ARN 참조만, 이 계정·리전이어야 함), `log_retention_days`(1·3·5·7·14·30).
- 활성화 시 `image`, `db_host`, `db_name`, `db_secret_arn`이 모두 필요하다. 빠지면 plan이 실패한다.
- 이미지 digest는 **UNKNOWN**이다. 공개 psql 이미지를 Owner가 고르고 digest를 확인한 뒤 넣는다. 이 PR에는 값을 넣지 않았다.

## Owner Gate (순서대로, 각 단계 승인 필요)
1. 병합: 리소스 0개 변경이다. 병합 후에도 아래 단계 전에는 실행하지 않는다.
2. DB 읽기 전용 사용자 생성 (Core DB 관리자가 수동으로, 이 저장소 밖에서).
   - 비밀번호는 생성 즉시 Secrets Manager 시크릿(`username`, `password` 키)에만 넣는다. 명령 이력·문서·Git에 남기지 않는다.
   - 권한 예시 (값은 placeholder):
     ```sql
     CREATE ROLE core_readonly LOGIN CONNECTION LIMIT 2;  -- 비밀번호는 시크릿 생성 절차로 설정
     ALTER ROLE core_readonly SET default_transaction_read_only = on;
     GRANT CONNECT ON DATABASE <db_name> TO core_readonly;
     GRANT USAGE ON SCHEMA identity TO core_readonly;
     GRANT SELECT ON identity.flyway_schema_history, identity.platform_accounts TO core_readonly;
     ```
   - 쓰기·DDL·다른 스키마 권한이 없어야 한다. 적용 후 `\dn+`, `\dp identity.*`로 확인한다 (NOT_RUN).
3. 시크릿 ARN 확정 후 `core_db_readonly_check_enabled = true`로 apply (Owner Apply Gate). 이때 4개 리소스만 생긴다.
4. 점검 실행 (수동 RunTask, 아래 절차).
5. 점검 후 `core_db_readonly_check_enabled = false`로 되돌리는 apply를 하거나 리소스를 유지할지 Owner가 결정한다. 유지 시 비용은 로그 저장뿐이다.

## 실행 절차 (활성화 후)
- 네트워크: 기존 Core DB 클라이언트 보안그룹 1개와 프라이빗 서브넷만 사용한다. `assignPublicIp=DISABLED`. 새 인바운드 규칙을 열지 않는다. 서브넷·보안그룹 ID는 Terraform에 넣지 않고 RunTask 때 넘긴다 (실제 값은 운영 레포 변수에서 확인).
  ```
  aws ecs run-task --cluster <DEV_CLUSTER> --task-definition dev-core-db-readonly-check --launch-type FARGATE \
    --network-configuration "awsvpcConfiguration={subnets=[<PRIVATE_SUBNET_IDS>],securityGroups=[<DB_CLIENT_SG>],assignPublicIp=DISABLED}"
  ```
- 결과: `aws logs tail /ecs/dev-core-db-readonly-check --since 30m`. 종료 코드가 0인지 `describe-tasks`로 확인한다.
- 권한: 실행자에게 아래 초안을 적용한다 (이 PR은 적용하지 않음, Owner 검토 필요).
  - `ecs:RunTask` (task definition `dev-core-db-readonly-check:*`, cluster ARN, `ecs:cluster` 조건)
  - `ecs:DescribeTasks` (`task/<cluster>/*`, `ecs:cluster` 조건)
  - `iam:PassRole` (`dev-core-db-readonly-check-execution` 역할 ARN, `iam:PassedToService = ecs-tasks.amazonaws.com`)
  - 로그 읽기(`logs:GetLogEvents`, `/ecs/dev-core-db-readonly-check`)는 별도 검토한다.

## 실패·중단 조건 (하나라도 해당하면 중단하고 보고)
- 태스크 시작 실패 (비밀값 접근 거부, 이미지 pull 실패): 실행 역할·시크릿 ARN·KMS 키 권한을 확인한다. 같은 방식으로 재시도하지 않는다.
- psql 종료 코드 ≠ 0 (`ON_ERROR_STOP`): 출력 오류를 보고하고 중단한다.
- `flyway_schema_history`에 `success = false` 행이 있거나 checksum이 예상과 다르면 DB 적용을 중단하고 Owner에게 보고한다.
- 쓰기 시도 오류 또는 권한 부족 오류가 보이면 DB 사용자 권한이 설계와 다르다는 뜻이므로 즉시 중단한다.
- 타임아웃(`statement_timeout` 30초, `lock_timeout` 3초) 발생 시 재실행하지 않고 원인을 본다.

## 비용 (추정, 공개 목록 가격 기준, 리전별 확인 UNKNOWN)
- 상시 비용: 0 (서비스·스케줄 없음). 로그 그룹 저장료만 남는다 (14일, 로그량에 따라 소액).
- 실행 비용: Fargate 과금 (초 단위). 256 CPU / 512 MiB 기준 us-east-1 목록 가격으로 약 0.0000034 USD/초, 1회 60초 실행 시 약 0.0002 USD 수준 (추정). 리전·플랫폼별 단가는 UNKNOWN.
- 이미지 pull·NAT 데이터 전송 비용: 프라이빗 서브넷 경로에 따라 다름 (UNKNOWN).

## 알려진 한계 (PR Known limits)
- `PGSSLMODE=require`는 TLS를 쓰지만 서버 인증서를 검증하지 않는다. 공개 psql 이미지에 RDS CA가 없기 때문이다. `verify-full`로 올리려면 CA 번들을 넣은 이미지를 Owner가 정해야 한다 (미결정).
- 실행 역할에 permissions boundary를 두지 않았다. `carelog` migrate 역할은 boundary를 쓴다. 이 점검은 시크릿 1개 읽기만 허용하는 최소 정책이지만, 일관성을 위해 boundary를 둘지 Owner가 결정한다 (미결정).
- 시크릿이 고객 관리형 KMS 키를 쓰면 `kms:Decrypt`가 추가로 필요하다. 현재 KMS 사용 여부는 UNKNOWN이다.
- DB 사용자 권한이 읽기 전용인지 자동으로 검증하지 않는다. 2단계의 수동 확인이 필요하다 (NOT_RUN).
- 이미지 digest는 미정(UNKNOWN)이므로 활성화 전에는 실제 점검을 할 수 없다.

## 검증 (이 PR)
- `terraform fmt -check -recursive`: 통과.
- `terraform init -backend=false`, `terraform validate`: 통과.
- `terraform test` (mock provider, AWS 호출 없음): 10 passed. 비활성 0 리소스, 활성 4 리소스, 읽기 전용 명령, 시크릿 참조, 태그 이미지·자격증명 호스트·타 계정 시크릿 거부, digest 없음 거부.
- AWS plan/apply, DB 연결, 실제 RunTask: NOT_RUN (금지·Owner Gate).
