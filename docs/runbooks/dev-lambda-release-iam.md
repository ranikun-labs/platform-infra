# DEV Lambda 릴리스 보관소, 권한 상한, 배포 역할 (RPL-647)

Dev AI Lambda(로그인 identity, OAuth, MCP, 문서 허브)를 자동 배포하려면 ZIP을 올릴 S3 보관소, 제품마다 권한 상한(boundary), 배포 역할이 필요하다. 이 실행서는 세 가지를 만드는 두 루트의 적용 절차다.

- `environments/dev/release-boundaries`: 제품별 상한 `/dev-boundary/dev-lambda-release-<제품>`(기존 상한과 같은 신뢰 루트에 둔다)
- `environments/dev/release-iam`: 보관소와 제품별 배포 역할 `dev-lambda-release-<제품>`
- 두 루트의 정책 문서는 `modules/dev-lambda-release-policy` 하나에서 만든다. 상한과 역할이 어긋날 수 없다.

- 기본은 꺼짐이다. 이 변경을 병합해도 AWS 자원은 0개다.
- 이 변경은 AWS를 호출하지 않았다. plan·apply는 하지 않았다. 아래 "예상 수"는 시험 기준이며 실제 plan 결과가 아니다.
- CI의 plan·apply 대상이 아니다. 관리자가 로컬에서 적용한다(`release-boundaries`와 같은 방식). CI 검증 목록에는 `release-iam`이 추가됐다.
- 근거: 배포 스크립트 `scripts/dev-lambda-release/{lib,release,rollback}.sh`(dev 병합본)가 부르는 AWS 동작 목록. 시험 `environments/dev/release-iam/tests/release_iam.tftest.hcl`의 `script_contract_*`가 스크립트와 역할을 대조한다.

## 1. 적용 순서 (상한 먼저)

1. 상한: `environments/dev/release-boundaries`에서 `lambda_release_boundaries_enabled`에 제품을 넣고, `release_route_targets`와 `release_ssm_parameter_arns`는 역할 루트와 같은 값으로 넣는다. 관리자 로컬 apply.
2. 보관소: `environments/dev/release-iam`에서 `artifact_bucket_enabled = true`, `release_roles_enabled = []`. plan이 보관소 6개 추가만 보이는지 확인하고 적용한다.
3. 문서 허브 첫 ZIP을 올린다(4절). 함수가 생성되기 전에 올려야 한다.
4. 문서 허브 함수 루트(`environments/dev/document-hub`)에 버킷 이름과 키를 넘겨 함수를 만든다. 그 루트의 기존 절차다.
5. 역할: `github_ids`에 그 제품의 ID를 채우고(저장소 ID를 확인한 뒤(8절)), `release_roles_enabled`에 제품을 한 번에 하나씩 추가한다. 추천 순서는 document-hub → identity. devai-oauth와 devai-mcp는 5절의 조건이 충족되기 전에는 켜지 않는다. 각 역할은 같은 이름의 상한이 이미 있어야 한다(상한 없이 apply하면 IAM이 실패한다).
6. `terraform output release_role_arns`로 ARN을 확인하고 그 제품 호출 저장소에 변수를 넣는다(8절).

## 2. 예상 자원 수 (시험 기준, plan 아님)

| 켜는 것 | 상한(boundaries) | 보관소(iam) | 역할(iam) | 합계 |
|---|---|---|---|---|
| 보관소만 | 0 | 6 | 0 | 6 |
| identity 하나(상한 + 역할) | 1 | 6 | 2 (역할, 인라인 정책) | 9 (보관소 포함) |
| 제품 4개 전부 | 4 | 6 | 8 | 18 |

- 상한 1개 = `aws_iam_policy` 1개. 역할 1개 = `aws_iam_role` + `aws_iam_role_policy`.
- 삭제와 변경은 0이어야 한다. plan에서 0이 아니면 멈춘다.

## 3. 적용 전 채울 값 (사람이 정한다)

| 값 | 루트 | 내용 | 확인 |
|---|---|---|---|
| `aws_account_id` | 둘 다 | DEV 계정 12자리 | 코드에 쓰지 않는다. 실행할 때만 넘긴다 |
| `aws_region` | 둘 다 | DEV 리전 | Lambda와 같은 리전 |
| `github_ids` | iam | 제품별 호출 저장소의 숫자 `owner_id`와 `repo_id` | 비면 그 제품 역할을 켤 수 없다. 8절의 진단으로 확인한다. platform-services의 owner·repo ID는 2026-12-29에 GitHub API 값과 대조했다. 실제 토큰 값은 아직 확인하지 않았다(NOT_RUN) |
| `job_workflow_ref` | iam | `ranikun-labs/platform-infra/.github/workflows/dev-lambda-release.yml@<승인된 40자리 SHA>` | 비우면 역할을 켤 수 없다. 와일드카드·브랜치는 거절된다 |
| `route_targets` / `release_route_targets` | 둘 다, 같은 값 | identity, devai-oauth, devai-mcp별 API ID(`api_id`)와 정확한 integration ID 목록 | 비우면 그 제품 역할을 켤 수 없다. 와일드카드·경로는 거절된다. 라우트가 바뀌면 목록도 바꾼다 |
| `ssm_parameter_arns` / `release_ssm_parameter_arns` | 둘 다, 같은 값 | DB 적용 SHA를 읽을 때만, 정확한 파라미터 ARN 하나 | 기본은 비움(7절 SSM 항목) |

## 4. 첫 ZIP 올리는 방법 (문서 허브)

첫 ZIP은 함수가 없어서 배포 도구로 올릴 수 없다. 추천은 **A**다.

- A (추천): 승인된 운영자가 기존 DEV 운영 권한으로 1회 올린다. 새 역할을 만들지 않는다.
  - 키는 배포 스크립트 규칙과 같게 `dev-lambda/document-hub/<테스트 커밋 SHA>/<package_sha256>.zip`으로 한다.
  - 올리기 전에 빌드 출력의 `package_sha256`과 로컬 ZIP의 SHA-256이 같은지 확인한다.
  - 올린 뒤 버전 ID를 기록하고 다시 내려받아 해시를 확인한다.
  - 문서 허브 루트의 `lambda_s3_key`에 이 키를, `lambda_source_code_hash`에는 같은 SHA-256을 base64로 바꾼 값을 넣는다.
  - 운영자가 이 접두사에 쓸 권한이 있는지는 확인하지 않았다(UNKNOWN).
- B (기각): 배포 역할로 올린다. 첫 올림을 위한 별도 워크플로가 필요해진다.

## 5. 승인 경계 (역할을 켜기 전에 충족할 것)

배포 역할이 올린 코드는 함수가 실행될 때 그 함수의 실행 역할 권한으로 돈다. 그래서 배포 역할은 일반 저장소 변경이 아니라 운영 경로로 다룬다.

- 역할은 호출 저장소의 environment 승인자와 `dev` 브랜치 보호 뒤에 있어야 한다. 전환 뒤에는 저장소별 `dev-lambda` environment(승인자 0명, 관리자 우회 금지, 배포 브랜치 `dev`로 제한)를 쓴다. 현재 운영 중인 옛 방식은 `dev-lambda-<제품>` environment다. 승인자 0명이면 배포마다 받던 Owner 환경 승인이 없어진다(Owner 확인 전까지 확인했다고 쓰지 않는다). 이 설정은 이 변경에서 만들지 않았다(운영 세션에서 설정, RPL-400). 설정 여부는 확인 안 됨(UNKNOWN).
- OAuth·MCP(devai-oauth, devai-mcp)는 켜지 않는다. PR 172 문서 12.5절의 별칭 전환(공개 API 통합이 `$LATEST` 대신 별칭 `live`를 부르도록 바꾸기)이 끝나기 전에는 공개 API가 최신 코드를 바로 부른다. 그 상태에서 릴리스 도구는 쓰기 전에 거절하도록 설계됐다. 전환이 끝난 뒤에만 켠다.
- identity는 PR 172 문서 12.4절의 첫 사용 조건(실계정 시험 종료 확인, Owner 확인)을 지킨 뒤에 켠다.

## 6. 멈출 조건

- plan에 삭제나 기존 자원 변경이 보인다.
- `allowed_account_ids` 오류가 난다(계정 번호가 맞지 않음).
- 역할 켜기 전 조건 오류(`precondition`)가 난다: 보관소가 꺼져 있거나, `github_ids`가 비었거나, `job_workflow_ref`가 비었거나, 라우트 제품의 API ID·integration 목록이 비었다.
- 상한이 아직 없는데 역할을 apply하려 한다(IAM 오류). 상한을 먼저 만든다.
- 보관소의 공개 차단 4개 중 하나라도 `false`로 보인다.
- 두 제품 이상을 한 번에 켜려 한다.
- 5절의 승인 경계가 충족되지 않았다.

## 7. 권한 근거 (스크립트 대조)

| 스크립트가 부르는 동작 | 역할 권한 | 자원 | 비고 |
|---|---|---|---|
| `lambda get-function-configuration`(버전·별칭·$LATEST), `lambda wait` | `lambda:GetFunctionConfiguration`, `lambda:GetFunction` | 함수 ARN과 `함수:*` | 읽기만. 버전 번호 읽기 때문에 `:*`가 필요하다 |
| `lambda update-function-code`, `publish-version` | `lambda:UpdateFunctionCode`, `lambda:PublishVersion` | 함수 ARN만 | 쓰기는 `:*` 없음 |
| `lambda get-alias`, `update-alias` | `lambda:GetAlias`, `lambda:UpdateAlias` | 이 제품 별칭 ARN만. document-hub는 함수 ARN도 포함(이 함수의 모든 별칭을 옮길 수 있음) | identity는 `live`만, document-hub는 `web`, `mcp` |
| `s3api put-object` | `s3:PutObject` | `dev-lambda/<제품>/*` | 업로드 |
| `s3api head-object` | `s3:GetObject`, `s3:GetObjectVersion`, `s3:ListBucket`(`StringLikeIfExists`) | 같은 접두사, 버킷 | 404와 403 구분에 ListBucket 필요. 아래 한계 참고 |
| `apigatewayv2 get-api-mappings`(api_items) | `apigateway:GET` | `/domainnames/<공개 도메인>/apimappings` | identity, devai-oauth, devai-mcp만 |
| `apigatewayv2 get-routes`(api_items) | `apigateway:GET` | `/apis/<API ID>/routes` | 같은 세 제품 |
| `apigatewayv2 get-integration` | `apigateway:GET` | `/apis/<API ID>/integrations/<정확한 ID>` | 목록에 없는 integration은 읽기가 거절되고 릴리스는 멈춘다(fail closed) |
| `lambda get-function-url-config` | `lambda:GetFunctionUrlConfig` | 함수 ARN | 같은 세 제품 |
| `ssm get-parameter`(입력이 있을 때만) | `ssm:GetParameter` | 정확한 파라미터 ARN 하나 | 아래 SSM 항목 |
| `lambda invoke`(문서 허브, 스위치를 켠 경우만) | `lambda:InvokeFunction` | 별칭 `web` ARN 하나 | 상한과 역할에 같은 값을 넣는다. 11절 |

넣지 않은 것: 삭제 동작, 와일드카드 자원(`*`, API·integration 와일드카드), KMS(SSE-S3이라 필요 없음), 다른 제품의 함수·별칭·접두사·API.

**ListBucket 조건의 한계:** `StringLikeIfExists`는 HeadObject(접두사 없음)에서 404를 주기 위해 쓴다. 그 대가로 접두사 없이 목록을 부르면(스크립트는 그렇게 하지 않는다) 버킷의 키 이름, 즉 다른 제품 키의 이름(해시 이름)이 보일 수 있다. 내용 읽기(GetObject)는 여전히 자기 접두사만이다. 시험 `script_contract_commands_match_actions`가 이 두 가지를 고정한다.

### SSM (DB 적용 SHA)

- 판정: identity가 **필수로** SSM을 읽지는 않는다. 스크립트는 입력 `db_applied_sha_ssm_parameter`가 있을 때만 `aws ssm get-parameter`를 부른다. 입력이 없으면 `db_applied_sha`(입력 값)를 쓰고 AWS를 부르지 않는다.
- 이름이 코드에 고정돼 있지 않다. 그래서 기본은 권한을 주지 않는다(`ssm_parameter_arns` 비움).
- 파라미터를 쓰기로 하면 정확한 ARN 하나를 `ssm_parameter_arns`에 넣는다. 스크립트가 `--with-decryption` 없이 읽으므로 **평문 String** 파라미터여야 한다. SecureString이면 값이 암호문이라 스크립트가 거절한다. 그래서 KMS 권한은 넣지 않았다.

## 8. 적용 뒤 확인 (사람이 실행, 지금은 확인 안 됨)

- **제품별 ID 확인:** 각 호출 저장소에서 `.github/scripts/oidc_claim_diagnostics.py`(platform-infra 체크아웃, 공개 저장소)를 dev 브랜치 job(`id-token: write`)으로 실행한다. 스크립트는 허용 목록의 클레임만 출력하고 토큰은 출력하지 않는다. 출력의 `repository_owner_id`와 `repository_id`를 `github_ids`에 넣는다. `sub`가 `repo:ranikun-labs@<owner_id>/<repo>@<repo_id>:environment:<이름>` 형식인지도 같이 본다. platform-services의 owner·repo ID는 2026-12-29에 GitHub API 값과 대조했다. 실제 토큰 값은 아직 확인하지 않았다(NOT_RUN).
- **OIDC 신뢰 조건 키:** `job_workflow_ref`, `repository`, `repository_id`, `repository_owner_id`, `ref`는 AWS IAM 조건 키 문서(`reference_policies_iam-condition-keys`, GitHub 탭)에 나온다. 이 실행서 작성 시 그 문서 원문에서 직접 확인했다. 다만 실제 토큰 값은 확인하지 않았다(NOT_RUN). `ref`는 호출 저장소의 값(`refs/heads/dev`)이고 `job_workflow_ref`는 재사용 workflow(platform-infra)의 경로다. 적용 뒤 첫 실행에서 값이 다르면 배포 스위치를 끄고 역할의 신뢰 값을 고친다.
- 실제 토큰의 `sub`, `repository`, `repository_id`, `repository_owner_id`, `ref`, `job_workflow_ref`가 이 루트 값과 모두 맞는지 확인한다(NOT_RUN).
- 호출 저장소 변수(저장소 수준, 운영 세션 한 곳에서만 설정, RPL-400): `DEV_LAMBDA_ARTIFACT_BUCKET`, `DEV_AWS_ACCOUNT_ID`, `AWS_REGION`. `DEV_LAMBDA_RELEASE_ENABLED`는 켜기 전까지 설정하지 않는다. `DEV_LAMBDA_RELEASER_ROLE_ARN`은 저장소 변수가 아니라 옛 환경 `dev-lambda-<제품>`의 환경 변수다(제품별, 전환 전 ffa9bed3 호출에만 필요, 전환 뒤 워크플로가 계산).
- environment: 전환 뒤에는 저장소마다 `dev-lambda` 하나(제품별로 나누지 않는다). 현재 운영 중인 옛 이름은 `dev-lambda-<제품>`이다. 보호 설정은 release 문서 5절이다.
  - identity, document-hub: `ranikun-labs/platform-services`
  - devai-oauth, devai-mcp: `ranikun-labs/oh-my-ai`
- 버전 관리 확인: 버킷의 버저닝이 Enabled인지 `get-bucket-versioning`으로 본다(NOT_RUN).

## 9. 되돌리기

- 역할: 제품을 `release_roles_enabled`에서 뺀다. 역할에는 prevent_destroy가 없으므로 plan에서 삭제로 보인다. 먼저 호출 저장소의 `DEV_LAMBDA_RELEASE_ENABLED`를 `false`로 둔다.
- 상한: 제품을 `lambda_release_boundaries_enabled`에서 뺀다. prevent_destroy가 있어 plan이 실패한다. 역할이 모두 꺼진 뒤에만 관리자가 따로 판단한다.
- 보관소: 끌 수 없다(prevent_destroy). 객체는 지우지 않는다. 되돌리기는 게시된 Lambda 버전으로 한다(PR 172 문서 5.2절).
- 객체 삭제 권한은 역할에 없다. 객체를 지우는 일은 이 실행서 범위가 아니다.

## 10. 알려진 한계 (이번 변경이 해결하지 않은 것)

1. 라우트 목록은 정확한 값이다. API에 integration이 추가되면 목록에 없는 integration을 읽을 때 권한이 거절되고 릴리스가 멈춘다(fail closed). 그때 목록을 고친다.
2. 실제 토큰 클레임은 NOT_RUN이다(8절). 조건 키 지원 자체는 8절에서 AWS 문서로 확인했다.
3. platform-services의 owner·repo ID는 2026-12-29에 GitHub API 값과 대조했다. 실제 토큰 값은 아직 확인하지 않았다(NOT_RUN). 실제 토큰 확인은 8절 제목대로 역할 적용 뒤 첫 실행에서 한다. 값이 다르면 AWS가 역할 사용을 거절하므로 배포가 시작되지 않는다.
4. 경계 자원이 실제 계정에 있는지, 그 내용이 역할 권한과 맞는지는 적용 뒤 확인이다(NOT_RUN).
5. 문서 허브 별칭(web, mcp) 소유권(Terraform과 릴리스 도구)은 PR 172 문서 8.1절의 Owner 결정이다.
6. 보관소 객체 보존 기간은 정하지 않았다(Owner 결정).
7. 배포 도구 PR 172는 병합됐다. 이 실행서의 함수 이름, 제품 키, 별칭, 접두사는 병합본 스크립트 기준이다. 스크립트가 바뀌면 `modules/dev-lambda-release-policy`와 시험을 같이 고친다. 시험이 어긋나면 실패한다.

## 11. 웹 별칭 호출 게이트 (문서 허브 401 확인, 기본 꺼짐)

- 대상: 문서 허브 `web` 별칭에 대한 `lambda:InvokeFunction` 한 개. 다른 제품, 다른 별칭, 다른 권한은 바뀌지 않는다.
- 입력: 상한 루트(`environments/dev/release-boundaries`)의 `document_hub_invoke_web_alias`와 역할 루트(`environments/dev/release-iam`)의 `document_hub_invoke_web_alias`. 두 값은 항상 같게 둔다.
- 증명 범위: 통과해도 인증 거절(401 UNAUTHENTICATED)까지만 증명한다. 저장·조회 동작과 `mcp` 별칭은 증명하지 않는다.
- 꺼짐(기본): 두 루트 모두 `false`. 상한 정책 문서와 계획 변경은 0이다.
- Owner 승인 전에는 Writer가 켜지 않는다. 적용은 관리자가 Owner 승인 뒤에 한다.

### 켜는 순서 (상한 먼저, 역할 다음)

1. `environments/dev/release-boundaries`에서 `document_hub_invoke_web_alias = true`로 plan한다. plan이 문서 허브 상한의 정책 변경 한 건(web 별칭 InvokeFunction 추가)만 보이는지 확인하고 적용한다.
2. `environments/dev/release-iam`에서 `document_hub_invoke_web_alias = true`로 plan한다. plan이 문서 허브 역할 정책의 web 별칭 InvokeFunction 추가만 보이는지 확인하고 적용한다.
3. 상한이 먼저 있어야 한다. 상한 없이 역할에 권한을 넣으면 권한 경계가 막아 실패한다.

### 끄는 순서 (역할 먼저, 상한 다음)

1. `environments/dev/release-iam`에서 `document_hub_invoke_web_alias = false`로 plan하고 적용한다. 역할에서 권한이 먼저 빠진다.
2. `environments/dev/release-boundaries`에서 `document_hub_invoke_web_alias = false`로 plan하고 적용한다. 상한에서 권한이 빠진다.
3. 역할이 먼저 빠져야 상한만 남은 상태에서 권한이 과하게 남는 순간이 없다.

### 확인과 멈춤

- 각 단계 plan에 다른 리소스 변경이 보이면 적용하지 않고 멈춘다.
- 시험(`hub_invoke_gate.tftest.hcl`)은 plan만 한다. AWS에 쓰지 않는다.
- 문서 허브 Product 20분 시험 중에는 이 두 루트를 적용하지 않는다.
