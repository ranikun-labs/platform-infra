# DEV release/platform: Core DB 읽기 전용 점검 (platform-services #94)

## 목적
- Core(platform-core identity)의 DEV DB에 마이그레이션을 적용하기 전에 현재 상태를 읽기 전용으로 확인한다.
- 확인 내용: Flyway 이력(`identity.flyway_schema_history`)의 버전·성공 여부·checksum, 서버 버전, `lock_timeout`·`statement_timeout`, `identity.platform_accounts` 행 수 `count(*)`.
- 결과는 CloudWatch 로그로만 남는다. 행 값·개인정보는 출력하지 않는다.

## 이번 변경으로 생기는 것
- 기본값(`core_db_readonly_check_enabled = false`)에서는 리소스 0개이고, Secrets Manager 조회도 하지 않는다. 병합만으로는 AWS 리소스가 생기지 않는다.
- 상시 인프라는 없다. 서비스·스케줄·공개 경로·인바운드 규칙을 만들지 않는다.
- Terraform 코드와 mock 테스트만 추가한다. 이 변경으로 plan/apply를 실행하지 않았다.

## 리소스 (enabled = true 일 때)
예상 Plan (create, 기존 리소스 변경 0 가정):

| 주소 | action |
|---|---|
| `data.aws_secretsmanager_secret.core_db_check[0]` | read (이름으로 ARN 조회, 값은 읽지 않음) |
| `aws_security_group.core_db_check[0]` | create (인바운드 0개, 전용) |
| `aws_vpc_security_group_egress_rule.core_check_{https,dns_udp,dns_tcp,db}[0]` | create (아웃바운드 4개: 443, DNS 53 UDP/TCP, DB 포트) |
| `aws_cloudwatch_log_group.core_db_check[0]` | create (`/ecs/dev-core-db-readonly-check`, 14일 보존) |
| `aws_iam_role.core_db_check_execution[0]` | create (ECS 실행 역할, task role 없음) |
| `aws_iam_role_policy.core_db_check_execution[0]` | create (시크릿 1개 `GetSecretValue`, 로그 스트림 쓰기, KMS 설정 시 키 1개 `Decrypt`) |
| `aws_ecs_task_definition.core_db_check[0]` | create (Fargate, awsvpc, 256 CPU / 512 MiB) |

- 출력 `core_db_readonly_check_task_family`: 비활성 시 null, 활성 시 `dev-core-db-readonly-check`.
- 기존 `module.release` 리소스 변경은 mock 테스트에서만 확인했다. 실제 plan 결과는 NOT_RUN이다.
- plan을 실행하는 역할에 `secretsmanager:DescribeSecret`이 필요한지는 **첫 Plan 때 확인한다.** 필요하면 별도 Owner Gate로 권한을 추가한다. 이 PR은 권한을 추가하지 않는다.

## 입력 (`core_db_readonly_check`, sensitive)
- `image`: 기본값 `postgres@sha256:38fc304aa5b136f221507ef048367b45c83eb46f171b72bb944de128966a79d6`.
  - 공식 `postgres:16-alpine`의 멀티 아키텍처 index digest다. Aurora dev-shared 엔진 16.15(메이저 16)와 맞춘다.
  - 근거: 2026-12-15 Docker Hub 레지스트리 manifest 조회 결과 `docker-content-digest` = `sha256:38fc304a…`. linux/amd64 하위 manifest는 `sha256:5d522d05…`이다. X86_64 Fargate는 amd64 하위 manifest로 풀린다.
  - 태그는 거부한다. 다른 digest로 바꾸면 PR에서 근거를 같이 갱신한다.
- `db_host`, `db_port`(기본 5432), `db_name`: 활성화 시 필수. 호스트명만 허용 (스킴·계정·경로 거부).
- `db_secret_name`: 활성화 시 필수. **ARN이 아니라 시크릿 이름**이다. 루트가 `aws_secretsmanager_secret` data source로 ARN을 찾는다. 커밋에 ARN과 계정번호를 넣지 않는다. 시크릿 키는 `username`, `password`.
- `db_secret_kms_key_arn` (기본 null): 시크릿이 고객 관리형 KMS 키로 암호화된 경우에만 키 ARN 1개를 넣는다. null이면 `kms:Decrypt` 문장이 없다. `kms:ViaService = secretsmanager.<region>` 조건으로 제한한다.
- `execution_permissions_boundary_arn` (기본 null): 실행 역할에 붙일 기존 boundary ARN 입력. **기존 boundary를 재사용하지 않았다.** `release-boundaries`의 `core_task`는 Core ECS task용이라 이 역할에 맞지 않고, 다른 경계도 맞지 않는다. 새 boundary는 만들지 않았다. 따라서 값은 **UNKNOWN(미지정)**이고 null이 기본이다. Owner가 적합한 boundary를 정하면 그때 넣는다. 새 boundary는 만들지 않는다.
- `log_retention_days` (기본 14): 1·3·5·7·14·30만 허용.

### 켜기·입력 방식
- 이 root(`environments/dev/release/platform`)에는 `dev-pinned.tfvars` 같은 고정 입력 파일이 **없다**. 확인 결과 `environments/dev/platform`에만 있다. 새 메커니즘을 만들지 않았다.
- 활성화 값은 기존 방식대로 운영자가 검토된 tfvars 또는 `-var`로 넘긴다. 기본 false가 코드에 고정돼 있어 누락해도 꺼진 상태가 된다.

## Owner Gate (순서대로, 각 단계 승인 필요)
1. 병합: 리소스 0개 변경이다.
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
3. 시크릿 이름·KMS 여부·boundary 결정 후 `core_db_readonly_check_enabled = true` apply (Owner Apply Gate). 4개 리소스와 시크릿 조회 1개만 생긴다.
4. 점검 실행 (수동 RunTask, 아래 절차).
5. 점검 후 비활성으로 되돌릴지 Owner가 결정한다. 유지 시 비용은 로그 저장뿐이다.

## 네트워크 (공인 IP 서브넷 + 전용 보안그룹, 인바운드 0)
- 기존 서비스와 같은 방식이다. 태스크는 **공인 IP 서브넷**에서 `assignPublicIp=ENABLED`로 실행한다. 서브넷 ID는 RunTask 때 넘긴다 (입력 `subnet_ids`, 값은 운영 레포 변수).
- 전용 보안그룹 `aws_security_group.core_db_check`(출력 `core_db_readonly_check_security_group_id`)는 **인바운드 규칙이 없다.** 이 루트에는 인바운드 리소스가 정의돼 있지 않다.
- 아웃바운드는 4개만 둔다. NAT·VPC endpoint는 쓰지 않는다.
  1. TCP 443 → `0.0.0.0/0`: Docker Hub 이미지 pull, RDS CA 번들 다운로드.
  2. UDP·TCP 53 → `vpc_cidr_ipv4`: VPC 리졸버 DNS.
  3. DB 포트 → `db_security_group_id`(참조): Core DB에만 연결한다.
- **한계**: 443 아웃바운드는 `0.0.0.0/0` 전체다. 보안그룹은 호스트 이름으로 제한할 수 없어 Docker Hub와 RDS CA 호스트만 허용하지 못한다. 이는 알려진 한계다. 공인 IP가 있어 인바운드 경로는 없지만, 아웃바운드 범위는 넓다.
- **DB 쪽 인바운드는 이 루트에 없다.** DB 보안그룹의 인바운드는 `environments/dev/shared`의 `database_ingress_security_group_ids` 맵이 소유한다. 이 점검 SG ID를 그 맵에 추가하는 별도 변경이 필요하다 (다른 루트이므로 이 PR에서 하지 않음, Owner Gate). 기존 DB 규칙이 이미 이 SG를 허용하는지는 UNKNOWN이다.
- 이미지 pull과 CA 다운로드가 실패하면 태스크는 fail-closed로 중단된다 (DB에 연결하지 않음).
- CA 번들은 태스크 시작 때 받는다 (이미지에 굽지 않음). 고정 해시는 없다. `wget`이 TLS 검증을 하려면 이미지에 CA 인증서가 있어야 하며, 이는 UNKNOWN이다 (활성화 후 첫 실행에서 확인).

## 실행 절차 (활성화 후)
- 네트워크: 전용 보안그룹 1개와 공인 IP 서브넷을 사용한다. `assignPublicIp=ENABLED`. 인바운드 규칙은 열지 않는다. 실제 서브넷·보안그룹 값은 운영 레포 변수에서 확인한다.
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
- 태스크 시작 실패 (시크릿 접근 거부, KMS 거부, 이미지 pull 실패): 실행 역할·시크릿 이름·KMS 키 권한·NAT 경로를 확인한다. 같은 방식으로 재시도하지 않는다.
- CA 다운로드 실패 또는 `wget` TLS 검증 실패: 네트워크·이미지 CA 문제다. DB 접속을 시도하지 않고 중단한다.
- psql 종료 코드 ≠ 0 (`ON_ERROR_STOP`): 출력 오류를 보고하고 중단한다.
- `flyway_schema_history`에 `success = false` 행이 있거나 checksum이 예상과 다르면 DB 적용을 중단하고 Owner에게 보고한다.
- 쓰기 시도 오류 또는 권한 부족 오류가 보이면 DB 사용자 권한이 설계와 다르다는 뜻이므로 즉시 중단한다.
- 타임아웃(`statement_timeout` 30초, `lock_timeout` 3초) 발생 시 재실행하지 않고 원인을 본다.

## 비용 (추정, 공개 목록 가격 기준, 리전별 확인 UNKNOWN)
- 상시 비용: 0 (서비스·스케줄 없음). 로그 그룹 저장료만 남는다 (14일, 로그량에 따라 소액).
- 실행 비용: Fargate 과금 (초 단위). 256 CPU / 512 MiB 기준 us-east-1 목록 가격으로 약 0.0000034 USD/초, 60초 1회 실행 시 약 0.0002 USD 수준 (추정). 리전·플랫폼별 단가는 UNKNOWN.
- 이미지 pull·데이터 전송 비용: 공인 IP 경로 기준 (단가 UNKNOWN).

## 알려진 한계 (PR Known limitations)
- 실행 role boundary 없음: 실행 역할의 permissions boundary는 기본 null이다 (UNKNOWN). 새 boundary를 만들지 않았고 기존 `core_task` boundary는 맞지 않는다. 실행 역할 정책은 시크릿 1개 읽기와 이 점검 로그 쓰기만 허용한다. `carelog` migrate 역할은 boundary를 쓴다. Owner 결정 필요.
- plan role의 `secretsmanager:DescribeSecret` 필요 여부는 첫 Plan 때 확인한다. 필요하면 별도 Owner Gate로 추가한다. 이 PR은 권한을 추가하지 않았다.
- 443 아웃바운드는 `0.0.0.0/0`이다 (호스트 제한 불가). 인바운드는 없다.
- DB 쪽 인바운드 규칙은 shared 루트 소유다. 이 루트에 없으므로 활성화 전에 shared 루트에 별도 변경이 필요하다 (Owner Gate).
- CA 번들은 실행 때마다 받으며 고정 해시가 없다. 신뢰는 RDS 호스트 TLS에 의존한다. 이미지의 CA 존재는 UNKNOWN이다.
- KMS 사용 여부는 UNKNOWN이다. 사용하면 `db_secret_kms_key_arn`을 넣는다. KMS 문장의 내용은 mock으로 검증할 수 없었다 (구문만 validate 통과).
- DB 사용자 권한이 읽기 전용인지 자동으로 검증하지 않는다. Owner Gate 2단계의 수동 확인이 필요하다 (NOT_RUN).

## 검증 (이 PR)
- `terraform fmt -check -recursive`: 통과.
- `terraform init -backend=false`, `terraform validate`: 통과.
- `terraform test` (mock provider, AWS 호출 없음): 13 check tests + 4 existing contract tests passed. 인바운드 0과 서비스·스케줄 0은 정적 확인이다 (`ingress` 속성은 plan 시점에 알 수 없어 테스트로 단언할 수 없음). 확인: 파일에 `aws_vpc_security_group_ingress_rule`, `aws_security_group_rule`, `aws_ecs_service`, `aws_scheduler_schedule`, EventBridge 리소스가 없다. 비활성 0 리소스·0 조회, 활성 4 리소스, 읽기 전용 SQL·verify-full·CA URL·pinned image, 시크릿 이름 참조, boundary는 입력만 사용, 필수값 누락·태그 이미지·시크릿 ARN을 이름으로 넣은 입력·자격증명 호스트·잘못된 KMS ARN·타 계정 시크릿 거부.
- AWS plan/apply, DB 연결, 실제 RunTask, CA 다운로드 실행, 이미지 CA 확인: NOT_RUN.
