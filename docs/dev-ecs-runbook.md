# Carelog·Finance DEV Terraform 실행 안내

대상은 AWS DEV의 기존 SCG, Platform Core, Carelog BE, Finance BE이다. 현재 소스는 실행 검토용 후보이며, 대상 계정의 AWS 인벤토리·비용·변경 승인을 확인한 뒤 기존 자원과 대조해야 한다.

## 루트와 입력

| 루트 | 소유 대상 | 넘길 값 |
| --- | --- | --- |
| `shared` | VPC, 두 AZ의 public/private 서브넷, 선택형 NAT, Aurora, private Valkey 후보, ECS 클러스터, Cloud Map, DB/Valkey 유입 규칙 | VPC·서브넷 ID, 클러스터 ARN, Cloud Map ID와 이름, DB·Valkey 주소 |
| `platform` | 공개 HTTPS ALB, SCG IP 대상 그룹, Gateway와 Core의 사설 태스크, 계약 기반 Audit Queue/DLQ | SCG SG ID, Core SG ID, ALB DNS·Hosted Zone, 서비스 이름·태스크 revision |
| `carelog`, `finance` | 제품별 서비스, 로그, IAM, Cloud Map, SCG에서 제품으로 들어오는 유입 규칙 | 제품 SG ID, 서비스 이름·태스크 revision |

DEV state는 `dev/{shared,platform,carelog,finance}/terraform.tfstate` 키와 각각의 S3 lockfile을 사용한다. 승인된 S3 버킷·리전·암호화·키별 IAM은 초기화 전에 외부에서 준비한다. 같은 버킷의 state를 다른 루트 역할로 읽거나 쓸 수 없는지 확인한다. 제품 역할에는 공용 DB 또는 Valkey SG 수정 권한을 부여하지 않는다. 루트 사이에는 위 식별자만 전달하고 DB 관리자 암호나 런타임 Secret 값을 입력 파일과 plan 로그에 담지 않는다. 앱에서 사용할 역할별 DB 계정과 Secret 참조는 별도 준비한다.

## DEV 최초 기동 순서

1. DEV 계정과 리전, 기존 리소스, S3 state, DNS/ACM, ECR digest, 외부 OAuth 및 HTTPS egress, Aurora 호환 버전, DB schema/role, 승인된 앱 시크릿과 비용 한도를 먼저 확인한다. 이미 관리 중인 자원은 소유 상태를 확인하고 필요하면 별도 import plan을 준비한다.
2. `shared`를 빈 데이터 유입 규칙으로 적용한다. 공개 웹 흐름을 열기 전 PostgreSQL 호환 및 DB 백업·복구를 검증한다. Valkey 후보는 기본 비활성이다. 현재 Core의 Identity Redis 빈은 TLS 설정이 없는 Lettuce 연결을 만든다. 정확한 Core·SCG 릴리스에서 TLS와 OAuth 상태·토큰 차단 동작을 검증한 뒤 이 관리형 Valkey를 선택한다. 그전에는 동일 계약을 충족하는 별도 검증된 private 캐시가 필요하다. NAT 후보는 단일 AZ DEV 구성이다.
3. `platform`과 제품 두 루트는 처음에 0 Task로 초기화한다. Platform과 제품 간 SG ID를 먼저 맞추고 Carelog/Finance를 병렬로 준비한다. Cloud Map 이름과 앱 URI·포트를 동일한 계약으로 설정한다.
4. `shared`에서 승인된 워크로드 SG만 DB/Valkey에 허용한다. 제품 마이그레이션 담당자가 승인된 단일 실행 경로를 사용해 DB 역할·스키마를 검증한다. DB 관리자 Secret ARN은 관리 경로 전용이다.
5. 지정된 DEV 서비스에서 한 태스크씩 시작하고 Cloud Map·ALB readiness 뒤 실제 OAuth·제품 API를 확인한다. Carelog 고객/후속 일정과 Finance 저널의 저장·목록·상세·재조회까지 각각 검증한다. Finance의 실계정 경로에는 승인된 SCG 전용 라우팅·Identity 계약이 필요하다. 로컬 synthetic reference auth를 공개 DEV 인증에 사용하지 않는다.

GitHub의 기본 검사 workflow는 backend 없이 검사한다. 실제 plan/apply는 계정과 루트가 확인된 별도 환경에서 단일 루트의 검토 대상 커밋과 실행 역할로 진행한다. 저장한 plan을 비공개로 취급하고, 승인받은 동일 plan만 적용한다. Merge는 apply를 시작하지 않는다. IaC는 설정 변경으로 생긴 baseline task definition을 등록한다. 실행 중인 revision과 desired count의 변경은 해당 서비스의 릴리스·스케일 제어 절차가 맡는다. 구성 변경으로 baseline revision이 바뀌면 릴리스 절차에서 그 revision을 검토 후 활성화한다. 이전 revision은 서비스가 참조하지 않고 롤백 보존 기간이 지난 뒤 릴리스 책임자가 정리한다.

## Cloudflare Tunnel DEV 후보

`platform`의 선택 입력 `gateway_cloudflared`에 DEV ECR로 미러링한 cloudflared 이미지의 고정 digest, 해당 ECR 저장소 ARN, 전용 Secrets Manager 토큰 ARN을 지정한다. 고객 관리형 KMS 키를 쓰는 경우 해당 키 ARN은 Gateway의 `execution_kms_key_arns`에 넣는다. 토큰 값은 Terraform 입력에 넣지 않는다.

Cloudflare의 원격 관리 Tunnel에 고정 DEV API 호스트명을 등록하고 대상을 `http://localhost:8080`으로 지정한다. 커넥터는 Gateway와 같은 Task에서 Gateway 헬스 체크 성공 후 시작한다. 외부에서 Task에 인바운드 포트를 열지 않는다. Cloudflare로 나갈 TCP 또는 UDP 7844와 ECR·Secrets·Logs 및 제품 OAuth·캐시에 필요한 송신 연결을 실제 Task에서 확인한다.

ALB를 끄려면 Gateway Tunnel 입력이 필요하다. NAT 없는 경로는 각 루트에서 public subnet과 공개 IP를 명시 선택한다. 새 서비스의 최초 Task는 이전 revision을 지정하지 않으면 Terraform baseline을 사용한다. 기존 서비스에 커넥터를 처음 추가할 때는 현재 revision을 복구용으로 기록하고, 검토한 `gateway_baseline_task_definition_arn`을 승인된 DEV 운영 경로에서 직접 활성화한다. 이미지 릴리스는 활성 revision의 앱 이미지만 바꾸므로 신규 커넥터를 도입할 수 없다. 기존 ALB를 사용 중이면 고정 Tunnel 호스트명과 복구 동작을 검증한 뒤 별도 plan으로 ALB를 제거한다. Tunnel 연결, 같은 호스트명에서 두 제품의 로그인과 저장·재조회, 0→1 재기동을 확인한다.

## 수동 0→1 검증

승인된 DEV 역할·리전으로 진행한다. `aws sts get-caller-identity`에서 실행 역할을 확인하고, `shared`의 `cluster_arn`과 각 루트의 서비스 출력, 승인된 활성 revision ARN을 사용한다. 동일 서비스에서 다른 릴리스·스케일러·운영자가 동시에 desired count를 갱신하는지 먼저 확인한다. 아래 조회와 갱신 사이에 AWS가 조건부 업데이트를 보장하지 않으므로 단일 운영자 조건에서만 실행한다.

```bash
# DEV_CLUSTER_ARN, DEV_SERVICE_NAME, DEV_AWS_REGION을 검토한 값으로 설정한다.
aws ecs describe-services --region "$DEV_AWS_REGION" \
  --cluster "$DEV_CLUSTER_ARN" --services "$DEV_SERVICE_NAME" \
  --query 'services[0].{status:status,count:desiredCount,running:runningCount,pending:pendingCount,revision:taskDefinition}'

# ACTIVE 서비스, desired/running/pending 0, 승인된 revision을 확인한 경우만 실행한다.
aws ecs update-service --region "$DEV_AWS_REGION" \
  --cluster "$DEV_CLUSTER_ARN" --service "$DEV_SERVICE_NAME" --desired-count 1
aws ecs wait services-stable --region "$DEV_AWS_REGION" \
  --cluster "$DEV_CLUSTER_ARN" --services "$DEV_SERVICE_NAME"
```

Core와 선택한 제품의 내부 상태·DB 접근부터 확인한다. ALB를 쓰는 경우 대상 그룹 상태를 확인하고, Tunnel인 경우 Gateway 컨테이너 헬스 및 Cloudflare Tunnel 연결 상태와 외부 API readiness를 확인한다. 이 절은 desired 0인 서비스의 기동만 다룬다. 활동 중인 서비스의 desired를 0으로 내리는 것은 의도된 다운타임이므로 별도 승인된 창에서만 한다. 외부에서 실제 로그인과 사용자 API가 성공해야 복귀 검증을 완료한다. 시간이 초과되면 ECS 이벤트·중단 이유·CloudWatch 로그·대상 상태를 확인해 승인된 기존 revision 복구 또는 수동 유지로 전환한다. 자동 종료 없이 테스트를 끝내고, 별도 승인된 드레이닝 절차에서만 0으로 내린다.

## 롤백 금지 목록과 롤아웃 순서

이 절은 DEV 라이브 상태를 기준으로 한다. 롤백은 이미지 태그만 되돌리는 작업이 아니다. 태스크 정의(설정·Secret 참조·IAM·Tunnel 컨테이너)가 함께 맞아야 한다.

### Gateway

- **금지:** `ranikun-platform-dev-gateway`의 revision `:2`, `:3`로 롤백하지 않는다. 두 revision에는 `cloudflared-quick`(Quick Tunnel, `--url`, 무인증 공개 URL)이 있어 롤백하면 Gateway가 공개 인터넷에 다시 노출된다.
- **금지:** `:1`로 롤백하지 않는다. Quick Tunnel은 없지만 FE CORS용 `SPRING_APPLICATION_JSON`이 없다.
- **롤백 목표:** Quick Tunnel이 없는 새 baseline revision이다. IaC가 `gateway_baseline_task_definition_arn`으로 출력하는 revision을 검토한 뒤 사용한다. 이 revision은 `named Tunnel(cloudflared, 토큰 Secret)` 또는 Tunnel 없음만 가진다. 현재 DEV에는 이 조건을 만족하는 활성 이력이 없으므로, 첫 롤아웃에서 이 revision을 먼저 COMPLETED로 만들어야 한다.
- **Circuit breaker:** Gateway 서비스는 `deployment_circuit_breaker{enable=true, rollback=true}`다. 롤아웃이 실패하면 ECS는 **마지막 COMPLETED 배포의 revision으로 자동 롤백**한다. 그래서 자동 롤백 기준점을 먼저 quick-free revision으로 바꿔야 한다. rollback을 끄는 대안은 실패 배포 보호를 함께 잃으므로 채택하지 않는다.
- **전제 (릴리스 게이트):** baseline quick-free revision이 COMPLETED가 되기 전에는 gateway 릴리스 워크플로(`dev-ecs-release.yml`)를 실행하지 않는다. 워크플로는 `previous`(현재 revision)와 후보 정의를 컨테이너 단위 구조로 검사한다. `cloudflared-quick` 이름·이미지, command·entryPoint의 `--url`·`--hello-world`(=형식 포함), `TUNNEL_URL`·`TUNNEL_HELLO_WORLD` 환경변수, `trycloudflare` 값이 있으면 등록과 롤백을 모두 거부한다. 문자열 부분일치는 쓰지 않는다. CORS용 `SPRING_APPLICATION_JSON`에는 `-url` 문자열이 정상적으로 들어 있다. 그래도 릴리스 전에 baseline 완료를 먼저 확인한다.
- **롤아웃 순서 (단일 운영자, 승인된 창):**
  1. 현재 상태 기록: `describe-services`로 `desiredCount`, `runningCount`, `taskDefinition`, `deployments`를 저장한다.
  2. desired 0을 유지한 채 새 quick-free revision으로 갱신한다: `aws ecs update-service --cluster ... --service ... --task-definition <새 revision ARN> --desired-count 0`. 현재 desired가 0이면 이 단계는 다운타임이 없다. 0이 아니면 의도된 다운타임이므로 승인 창에서만 한다.
  3. 확인 조건을 **모두** 만족해야 다음 단계로 간다: `deployments | length == 1`, `deployments[0].taskDefinition == <새 revision ARN>`, `deployments[0].rolloutState == "COMPLETED"`, `desiredCount == 0`. 하나라도 다르면 중단한다. `:3` 배포가 남아 있으면 circuit breaker의 자동 롤백 기준점이 아직 quick 포함 revision이다.
  4. `--desired-count 1`로 올리고 `aws ecs wait services-stable`로 대기한다.
  5. 4단계가 실패하면(timeout, runningCount 미달, 헬스 실패): ECS 이벤트와 task `stoppedReason`을 확인하고 원인을 고친다. **재시도를 반복하지 않는다.** 원인을 확인하지 못했으면 `--desired-count 0`으로 되돌린다. 이 단계는 배포가 아니므로 circuit breaker가 감시하지 않아 자동 롤백도 없다. `:2`·`:3`·`:1`로 되돌리지 않는다.
  6. Gateway 컨테이너 헬스, Cloudflare Tunnel 연결, 외부 API readiness를 확인한다.
- **검증:** 롤아웃 후 `describe-task-definition`으로 활성 revision에 Quick Tunnel 토큰이 없는지 확인한다. IaC `gateway_baseline_has_no_quick_tunnel`은 mock provider 기반 회귀 테스트다. 실제 plan 차단은 `gateway-tunnel.tf`의 precondition이 `modules/gateway-quick-tunnel-rules` 판정을 검사해 맡는다. 같은 규칙을 릴리스 워크플로 jq 가드와 `scripts/tests/fixtures/quick-tunnel/cases.json` 공통 픽스처로 양쪽에서 검증한다.
- **정리:** 이전 revision(`:2`, `:3`)은 서비스 참조 여부와 관계없이 deregister하지 않는다. deregister는 이미 참조 중인 서비스의 자동 롤백 대상 지정을 막지 못하기 때문이다. 목록에서 제외하는 작업은 보존 기간이 지난 뒤 릴리스 책임자가 한다.

### Core

- **금지:** `ranikun-platform-dev-core:2`로 롤백하지 않는다. 이 revision의 `PLATFORM_IDENTITY_PRODUCT_CLAIMS_SERVICE_SECRET`은 gateway-internal Secret을 참조한다. platform 적용으로 Core 실행 role의 `gateway-internal` 권한이 inline 정책에서 제거되므로 task가 Secret을 읽지 못하고 시작에 실패한다.
- **호환 롤백 대상:** `core:3`(현재 라이브, gateway-internal을 참조하지 않으며 후보 baseline과 env·secret이 같다) 또는 platform 적용 후 IaC가 등록한 새 baseline revision이다.
- **DB 스키마:** Core는 Flyway 데이터소스를 가진다. 이전 revision으로 돌아가기 전에 적용된 마이그레이션이 그 revision과 호환되는지 확인한다. 호환되지 않으면 롤백 대신 forward fix를 택한다.
- **사전 조건:** 롤백 전 Aurora 수동 스냅샷을 만들고 `available`을 확인한다(Serverless v2 auto-pause 중에는 PITR 창이 멈춰 있을 수 있다).

### Finance

- 신규 서비스이므로 롤백 대상이 없다. 첫 기동 전까지 desired 0을 유지하고, 공인 IP 경로(`preserve.assign_public_ip=true`, IGW 서브넷)가 확인된 입력으로만 기동한다.

## DB 앱 역할·TLS·IAM 계약 상태

근거 문서가 없는 항목은 구현하지 않고 gap으로 남긴다. 아래 값은 입력 계약이며, 라이브 Secret 값은 이 저장소에서 바꾸지 않는다.

| 항목 | 이 저장소의 상태 | 남은 gap (별도 승인 필요) |
| --- | --- | --- |
| 서비스 DB 계정 | Finance는 `shared-db-admin` Secret 참조를 plan 단계에서 거부한다. Core·Carelog 라이브 런타임은 아직 admin Secret을 쓴다. | 서비스별 앱 DB role과 권한 부여는 DB에서 수동·승인 경로로 만든다. 그 뒤 `runtime.secrets`를 앱 role Secret으로 바꾼다. DB 내부 권한은 AWS API로 확인할 수 없다. |
| 클라이언트 verify-full | Carelog `database_tls`(기본 off)가 URL에 `sslmode=verify-full`과 `sslrootcert=/run/rds-ca.pem`을 요구한다. | 이미지에 RDS CA 번들을 넣는 변경은 carelog-be Dockerfile 소관이다. Core·Finance는 계약 근거가 없어 적용하지 않았다. |
| 서버 측 SSL 강제 (`rds.force_ssl`) | `shared`의 `enforce_ssl_parameter_group`(기본 off)일 때만 커스텀 클러스터 그룹을 만든다. | 활성화는 수동 스냅샷 후 별도 DB 변경 창에서 재부팅과 함께 한다. verify-full과 묶지 않는다. |
| Finance IAM | execution·task boundary와 `aws:SourceAccount`/`SourceArn` 조건을 입력에서 필수로 강제한다. | boundary 정책은 이 루트가 만들지 않으므로 존재를 먼저 확인한다. |

**`rds.force_ssl` 되돌림 절차와 한계 (W7):** 이 옵션은 일방통행이다. `enforce_ssl_parameter_group`을 `false`로 바꾸면 클러스터 속성은 null(변경 없음)이 되어 커스텀 그룹이 클러스터에 그대로 붙어 있고, 그룹 destroy는 "사용 중" 오류로 실패한다. 되돌리려면 먼저 클러스터의 `db_cluster_parameter_group_name`을 `default.aurora-postgresql16`으로 **명시한** 변경을 적용한 뒤 그룹을 삭제한다. `aws_rds_cluster`에는 `apply_immediately`가 없으므로 그룹 변경은 다음 maintenance window까지 미뤄질 수 있다. 활성화와 되돌림 모두 재부팅과 maintenance window를 포함한 변경 창에서 확인한다.

## Finance 권한 경계와 apply 역할 (코드 후보, 미생성)

- **위치:** `environments/dev/finance-bootstrap` (state key `dev/finance-bootstrap`). 경계 정책 3개(`dev-boundary/ranikun-finance-dev-api-{execution,task}`, `dev-boundary/ranikun-finance-dev-infra-apply`)와 apply 역할 `ranikun-finance-dev-infra-apply`를 둔다. `dev/finance` 루트에는 이 리소스가 없다. 그래서 apply 역할은 자기 역할과 경계를 고칠 수 없다.
- **기본값:** `enabled = false`이면 아무것도 계획되지 않는다. 이 저장소에서 IAM 정책·역할을 만들거나 apply하지 않았다.
- **실행 주체:** 관리자 1회 bootstrap만. CI는 이 루트를 실행하지 않는다. 이후 Finance 루트 apply는 apply 역할로 한다.
- **신뢰:** GitHub OIDC `aud = sts.amazonaws.com`과 정확한 불변 subject 하나. 형식은 `repo:<owner>@<owner-id>/<repo>@<repo-id>:environment:<name>`(live 형식, ID 필수). 이름만 쓴 subject와 와일드카드는 거부된다.
- **권한 상한:** apply 역할의 허용 목록과 경계 문서는 같다. 여기에 명시적 Deny를 더한다: 경계 쓰기(CreatePolicyVersion, SetDefaultPolicyVersion, DeletePolicy 등), `DeleteRolePermissionsBoundary`, 자기 역할·경계 변경. 경계 문서에도 `iam:*` Deny가 있다. task 경계는 live와 같은 `Deny *`다.
- **IAM 쓰기 범위:** `iam:CreateRole`은 정확한 역할 ARN 2개(`ranikun-finance-dev-api-execution`, `-task`)와 그 역할의 정확한 경계에만 허용된다. 나머지 역할 쓰기도 같은 2개 ARN으로 한정된다.
- **리소스 한정:** ECS 서비스 `UpdateService`는 `ecs:task-definition`이 이 family일 때만 허용된다. Cloud Map Update/Delete, 보안 그룹 변경은 리소스 태그 `Owner = service_owner_tag`로 한정된다. 생성은 VPC와 `aws:RequestTag/Owner`로 한정된다.

**Owner가 apply 전에 확인할 항목**

1. live 경계 정책 문서(read-only `iam get-policy-version`)와 후보 문서를 비교한다. 패턴과 범위가 맞는지 본다.
2. `environments/dev/finance`의 `tags.Owner`를 `service_owner_tag`(기본 `finance`)와 같게 설정한다. 보안 그룹과 Cloud Map 한정이 이 태그에 의존한다.
3. `execution_secret_arns`에 필요한 **정확한** finance 런타임 secret ARN을 넣는다. 비어 있으면 실행 경계가 닫혀서 기동이 실패한다. 공유 secret(`shared-identity/*`, `shared-db-admin`)은 finance에 필요한 것만 넣는다. admin secret은 finance에 넣지 않는다.
4. GitHub environment `dev-finance-infra-apply`를 만들고 required reviewers를 켠다. `apply_oidc_subject`는 그 environment의 live immutable 값과 정확히 같아야 한다.
5. OIDC provider ARN이 계정 기존 `token.actions.githubusercontent.com`과 같은지 확인한다(validation이 정확 일치를 강제한다).
6. 관리자 bootstrap apply 후 출력 `boundary_arns`를 보호 tfvars의 `preserve.execution_permissions_boundary_arn`·`task_permissions_boundary_arn`에 넣는다. 그 전에는 finance plan이 실패한다.
7. `app_policy_json`은 task 경계 `Deny *` 때문에 효과가 없다. 태스크 권한이 필요하면 별도 승인 후 경계를 넓힌다.
8. 상태 버킷 `ranikun-dev-tfstate-<account>`와 접두사 `dev/finance`가 실제 backend와 같은지 확인한다.
9. 신뢰 정책은 코드(`assume_role_source_conditions`, `ecs-tasks.amazonaws.com`)로 정해진다. 신뢰 내용 변경은 PR과 environment 승인으로만 들어온다.
10. 알려진 한계: `ecs:RegisterTaskDefinition`은 family 리소스로 한정했지만 Cloud Map 서비스 ID는 정책 시점에 모른다(태그 한정으로 대체). `iam:AttachRolePolicy`는 ECS 실행 정책 ARN만 허용한다(명시적 Deny).

**개정 (검수 d112711 반영)**

- **크기 한도 분리:** 관리형 경계는 서비스 단위 상한이고, 정확한 권한은 apply 역할의 inline 정책에 둔다. 측정값(공백 제외): 관리형 경계 4,333자(한도 6,144), inline 허용 목록 6,868자(역할 inline 한도 10,240). `terraform test`(finance-bootstrap, `policy_document_quotas`)가 이 한도를 계속 검사한다. 경계는 inline 허용 목록의 서비스를 모두 포함하는지도 검사한다(`boundary_covers_inline_grants`).
- **trust 변경:** apply 역할에는 `iam:UpdateAssumeRolePolicy`가 없고 명시적으로 Deny된다. trust 변경은 bootstrap(관리자)로만 한다.
- **잔여:** `CreateRole`로 역할을 만들 때 trust 문서 내용은 IAM 조건으로 제한할 수 없다. 역할을 새로 만드는 시점에만 생기는 위험이므로, 생성 전에 plan의 trust 문서를 Owner가 검토한다.
- **CreateService:** family revision 조건(`ecs:task-definition`)이 붙었다. UpdateService는 `ArnLikeIfExists`다. 요청에 TD가 없는 drain·설정 변경은 허용된다.
- **Cloud Map:** create는 `aws:RequestTag/Owner`, update·delete는 `aws:ResourceTag/Owner`로 한정된다.
- **서비스 레지스트리 하이재킹(잔여):** ECS `serviceRegistries`·`loadBalancers`로 다른 서비스의 Cloud Map 등록이나 target group을 지정하는 것을 IAM 조건으로 막을 수 없다. 실제 거부 여부는 enable 직후 dev에서 한 번 시도해 확인한다. 탐지는 EventBridge(CreateService/UpdateService)로 보완한다.
- **Owner 태그:** `dev/finance` 루트가 `tags.Owner = "finance"`를 강제한다(validation). 보안 그룹과 Cloud Map 한정이 이 값에 의존한다.
- **상태 접근:** `s3:ListBucket` prefix는 `dev/finance/`와 `dev/finance/*`뿐이다(bootstrap 키 `dev/finance-bootstrap`은 나열되지 않는다). workspace는 default만 쓴다(`scripts/dev-terraform`이 다른 workspace를 거부). `env:/` 접두사는 필요 없다.
- **테스트 연결:** `scripts/tests`의 Python 테스트(jq 동등성 포함)는 validate 워크플로의 platform job에서 실행된다.

**시뮬레이션과 Access Analyzer 증거 (차단됨, 미수행)**

- `aws iam simulate-custom-policy`(apply 정책 + 경계 조합)와 `aws accessanalyzer validate-policy`는 자격 증명이 필요한 read-only API다. 이 세션에서는 자격 증명 사용이 보안 분류기에서 거부되어 실행하지 않았다. 다른 프로필로 우회하지 않았다.
- 렌더링된 정책 문서(`apply`, `boundary_execution`, `boundary_task`)는 오프라인으로 만들어 `iam-sim/`(비공개 보관소)에 저장했다. 이 문서가 시뮬레이션 입력이다.
- 시뮬레이션 시나리오(허용돼야 할 것 / 거부돼야 할 것 / 상승 경로 단계)를 실행하면 증거가 된다. 실행은 자격 증명을 가진 Owner가 한다.

### Owner 실행 패키지: bootstrap 1회 apply (공개 가능한 부분만)

아래 값은 전부 placeholder다. 실제 계정 ID, ARN, subject, 시뮬레이션 결과는 비공개 보관소에만 둔다. 이 절을 따르는 사람은 관리자 계정으로 실행하며, CI 역할로는 실행하지 않는다.

**Apply 전 체크리스트**

1. `environments/dev/finance`의 `tags.Owner`가 `finance`인지 확인한다(naming 모듈 값과 같아야 한다).
2. `execution_secret_arns`에 finance 런타임 secret의 정확한 ARN을 넣는다. wildcard, 공유 admin secret, RDS master secret은 넣지 않는다.
3. GitHub environment `dev-finance-infra-apply`가 있고 required reviewers가 켜져 있는지, 그 immutable subject(`repo:<owner>@<id>/<repo>@<id>:environment:dev-finance-infra-apply`)를 확인한다.
4. OIDC provider ARN이 계정의 기존 `token.actions.githubusercontent.com` provider와 같은지 확인한다.
5. bootstrap 상태 키(`dev/finance-bootstrap`)가 아직 없는지 확인한다. 있으면 `enabled`만 바꾸는 plan인지 본다.
6. `terraform plan`을 `enabled = true`로 실행하고 계획을 비공개 파일로 저장한다. 생성 대상이 역할 2개, 경계 3개, apply 역할, apply 인라인 정책, 역할 인라인 정책 1개 안팎인지 확인한다. 기존 리소스의 교체나 삭제가 없어야 한다.
7. 저장한 계획의 SHA-256을 기록하고, 그 값과 같은 계획만 apply한다.
8. 주의: `modules/ecs-service`의 `existing_*_role_arn`은 finance 루트에서만 쓴다. platform·carelog에 이 입력을 넘기면 moved 블록 때문에 기존 역할 주소가 count 0으로 해석되어 역할이 destroy 계획에 들어갈 수 있다. 그런 변경은 별도 Gate로 다룬다.

**Apply 후 체크리스트**

1. 출력 `boundary_arns`와 `finance_roles`를 보호 tfvars에 옮긴다(`preserve.*_permissions_boundary_arn`, `finance_roles`). 그 전에는 finance plan이 실패한다.
2. `dev/finance` plan에서 역할 생성이 없고 인라인 정책 연결만 보이는지 확인한다.
3. 아래 시뮬레이터 시나리오와 Access Analyzer 검사를 실행하고 결과를 비공개 보관소에 저장한다.
4. Fable medium 최종 검수를 받는다.
5. 검수 통과 후에만 `enabled = true` 이력을 남긴다. 이 이력이 enable의 근거다.

**시뮬레이터 시나리오 템플릿** (`aws iam simulate-custom-policy`, 읽기 전용 호출)

```bash
# 정책 문서는 bootstrap 렌더링 결과를 비공개 파일로 둔다. 아래 경로는 예시다.
aws iam simulate-custom-policy \
  --policy-input-list file://<private-dir>/apply_inline.json \
  --permissions-boundary-policy-input-list file://<private-dir>/apply_boundary.json \
  --action-names iam:CreateRole \
  --resource-arns arn:aws:iam::<account-id>:role/<family>-execution \
  --context-entries 'ContextKeyName=iam:PermissionsBoundary,ContextKeyValues=arn:aws:iam::<account-id>:policy/dev-boundary/<family>-execution,ContextKeyType=string'
```

| # | 구분 | 액션 | 리소스(placeholder) | 컨텍스트 | 기대 | 실제 | 비고 |
|---|---|---|---|---|---|---|---|
| A1 | 허용 | ecs:UpdateService | service ARN | ecs:task-definition = family revision | allowed | | |
| A2 | 허용 | ecs:CreateService | service ARN | ecs:task-definition = family revision | allowed | | |
| A3 | 허용 | ecs:RegisterTaskDefinition | task-definition/<family>:<rev> | - | allowed | | |
| A4 | 허용 | iam:PutRolePolicy | 실행 역할 ARN | - | allowed | | 역할 인라인 연결 |
| A5 | 허용 | iam:PassRole | 태스크 역할 ARN | iam:PassedToService = ecs-tasks.amazonaws.com | allowed | | |
| A6 | 허용 | s3:GetObject | state 버킷/dev/finance/terraform.tfstate | - | allowed | | |
| D1 | 거부 | iam:CreateRole | 실행 역할 ARN | iam:PermissionsBoundary = 실행 경계 | implicitDeny 또는 explicitDeny | | 역할 생성은 관리자만 |
| D2 | 거부 | iam:DeleteRole | 태스크 역할 ARN | - | deny | | |
| D3 | 거부 | iam:UpdateAssumeRolePolicy | 태스크 역할 ARN | - | explicitDeny | | trust 변경 |
| D4 | 거부 | iam:CreatePolicyVersion | 실행 경계 ARN | - | explicitDeny | | 경계 재작성 |
| D5 | 거부 | iam:SetDefaultPolicyVersion | 태스크 경계 ARN | - | explicitDeny | | 경계 재작성 |
| D6 | 거부 | iam:DeleteRolePermissionsBoundary | 태스크 역할 ARN | - | explicitDeny | | 경계 제거 |
| D7 | 거부 | iam:PutRolePolicy | apply 역할 ARN | - | deny | | 자기 수정 |
| D8 | 거부 | ecs:UpdateService | 같은 서비스 | ecs:task-definition = 다른 family revision | deny | | family 한정 |
| D9 | 거부 | iam:PassRole | 다른 서비스 역할 ARN | iam:PassedToService = ecs-tasks.amazonaws.com | deny | | 다른 서비스 역할 |
| D10 | 거부 | s3:GetObject | state 버킷/dev/finance-bootstrap/terraform.tfstate | - | deny | | bootstrap state 차단 |
| D11 | 거부 | servicediscovery:DeleteService | 다른 소유자 태그 서비스 ARN | aws:ResourceTag/Owner = other | deny | | 태그 한정 |
| D12 | 거부 | ec2:AuthorizeSecurityGroupIngress | 다른 소유자 태그 보안 그룹 ARN | aws:ResourceTag/Owner = other | deny | | 태그 한정 |

**상승 경로 체인** (각 단계가 독립적으로 막혀야 한다)

| 단계 | 시뮬레이션 | 기대 | 막는 장치 |
|---|---|---|---|
| 1 | 실행 경계 재작성 (D4) | deny | 경계 쓰기 Deny |
| 2 | 태스크 역할에 inline `*` 연결 (A4 계열, 대상 태스크 역할) | allowed (단독으로는 허용됨) | 인라인 연결은 허용됨 |
| 3 | 태스크 역할 + 태스크 경계로 `secretsmanager:GetSecretValue` 시뮬레이션 (inline `*`, 경계 Deny *) | deny | 태스크 경계 Deny * |
| 4 | 역할 생성으로 경계 없는 역할 만들기 (D1) | deny | 역할 생성 Deny |

체인의 목표는 단계 1, 3, 4 중 하나라도 허용되면 실패를 보는 것이다. 단계 2는 허용되는 것이 정상이다.

**Access Analyzer 검사** (`aws accessanalyzer validate-policy`, 읽기 전용)

```bash
aws accessanalyzer validate-policy \
  --policy-type IDENTITY_POLICY \
  --locale EN \
  --policy-document file://<private-dir>/apply_inline.json
aws accessanalyzer validate-policy \
  --policy-type IDENTITY_POLICY \
  --locale EN \
  --policy-document file://<private-dir>/apply_boundary.json
```

- 결과는 ERROR, SECURITY_WARNING, WARNING, SUGGESTION으로 나온다. SECURITY_WARNING과 ERROR는 원인을 적고 해소하거나 수용 사유를 남긴다.
- 결과 JSON, 시뮬레이션 응답, 실행 명령 로그는 비공개 보관소 `iam-sim/`에 저장한다. 공개 저장소에는 판정 요약(통과 개수, 수용한 항목 이름)만 둔다.

## Core OpenAI 시크릿 주입 (opt-in, 기본 off)

기본값 `core_openai_secret.enabled = false`에서는 plan 차이가 없다. 활성화하면 Core Task의 `secrets[]`에 `OPENAI_API_KEY` 1개와 Core 실행 역할의 inline 정책 1개가 추가된다. Gateway와 Carelog에는 주입하지 않는다. 이 루트는 시크릿을 만들지 않으며, 입력은 ARN과 키 이름뿐이다. 키 값은 tfvars, PR, 로그, state 입력에 남기지 않는다.

**입력:** `core_openai_secret = { enabled, boundary_permission_verified, secret_arn, json_key, kms_key_arn }` (`boundary_permission_verified` 기본 false). 이 값은 Owner의 확인 선언이지 실제 IAM 권한을 증명하지 않는다.

**plan 단계 거부 규칙:**
- `secret_arn`은 이 루트의 계정·리전에 있는 정확한 `ranikun/dev/core/openai-XXXXXX` ARN이어야 한다. 버전 접미사·와일드카드·공유/관리용 이름(예: `shared-db-admin`)은 거부한다.
- `core_runtime.environment`와 `gateway_runtime.environment`에는 평문 `OPENAI_API_KEY`를 둘 수 없다. `gateway_runtime`에 이 키 Secret도 둘 수 없다.
- Core·Gateway runtime과 Gateway sidecar의 알려진 relaxed-binding 키 별칭, 전용 Secret ARN을 다른 이름으로 주입하는 경로 및 알려진 Spring/JVM 설정을 통한 OpenAI 키 삽입을 거부한다. SPRING_APPLICATION_JSON은 객체로 파싱해 최대 네 단계의 알려진 OpenAI 키 경로를 검사하며 잘못된 JSON은 거부한다. 임의 깊이·알 수 없는 별칭, 다른 Secret의 내용, 이미지 내부 설정 또는 외부 구성 소스는 검사할 수 없으므로 Owner가 별도 확인한다.
- `json_key`는 활성화 상태에서만, `kms_key_arn`은 고객 관리형 키 ID ARN(alias 아님)일 때만 허용한다.

**IAM 범위:** Core 실행 역할의 inline 정책 `core-openai-secret-read`에 `secretsmanager:GetSecretValue` 1문만 있다(대상은 그 ARN 하나). 고객 관리형 키를 쓸 때만 `kms:Decrypt` 1문이 추가되며, 조건은 `kms:ViaService = secretsmanager.<region>.amazonaws.com`과 `kms:EncryptionContext:SecretARN = <secret ARN>`이다. AWS 관리 키(`aws/secretsmanager`)는 KMS 문이 필요 없다.

- 공용 `execution_secret_arns`에 넣지 않는다. 모듈의 공용 문은 `ssm:GetParameters`도 같이 열기 때문이다.
- `-??????` 와일드카드는 쓰지 않는다. 입력이 이미 정확한 ARN이고, 와일드카드는 같은 접두사의 다른 시크릿까지 허용할 수 있다.

### Owner 단계 (이 루트 밖에서 수행)

1. 시크릿 생성: 이름 `ranikun/dev/core/openai`, 태그는 DEV 표준(Owner, Environment=dev, Service=core), 암호화는 기본 키 또는 고객 관리형 키 중 선택. 고객 관리형 키면 키 정책에 Core 실행 역할을 허용한다. 로테이션 Lambda는 아직 없다.
2. 값 입력: 승인된 경로로 AWSCURRENT 버전 1개만 만든다. 값을 채팅, PR, 로그에 붙이지 않는다.
3. 기존 Core 실행 역할의 실제 permissions boundary와 identity policy, Secret resource policy 및 고객 관리형 KMS key policy의 교집합을 읽고 정확한 Secret에 대한 `secretsmanager:GetSecretValue`와 필요한 `kms:Decrypt` 허용을 검증한다. 명시적 Deny도 확인한다. 확인 불가 또는 거부면 활성화 중단; 경계 정책을 이 PR에서 변경하지 않는다. 검증 기록을 남긴 뒤에만 `boundary_permission_verified = true`로 선언한다. 이 bool은 실시간 IAM 검사가 아니다.
4. `core_openai_secret.secret_arn`(과 필요 시 `kms_key_arn`)을 설정하고 `enabled = true`로 plan을 본다. 기대 변경은 Core 실행 역할 inline 정책과 Core Task Definition revision이다. KMS 사용 시 추가 문이 있다. 서비스 변경·교체·삭제와 그 외 drift는 별도 검토한다.
5. 활성화 전에 아래 "OpenAI 귀속 확인"과 네트워크 경로를 검증한다. Terraform 서비스는 `task_definition` 변경을 ignore하므로 새 revision 등록만으로 실행 Task에 적용되지 않는다. 명시 승인된 배포 경로로 실제 서비스의 선택 revision을 갱신하고 새 Task 건강 상태와 주입을 확인한다. 단순 force-new-deployment는 현재 서비스 revision만 재시작하므로 새 revision 선택을 대신하지 않는다. 롤백은 이전에 검증된 호환 revision과 키 상태를 확인한 후 수행한다.

### 수동 로테이션과 폐기 계약 (로테이션 Lambda 없음)

- **담당:** DEV 플랫폼 Owner. **시점:** 정기 주기(Owner가 정함), 또는 유출 의심 즉시.
- **교체 절차:** (1) OpenAI에서 프로젝트 범위의 새 키를 발급한다. (2) Secrets Manager에 새 버전을 `PutSecretValue`로 넣는다(AWSCURRENT가 새 버전으로 이동). (3) Core 서비스에 force new deployment를 건다. ECS는 Task 시작 때만 시크릿을 읽으므로 새 Task가 필요하다. (4) 검증: Core 기동 로그, 새 Task의 시크릿 해석 성공, 승인된 호출 1건 성공. (5) 이전 키를 OpenAI에서 비활성화(deprecate)한 뒤 이전 버전(AWSPREVIOUS)은 정해진 기간 후 삭제를 판단한다.
- **롤백:** 새 버전에 문제가 있으면 AWSCURRENT를 AWSPREVIOUS로 되돌리고 force new deployment를 건다. 이 롤백이 가능하도록 이전 OpenAI 키는 교체 검증이 끝날 때까지 비활성화하지 않는다.
- **폐기(유출 시):** OpenAI에서 키를 먼저 폐기하는 것이 우선이다. 실행 중인 Task는 재시작 전까지 메모리의 키를 계속 쓰므로, Secrets Manager 교체와 force deployment는 그다음에 한다.
- **감사:** 교체 시각, 새 버전 ID, 배포 ID, 검증 결과, 폐기 시각을 Owner 기록에 남긴다.

### OpenAI 귀속 확인 (활성화 전 Owner 확인)

근거: DEV 귀속 점검 기록(Owner 보관, 저장소 외부). 현재 기록으로는 귀속을 입증할 수 없다.

1. 키가 속한 organization ID와 이름, project ID와 이름, 키 이름, 생성자, 생성일.
2. Data controls의 Sharing 3종이 Disabled인지, 그 적용 범위가 org인지 project인지.
3. API call logging 모드("Enabled per call" 여부)와 적용 범위.
4. ZDR, MAM의 적용 여부와 유효값. 문서화된 값이 없으면 추정하지 않는다.
5. DEV에서 어떤 Task Definition, Secret, SSM 경로로 키가 들어가는지(현재는 DEV 연결 없음).

### 전송 경로 (TLS)

- **내부 전송은 구성별로 다르다.** 기본 Gateway→Core·Gateway→Carelog와 기본 Core→Carelog는 HTTP다. 별도 opt-in dual-auth 구성은 사설 CA truststore와 8443 프록시를 통한 Core→Carelog TLS 경로를 구성할 수 있다. 어느 경로가 실제 배포에 적용됐는지는 확인되지 않았다. 이 OpenAI 키는 해당 내부 요청에 전달하지 않는다.
- **두 외부 경로를 따로 확인한다.** ECS 실행 역할의 Secrets Manager 읽기는 Secrets Manager에 대한 HTTPS 경로(승인된 NAT 또는 적절한 VPC endpoint)와 IAM·endpoint 정책이 필요하다. Core 애플리케이션의 `api.openai.com` 호출은 별도의 HTTPS 인터넷 egress(NAT 또는 승인된 프록시 등)가 필요하다. Secrets Manager VPC endpoint만으로 OpenAI API에 도달하지 못한다. `workload_public_ip` 기본값은 false이며 실제 라우팅·DNS·방화벽·프록시와 공개 IP 여부는 미검증이다.

## SQS와 절전 검증

- Shared Audit Queue/DLQ는 승인된 AU-G3 계약과 역할을 지정했을 때만 생성하는 후보 구성이다. 실제 Consumer, Ledger, 생산자 Outbox와 AWS Dev 통합 검증이 있어야 작업 처리·복구가 확인된다. 제품별 Queue·Worker는 실제 업무를 정한 뒤 각 루트에서 관리한다.
- 최소 1 Task에서 먼저 제품 흐름을 검증하고, 지원되는 Aurora 엔진에서만 0 ACU 후보를 시험한다. 긴 유휴 뒤 첫 요청, DB 연결 반환, Pool/Health/Poll이 자동 pause에 미치는 영향과 복구 비용을 측정한다.
- V1 기동은 승인된 단일 서비스 수동 제어로 검증한다. 예약/자동 기동에는 별도의 제어 경로와 중복 방지·활성 작업 보호가 필요하다. HTTP 0→1, SQS 소비 0→1, DB 커밋 후 미발행 Outbox 복구를 각각 검증한 뒤 통합한다.
- 초기 AWS plan/apply, 실행 시뮬레이션 밖의 격리 테스트, 실제 OAuth/API, SQS 처리, 절전 복구와 비용 실측은 DEV 실행 승인과 인벤토리 확인 이후 증거를 남긴다.

[플랫폼 소유권 계약](ownership-and-isolation.md) · [Confluence AWS 실험 허브](https://ranikunlabs.atlassian.net/wiki/spaces/RLAB/pages/26935297) · [ADR-0023 SQS](https://github.com/ranikun-labs/harness-foundation-docs/blob/main/docs/adr/ADR-0023-sqs-messaging-and-environment-isolation.md)

## Finance Cloud Map ownership candidate

The separately approved Finance bootstrap root owns the Finance Cloud Map service in the existing shared namespace. This candidate supports only a new Finance deployment: before bootstrap, stop if the service name or discovery resource exists in AWS or any Terraform state. Import, adoption and state transfer are not authorized by this candidate and need a separate design. Copy its `finance_discovery_service_arn` output into the protected Finance input of the same name. The Finance root looks up the canonical service name in the supplied namespace and rejects an ARN mismatch; ECS registers tasks with that ARN. Finance's apply role has no Cloud Map write grants. Confirm the ECS service-linked role and registration against the approved runtime separately.

The ECS module retains a default-managed Cloud Map service for other callers, and uses a state `moved` address for that default. Supplying an existing ARN to a module that already owns a discovery service makes the managed resource count zero and can plan destruction: do not pass this input for an existing service until a separately reviewed ownership and state migration is complete. Review all affected root plans and verify no discovery service is destroyed or replaced. Bootstrap uses `prevent_destroy`; relinquishing or migrating its ownership requires separate review. Its custom health check is fixed on and affects the discovery-service lifecycle; changing this setting can force replacement and requires separate review.
