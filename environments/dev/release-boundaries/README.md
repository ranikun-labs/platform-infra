# DEV release permission boundaries (administrator local apply only)

## 무엇을 관리하나

DEV 릴리즈 역할(publish, deploy)의 권한 상한(permissions boundary) 정책 8개와, carelog migrate 실행 역할(`dev-carelog-migrate-execution`)의 상한 정책 1개(RPL-387, 신규 생성), Core task 상한(`dev-platform-core-task`, U-10), Lambda 상한(`dev-platform-lambda`, U-10)을 Terraform으로 관리한다. 대상은 `/dev-boundary/` 경로의 정책이다.

| 서비스 | publish | deploy |
| --- | --- | --- |
| carelog (`ranikun-carelog-dev-api`) | `ranikun-carelog-dev-api-github-publish` | `ranikun-carelog-dev-api-github-deploy` |
| finance (`ranikun-finance-dev-api`) | `ranikun-finance-dev-api-github-publish` | `ranikun-finance-dev-api-github-deploy` |
| core (`ranikun-platform-dev-core`) | `ranikun-platform-dev-core-github-publish` | `ranikun-platform-dev-core-github-deploy` |
| gateway (`ranikun-platform-dev-gateway`) | `ranikun-platform-dev-gateway-github-publish` | `ranikun-platform-dev-gateway-github-deploy` |
| carelog migrate 실행 역할 (`dev-carelog-migrate-execution`, RPL-387) | 해당 없음 (신규) | `dev-carelog-migrate-execution` (실행 역할 상한) |

- 이 정책들은 이전에 IaC 밖에서 수동으로 만들어졌다. 그래서 문서 변경이 git 리뷰를 거치지 않았고 drift가 보이지 않았다.
- 이 root는 import 블록으로 기존 정책 8개를 가져온다(새로 만들지 않는다). U-10 상한 정책 2개(아래 절)는 새로 만든다.
- `prevent_destroy = true`다. 정책을 지우면 그 경계를 쓰는 릴리즈 역할이 깨진다.

## U-10 Lambda 권한 경계 (신규 생성)

`dev-platform-lambda` 정책(`/dev-boundary/`)은 U-10 Lambda 실행 역할 4종(`environments/dev/platform`의 `u10_lambda_roles_enabled`)의 상한이다. 새로 만들며 import하지 않는다.

- DynamoDB: `dev-platform-*` 테이블 4개와 그 인덱스에 대한 item 액션 6개(GetItem, PutItem, UpdateItem, DeleteItem, ConditionCheckItem, Query).
- CloudWatch Logs: `/aws/lambda/dev-platform-*:*`에 대한 CreateLogStream, PutLogEvents만. CreateLogGroup은 없다(로그 그룹은 platform root가 만든다).
- SSM·KMS (RPL-448): 정의에는 있으므로 적용해야 실제로 허용된다. `parameter/dev/platform/oauth/*`의 `ssm:GetParameter`(`LambdaOauthSsmParamRead`. `GetParameters`, `GetParametersByPath`와 다른 경로는 이 상한에 없다. 실제 허용은 OAuth 역할 정책(`environments/dev/platform/lambda-dynamodb-iam.tf`)이 `provider-jwk`, `cookie-keys` 두 개로 더 좁힌다)와 `key/*`의 `kms:Decrypt`(`LambdaOauthSsmKmsDecrypt`, `kms:ViaService = ssm.<region>.amazonaws.com` 조건 필수)가 여기에 있다. SecureString은 AWS 관리형 키 `alias/aws/ssm`을 쓴다.
- 기존 경계 정책의 변경이다: 적용(apply)은 관리자 로컬이며 Owner 승인이 필요하다(plan: 정책 1개 in-place update).

## Beta 권한 경계 (#73, 신규 생성)

`dev-platform-beta-lambda`(`/dev-boundary/`)는 DevAI 베타 Lambda 역할 4종만의 상한이다. 공유 `dev-platform-lambda`는 바꾸지 않는다(U-10 역할이 쓰므로 베타 권한을 넣으면 안 된다).
- 베타 테이블 `dev-platform-devai-beta`: GetItem, PutItem, UpdateItem, Scan, DeleteItem만(테이블 ARN만, 인덱스 없음). Scan·DeleteItem 상한은 베타 역할 4종이 공유한다. apply·invite_accept·signup_link 역할 정책이 Scan·DeleteItem을 명시적으로 Deny하므로, 역할 정책과 합쳐질 때 실효 권한은 운영자(operator)만 갖는다(역할 정책 ∩ 경계).
- SES: SendEmail, SendRawEmail만. 식별자 `notify.ranikunlabs.com`과 구성 세트 `dev-platform-beta-invite`에 한정하고 `ses:FromAddress = invite@notify.ranikunlabs.com`을 건다.
- CloudWatch Logs: `/aws/lambda/dev-platform-devai-beta-*:*`에 대한 CreateLogStream, PutLogEvents만.
- 출력 `beta_lambda_boundary_arn`을 platform root의 `beta_permissions_boundary_arn`에 넣는다. 관리자 로컬 apply 전용이며 Owner 승인 게이트다. CI는 이 root를 apply하지 않는다.
- 적용 시 1 추가(`aws_iam_policy.beta_lambda`)이며, 기존 정책 변경은 0이다.
- 출력 `lambda_boundary_arn`을 platform root의 `lambda_permissions_boundary_arn`에 넣는다. 이 root를 apply한 뒤 별도 단계로 한다.
- 실제 권한은 역할 inline 정책과 상한의 교집합이다. 상한은 허용 범위만 정하고, 역할별 세부 제한(예: Grant# 행 삭제 금지)은 inline 정책이 맡는다.

## Identity Lambda 권한 경계 (RPL-550, 신규 생성)

`dev-platform-identity-lambda`(`/dev-boundary/`)는 Identity Lambda 실행 역할(`environments/dev/identity-lambda`)의 상한이다. 역할 정책이 기준이고, 이 상한은 그보다 넓지 않게 맞춘다. 역할은 바꾸지 않는다. 연결(`permissions_boundary_arn`)은 별도 단계다.

| 범위 | 허용 액션 | 리소스 |
| --- | --- | --- |
| CloudWatch Logs | `logs:CreateLogStream`, `logs:PutLogEvents` | `/aws/lambda/ranikun-platform-dev-identity:*` |
| DynamoDB | `GetItem`, `PutItem`, `UpdateItem`, `ConditionCheckItem` | `dev-platform-account-status`, `dev-platform-identity-handoff` 테이블 ARN, 그리고 (설정 시) identity 테이블 ARN 하나 |
| Secrets Manager | `secretsmanager:GetSecretValue` | `ranikun/dev/identity/*` |
| SES | `ses:SendEmail` | 식별자 `notify.ranikunlabs.com`, 구성 세트 `dev-platform-beta-invite`(ses-notify.tf의 식별자 기본값). 조건 `ses:FromAddress = verify@notify.ranikunlabs.com` |

- identity 테이블 이름은 Owner가 확인할 값이라 기본값이 없다. 변수 `identity_lambda_identity_table_name`(기본 `null`)으로 넣는다.
  - `null`이면 identity 테이블 ARN이 상한에 없다(fail closed). 이 경우 역할이 identity 테이블을 쓰려 해도 상한에서 막힌다.
  - 값이 있으면 그 테이블 ARN 하나만 추가된다. 인덱스·와일드카드는 없다.
  - 형식 검사는 identity-lambda의 `identity_table_name`과 같다(3~255자, 영문·숫자·`_ . -`).
- SES 구성 세트 기본값 확인: `environments/dev/platform/ses-notify.tf`의 `aws_sesv2_email_identity.notify`는 `aws_sesv2_configuration_set.notify`(이름 `${platform_table_env}-platform-beta-invite`, `platform_table_env = "dev"`)를 기본 구성 세트로 쓴다. 그래서 ARN은 `configuration-set/dev-platform-beta-invite`다. 이 ARN은 root에 고정돼 있다. 구성 세트 이름을 바꾸면 이 경계와 `ses-notify.tf`를 같이 고친다.
- 알려진 차이: 상한의 handoff 테이블 권한(GetItem, UpdateItem, ConditionCheckItem 포함)은 역할 정책(PutItem만)보다 넓다. 실효 권한은 교집합이라 역할 정책 밖의 액션은 여전히 막힌다. 역할 정책을 줄이지 않고 상한만 맞춘 것이다.
- `prevent_destroy = true`다. 출력 `identity_lambda_boundary_arn`을 identity root의 `permissions_boundary_arn`에 넣는 단계는 관리자 apply 뒤 별도 Owner 게이트다.
- 적용 시 1 추가(`aws_iam_policy.identity_lambda`), 기존 정책 변경 0이다. 관리자 로컬 apply 전용이며 CI는 적용하지 않는다.

## Document Hub 권한 경계 (RPL-633, 기본 꺼짐)

`dev-platform-document-hub`(`/dev-boundary/`)는 문서 허브 Lambda 실행 역할(`environments/dev/document-hub`) 하나만의 상한이다. 공유 `dev-platform-lambda`는 바꾸지 않는다.

- `document_hub_boundary_enabled = false`(기본)면 아무것도 만들지 않는다. 켜면 1 추가, 기존 정책 변경 0이다. 만든 뒤 끄면 `prevent_destroy`로 plan이 실패한다.
- 범위: `dev-platform-document-hub` 테이블의 item 액션 7개, 자기 로그 그룹 쓰기, Identity 함수의 `document-hub` 별칭 하나에 대한 `lambda:InvokeFunction`.
- 출력 `document_hub_boundary_arn`을 document-hub root의 `permissions_boundary_arn`에 넣는 단계는 관리자 apply 뒤 별도 Owner 게이트다.

## 문서 허브 호출·탈퇴 삭제 상한 켜는 순서와 되돌리기 (RPL-633, 기본 꺼짐)

두 상한은 `document-hub-roles.tf`에 있고 각각 스위치가 있다. 둘 다 기본 `false`다. 켜기는 관리자 로컬 apply와 Owner 게이트가 필요하다. CI는 이 root를 적용하지 않는다.

| 상한 | 스위치 | 만드는 정책 | 연결 대상 |
|---|---|---|---|
| MCP 실행 역할 (`dev-platform-mcp-resource`) | `document_hub_mcp_boundary_enabled` | 공통 상한의 문장 4개 그대로 + 허브 `mcp` 별칭 호출 1개 | platform root `mcp_resource_permissions_boundary_arn` |
| 탈퇴 삭제 역할 (`dev-platform-document-hub-erasure`) | `document_hub_erasure_boundary_enabled` | 허브 테이블 하나의 항목 작업, `dynamodb:ReturnValues` 없음 또는 NONE만 허용 | platform root `document_hub_erasure_permissions_boundary_arn` |

### 탈퇴 삭제 역할 순서

1. 관리자가 이 root를 로컬에서 apply해 탈퇴 삭제 상한을 만든다(스위치 `document_hub_erasure_boundary_enabled`). 기존 정책은 바뀌지 않는다.
2. 출력 ARN을 platform root의 `document_hub_erasure_permissions_boundary_arn`에 넣고 `document_hub_erasure_role_enabled`를 켠다(역할 생성과 상한 연결).
3. 역할이 실제 계정에 쓰기 전에, 고친 삭제 도구(platform-services PR 194, 병합 후)로 DEV 시험 계정 삭제 1건이 통과하는지 확인한다. 이 확인은 DEV 단계이며 AWS 사실이 아니다.

### 문서 허브 호출 순서 (별도)

1. 관리자가 상한을 만든다(`document_hub_mcp_boundary_enabled`).
2. 출력 ARN을 `mcp_resource_permissions_boundary_arn`에 넣는다. 이때 호출 스위치는 켜지 않는다.
3. 마지막으로 `mcp_document_hub_invoke_enabled`를 켠다. 호출 스위치를 켜면 전용 상한 주소를 계정 번호로 만든다. 상한이 AWS에 없어도 계획은 성공하고 적용이 실패한다. 켜기 전에 상한이 있는지 직접 확인한다.

### 되돌리기

- MCP 호출: 호출 스위치를 `false`로 되돌리고 `mcp_resource_permissions_boundary_arn`을 `null`로 되돌린다. mcp_resource 역할은 다시 공통 상한을 쓴다.
- 탈퇴 삭제 역할: `document_hub_erasure_role_enabled`를 `false`로 끈다.
- 상한 정책과 그 스위치는 그대로 둔다. 끄면 `prevent_destroy`로 계획이 실패하므로 정책을 지우지 않는다.

## Dev AI 운영자 권한 경계 (RPL-537)

`dev-platform-devai-grant-operator`(`/dev-boundary/`)는 운영자 CLI 역할만의 상한이다. 명령별 권한 표와 전체 적용 순서는 `environments/dev/platform/README.md`에 있다.

- 적용 순서: ① 이 root(`identity_lambda_identity_table_name` 입력 포함) → ② identity-lambda → ③ platform.
- 이 root의 plan에는 정책 변경과 별도로 출력 추가 1건(`devai_grant_operator_boundary_policy_json`)이 나온다. 리소스 변경이 아니다.

## 적용 방법 (관리자 로컬 전용)

관리자 계정, 이 root 디렉터리에서 실행한다. plan 파일은 레포 밖 scratch 경로에 둔다.

1. 초기화 (S3 backend key `dev/release-boundaries/terraform.tfstate`):
   `terraform init -input=false -backend-config='bucket=ranikun-dev-tfstate-<account-id>' -backend-config='region=ap-northeast-2'`
2. 검토 계획 생성. 기대값: import 0(8개는 이미 state에 있음), add 1(`aws_iam_policy.beta_lambda`, Beta 전용 경계), change 0, destroy 0.
   `terraform plan -input=false -var aws_account_id=<account-id> -var db_cluster_identifier=dev-shared -out=<file>`
   `db_cluster_identifier`는 기본값이 없어 빠지면 plan이 실패한다.
3. Owner 승인 후에만 적용한다. import는 apply 때 실행된다.
   `terraform apply <file>`
4. 적용 후 `terraform plan`을 다시 실행해 `No changes`인지 확인한다. 아니면 중단하고 보고한다.

CI에서는 plan, apply를 하지 않는다. `terraform-validate.yml`은 fmt, validate, 계약 테스트만 한다(AWS 자격 없음).

## CI에서 적용하지 않는 이유

- 이 정책은 릴리즈 역할(publish, deploy)의 상한이지 CI 역할의 상한이 아니다. CI 역할(`ranikun-dev-terraform-ci`)은 `AdministratorAccess`(`environments/dev/github-terraform-apply`)라서 이 정책의 제한을 받지 않는다.
- 실제 위험: 이 root를 CI가 머지 시점에 apply하면, AdministratorAccess인 CI가 릴리즈 역할의 상한을 자동으로 넓힐 수 있다. 그래서 이 root는 관리자 로컬 apply 전용이다.
- CI 역할의 상한(RPL-404, `environments/dev/github-terraform-apply`)은 `/dev-boundary/` 정책 쓰기(Create, CreateVersion, Delete, DeleteVersion, SetDefault, Tag, Untag)를 Deny한다. 이 Deny는 머지된 코드가 CI 역할로 이 정책을 고치는 실수를 막는 장치일 뿐이다. 악의적이거나 침해된 머지는 막지 못한다(우회로는 그 README의 "IAM write cap" 참조).
- 따라서 이 보호는 여전히 주로 워크플로 범위(dev-plan, dev-infra-apply는 이 root를 대상으로 하지 않음)에 의존한다. 이 root를 CI 대상에 넣으면 그 보호가 사라진다. 상한 PR이 적용되기 전에는 `/dev-boundary/`를 막는 IAM Deny가 없다.
- `dev-terraform-apply.yml`은 `shared|platform` 외의 root를 거부한다(`Unsupported root`).

## 변경 시 규칙

- 기존 8개 정책 문서는 live와 의미상 같아야 한다. 7개 no-op이 기준이다. 문서를 바꾸면 plan에서 그 정책이 update로 나와야 하고, 의도하지 않은 update는 승인 전 중단 사유다.
- 릴리즈 역할에 새 액션을 허용하려면 이 root의 `deploy` 또는 `publish` 문서를 고친다. `modules/dev-release`의 역할 inline 정책이 요구하는 액션과 맞춘다.
- 추가 권한은 이 root의 서비스 항목에 PR로 추가하고, 관리자가 apply한다.
- 릴리즈 역할 자체(신뢰 정책, 경계 연결)는 `environments/dev/release/<owner>`가 관리한다. 이 root는 정책 본문만 관리한다.

## Carelog deploy 변경 (v1 → v2)

v1에 없고 finance deploy v2에 있는 문장 3개를 추가했다.

| 액션 | 리소스 | 조건 | 이유 |
| --- | --- | --- | --- |
| `ecs:ListTaskDefinitions` | `*` | 없음 | 리소스 수준 권한을 지원하지 않는다. 워크플로가 family로 거른다. |
| `ecs:ListTagsForResource` | carelog task-definition family | 없음 | 리비전 태그를 읽어 Terraform 기준선을 찾는다. |
| `ecs:TagResource` | carelog task-definition family | `ecs:CreateAction=RegisterTaskDefinition`, `aws:RequestTag/ranikun:td-source=release` | 릴리즈 출처 태그만 허용한다. Terraform 기준선 태그는 찍지 못한다. |

## 검증 상태

- 계약 테스트(mock provider): `terraform test`로 경로, 이름, 입력 검증과 carelog deploy 정책 문장(TagResource 조건·대상, ListTaskDefinitions 외 `*` 금지)을 확인한다. AWS 호출이 없다.
- 실제 plan 결과는 PR 본문에 숫자와 주소만 적는다. plan 원문과 state는 커밋하거나 붙이지 않는다.

## 적용 이력

- 2026-12-08 관리자 로컬 apply: 8 imported, 1 changed(carelog deploy v2 기본), 0 destroyed.
- 적용 후 재plan: No changes.

## Migrate 실행 역할 경계 (RPL-387)

`dev-carelog-migrate-execution` 정책은 `environments/dev/release/carelog/migrate.tf`의 `migrate_execution` 역할(Flyway 원샷 ECS 태스크 실행 역할)의 상한이다. 역할 inline 정책의 액션 7개를 상한으로 허용한다. 실제 권한은 상한과 inline 정책의 교집합이다.

| 액션 | 리소스 | 근거 (migrate.tf) |
| --- | --- | --- |
| `ecr:GetAuthorizationToken` | `*` | 리소스 수준 권한을 지원하지 않는다. |
| `ecr:BatchCheckLayerAvailability`, `ecr:BatchGetImage`, `ecr:GetDownloadUrlForLayer` | carelog ECR repo (`ranikun/carelog/api`) | 커밋별 리비전 이미지를 ECR에서 받는다. 기준 이미지(`flyway/flyway`, Docker Hub)는 ECR을 쓰지 않는다. |
| `logs:CreateLogStream`, `logs:PutLogEvents` | `/ecs/dev-carelog-migrate:*` | 마이그레이션 로그 그룹 하나. |
| `secretsmanager:GetSecretValue` | `ranikun/dev/carelog/migrate-db-??????` | 전용 migrate DB 시크릿. 이름 끝 6자리 접미사를 `?`로 고정해 더 긴 이름을 막는다. inline 정책은 정확한 ARN 하나만 허용한다. |

- `*`는 `ecr:GetAuthorizationToken` 한 문장에만 있다. 계약 테스트 `migrate_execution_boundary_contract`가 액션 집합, 리소스 집합, `*` 예외를 고정한다.
- 이 root는 역할을 바꾸지 않는다. 역할의 `permissions_boundary`는 `environments/dev/release/carelog`의 tfvars(`migrate.execution_permissions_boundary_arn`)로 연결되며, 별도 apply 단계다.
- carelog 서비스 실행 경계(`ranikun-carelog-dev-api-execution`)는 이 레포에 IaC가 없다. 이 경계는 다루지 않는다.

### 적용 순서 (관리자)

1. 이 root에서 plan·apply(위 적용 방법 2~4단계). 출력 `migrate_execution_boundary_arn`을 확인한다.
2. `environments/dev/release/carelog`의 reviewed tfvars에 `migrate.execution_permissions_boundary_arn`을 그 ARN으로 바꾸고 해당 root를 plan한다. 변경은 실행 역할의 상한 연결 1건만 나와야 한다.
3. 두 단계 모두 Owner 승인 후에만 실행한다.

## 제품 Lambda 실행 역할 상한 (RPL-647)

`lambda-exec-boundary.tf`는 finance·carelog 실행 역할의 상한(`/dev-boundary/ranikun-<제품>-dev-execution`)을 만든다. 기본값은 빈 목록이고 자원은 0개다.

- **적용 순서.** (1) AWS에 `ranikun-<제품>-dev-execution` 이름이 이미 있는지 확인한다. 있으면 적용하지 않고 멈춘다. (2) 이 루트를 관리자 로컬 적용으로 적용한다. (3) 그 뒤에 제품 Lambda 루트를 적용한다(역할이 경계를 먼저 필요로 한다).
- **같은 이름 사전 확인.** 이름이 이미 있으면 `for_each`가 충돌한다. 기존 정책을 가져오기(import)하거나 제품을 목록에서 뺀 별도 PR로 처리한다. 추측으로 덮어쓰지 않는다.
- **목록 추가.** 새 제품은 `lambda_exec_boundaries`의 허용 목록 한 줄을 더하는 별도 PR로 추가한다. 함수 이름은 `ranikun-<제품>-dev-lambda`로 계산된다.
- **되돌리기.** 제품 함수를 되돌려도 상한은 남긴다. 상한 삭제는 해당 역할을 먼저 제거한 뒤 별도 Owner 승인으로만 한다(`prevent_destroy`가 막는다).
- **만든 뒤 파일 되돌리기 금지.** 상한을 만든 뒤 파일을 지우거나 PR을 통째로 되돌리지 않는다(`prevent_destroy`도 함께 사라져 계획에 삭제가 나온다). 제품만 빼면 계획이 실패하고, 문장을 고치면 기존 상한이 변경된다. 바꾸려면 새 PR과 Owner 확인을 거친다.
- **지원 범위.** 이 상한은 아직 VPC를 쓰지 않는 `db_type = none` 함수만 지원한다. PostgreSQL(VPC 필수)과 DynamoDB 함수는 권한이 없어 생성 또는 실행에서 실패할 것으로 본다(실제 AWS 확인은 하지 않음). 계획은 통과하므로 계획 성공을 근거로 삼지 않는다. 상한에 권한을 추가하는 PR을 먼저 병합하고 적용한다.
- **범위.** DynamoDB와 VPC는 이번 버전에 없다. 각각 모듈 권한 보강 뒤, 별도 검수 PR로 추가한다.
