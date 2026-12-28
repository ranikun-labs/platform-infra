# DEV Lambda 릴리스 보관소와 배포 역할 (RPL-647)

Dev AI Lambda(로그인 identity, OAuth, MCP, 문서 허브)를 자동 배포하려면 ZIP을 올릴 S3 보관소와 제품마다 배포 역할이 먼저 있어야 한다. 이 실행서는 그 둘을 Terraform으로 만드는 루트 `environments/dev/release-iam`의 적용 절차다.

- 기본은 꺼짐이다. 이 변경을 병합해도 AWS 자원은 0개다.
- 이 변경은 AWS를 호출하지 않았다. plan·apply는 하지 않았다. 아래 "예상 수"는 시험 기준이며 실제 plan 결과가 아니다.
- CI의 plan·apply 대상이 아니다. 관리자가 로컬에서 적용한다(`release-boundaries`와 같은 방식).
- 배포 도구 PR 172(`docs/dev-lambda-release.md`)는 보완 중이다. 함수 이름, 제품 키, environment 이름이 바뀌면 이 루트의 `locals.products`와 시험을 함께 고친다.

## 1. 자원과 예상 수

| 켜는 것 | 생성 | 변경 | 삭제 |
|---|---|---|---|
| 보관소만 (`artifact_bucket_enabled = true`) | 6 (버킷, 공개 차단, 소유권, 암호화, 버저닝, 정책) | 0 | 0 |
| 제품 역할 1개 (`release_roles_enabled`에 추가) | 2 (역할, 인라인 정책) | 0 | 0 |
| 제품 4개 전부 | 14 (보관소 6 + 역할 8) | 0 | 0 |

plan에서 삭제나 변경이 0이 아니면 멈춘다. 이 루트는 기존 자원을 참조하지 않는다.

## 2. 적용 전 채울 값 (사람이 정한다)

| 값 | 내용 | 확인 |
|---|---|---|
| `aws_account_id` | DEV 계정 12자리 | 코드에 쓰지 않는다. 실행할 때만 넘긴다 |
| `aws_region` | DEV 리전 | Lambda 함수와 같은 리전 |
| `job_workflow_ref` | `ranikun-labs/platform-infra/.github/workflows/dev-lambda-release.yml@<승인된 40자리 커밋 SHA>` | 비워 두면 역할은 켤 수 없다. 와일드카드·브랜치 이름은 거절된다 |
| `permissions_boundary_arn` | `/dev-boundary/` 아래 기존 경계의 정확한 ARN | 역할을 켜려면 필요하다. 경계는 이 변경에서 만들지 않았다. 관리자 경로로 먼저 만든다 |

경계 내용이 5.1절 권한을 막지 않는지는 확인하지 않았다(NOT_RUN).

## 3. 적용 순서

1. 보관소만 켠다: `artifact_bucket_enabled = true`, `release_roles_enabled = []`. plan이 6개 추가만 보이는지 확인하고 적용한다.
2. 문서 허브 첫 ZIP을 올린다(아래 4절). 함수가 생성되기 전에 올려야 한다.
3. 문서 허브 함수 루트(`environments/dev/document-hub`)에 버킷 이름과 키를 넘겨 함수를 만든다. 이 단계는 그 루트의 기존 절차다.
4. 제품 역할을 하나씩 켠다. 한 번에 한 제품만 `release_roles_enabled`에 추가한다. 순서 추천: document-hub → identity → devai-oauth → devai-mcp.
5. 각 역할을 켠 뒤 `terraform output release_role_arns`로 ARN을 확인하고, 그 제품 호출 저장소에 변수를 넣는다(6절).

## 4. 문서 허브 첫 ZIP 올리는 방법

첫 ZIP은 함수가 없어서 배포 도구로 올릴 수 없다. 추천은 **A**다.

- A (추천): 승인된 운영자가 기존 DEV 운영 권한으로 1회 올린다. 새 역할을 만들지 않는다.
  - 빌드 출력의 `package_sha256`과 로컬 ZIP의 SHA-256이 같은지 먼저 확인한다.
  - 키는 `dev-lambda/document-hub/<package_sha256>.zip`으로 한다.
  - 올린 뒤 버전 ID를 기록하고, 다시 내려받아 해시를 확인한다.
  - Terraform의 `lambda_source_code_hash`는 base64 값이다. 16진수 해시를 base64로 바꿔 넣는다.
  - 운영자가 이 접두사에 쓸 권한이 있는지는 확인하지 않았다(UNKNOWN).
- B (기각): 배포 역할로 올린다. 배포 역할은 호출 저장소 워크플로에서만 쓰고, 첫 올림을 위한 별도 워크플로가 필요해진다.

## 5. 멈출 조건

- plan에 삭제나 기존 자원 변경이 보인다.
- `allowed_account_ids` 오류가 난다(계정 번호가 맞지 않음).
- 역할 켜기 전 조건 오류(`precondition`)가 난다. 보관소가 꺼져 있거나, `job_workflow_ref`나 경계가 비었다.
- 보관소의 공개 차단 4개 중 하나라도 `false`로 보인다.
- 두 제품 이상을 한 번에 켜려 한다.

## 6. 적용 뒤 확인 (사람이 실행, 지금은 확인 안 됨)

- 호출 저장소 변수(운영 세션 한 곳에서만 설정, RPL-400): `DEV_LAMBDA_ARTIFACT_BUCKET`, `DEV_LAMBDA_RELEASER_ROLE_ARN`(제품별), `DEV_AWS_ACCOUNT_ID`, `AWS_REGION`. `DEV_LAMBDA_RELEASE_ENABLED`는 켜기 전까지 설정하지 않는다.
- environment: 호출 저장소마다 `dev-lambda-<제품>`. 배포 브랜치 `dev`만 허용. 검토자는 Owner가 정한다.
  - identity, document-hub: `ranikun-labs/platform-services`
  - devai-oauth, devai-mcp: `ranikun-labs/oh-my-ai`
- 신뢰 정책 확인: 실제 OIDC 토큰의 `sub`와 `job_workflow_ref`가 이 루트의 값과 맞는지 한 번 확인한다(NOT_RUN).
- 버전 관리 확인: 버킷의 버저닝 상태가 Enabled인지 `get-bucket-versioning`으로 본다(NOT_RUN).

## 7. 되돌리기

- 역할: 제품을 `release_roles_enabled`에서 뺀다. 역할에는 prevent_destroy가 없으므로 plan에서 삭제로 보인다. 먼저 그 제품의 호출 변수를 끈다. 되돌리기 전에 호출 저장소의 `DEV_LAMBDA_RELEASE_ENABLED`를 `false`로 둔다.
- 보관소: 끌 수 없다(prevent_destroy). 끄려면 `DEV_LAMBDA_RELEASE_ENABLED`를 끈다. 객체는 지우지 않는다. 되돌리기는 게시된 Lambda 버전으로 한다(5.2절).
- 객체 삭제 권한은 역할에 없다. 객체를 지우는 일은 이 실행서 범위가 아니다.

## 8. 알려진 한계 (이번 변경이 해결하지 않은 것)

1. 12.6절의 공개 경로 확인 권한(`apigateway:GET`, `lambda:GetFunctionUrlConfig`)은 역할에 없다. 이번 범위를 5.1절로 제한했기 때문이다. 이 권한이 없으면 identity, devai-oauth, devai-mcp 릴리스는 쓰기 전에 거절된다. Owner가 권한 추가를 정해야 한다.
2. 버전 번호로 설정을 읽는 경로(12.10절 설정 비교, 되돌리기 대상 확인)는 `function:<이름>:*` 같은 한정자 와일드카드가 있어야 한다. 와일드카드를 금지해서 넣지 않았다. 이 경로가 거절될 수 있다(NOT_RUN).
3. SSM으로 DB 적용 SHA를 읽는 권한은 넣지 않았다. 해당 파라미터 ARN이 정해지지 않았다.
4. 문서 허브 별칭(web, mcp)을 Terraform과 릴리스 도구 중 누가 소유할지는 8.1절 결정 대상이다.
5. 보관소 객체의 보존 기간은 정하지 않았다(Owner 결정).
6. 권한 경계 내용과 5.1절 권한의 호환은 확인하지 않았다(NOT_RUN).
