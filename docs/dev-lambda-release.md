# 제품 Lambda DEV 릴리스 절차 (RPL-647, 기본 꺼짐)

목표: Finance·Carelog Lambda ZIP을 **해시·구조가 맞는 파일만** DEV에 올리고, 최신 커밋과 DB 마이그레이션 조건을 통과할 때만 alias를 옮기며, 문제가 생기면 **이전 게시 버전으로 바로 되돌리는** 재사용 절차를 준비한다. 이번 변경은 절차와 시험까지다. 실제 배포·AWS 조회·설정 변경·비밀 변경은 하지 않았다.

현재 상태: 코드와 가짜 `aws` 시험만 있다. 기본값은 꺼짐이며, 켜기 전 "7. 켜기 전 필요한 것"이 모두 끝나야 한다. 어떤 제품 저장소도 아직 이 워크플로를 호출하지 않는다.

관련 문서: 모듈 구조와 경로 규칙은 `docs/product-lambda.md`(다른 작업 중이므로 이 문서에서는 링크만 한다). 기존 ECS 절차는 `docs/dev-release-pipeline.md`, 변경하지 않았다.

## 1. 구성 파일

| 경로 | 역할 |
|---|---|
| `.github/workflows/dev-lambda-release.yml` | 재사용 워크플로(`workflow_call`만). 게이트 → 제품 환경 승인 → OIDC → 릴리스 또는 되돌리기 |
| `scripts/dev-lambda-release/gate.sh` | 허용 목록·저장소·SHA·모드·스위치 검사. AWS 호출 0회 |
| `scripts/dev-lambda-release/lib.sh` | 공통 함수. ZIP 검사, alias 읽기·되돌리기. 제품 허용 목록은 `config/dev-lambda-products.json`에 있고 lib.sh가 읽는다 |
| `scripts/dev-lambda-release/release.sh` | 릴리스 본체 |
| `scripts/dev-lambda-release/rollback.sh` | 되돌리기 전용(지정한 게시 버전으로 alias만 전환) |
| `scripts/tests/test_dev_lambda_release.py` | 가짜 `aws`로 시험. 기존 CI의 platform 행렬이 `scripts/tests`를 자동 실행하므로 CI 워크플로는 고치지 않았다 |
| `scripts/tests/test_dev_lambda_release_hub.py` | 문서 허브(RPL-633) 두 별칭 시험. 가짜 `aws`가 별칭 이름(`n=`)으로 응답을 나눈다 |

허용 목록(고정): `config/dev-lambda-products.json`에 있고 `lib.sh`가 읽는다. 배포 역할 Terraform은 아직 자기 목록을 쓴다.


| 제품 | 함수 이름 | 호출 저장소 |
|---|---|---|
| finance | `ranikun-finance-dev-lambda` | `ranikun-labs/finance-harness-be` |
| carelog | `ranikun-carelog-dev-lambda` | `ranikun-labs/carelog-be` |
| document-hub (RPL-633, 별칭 `web` 다음 `mcp`, DB 없음) | `dev-platform-document-hub` | `ranikun-labs/platform-services` |
| identity (12절) | `ranikun-platform-dev-identity` | `ranikun-labs/platform-services` |
| devai-oauth (12절) | `dev-platform-oauth` | `ranikun-labs/oh-my-ai` |
| devai-mcp (12절) | `dev-platform-mcp-resource` | `ranikun-labs/oh-my-ai` |

## 2. 꺼짐 기본값

- 호출 저장소의 변수 `DEV_LAMBDA_RELEASE_ENABLED`가 정확히 `true`가 아니면 `gate` 작업이 `OFF`로 끝난다. 릴리스·되돌리기 작업은 실행되지 않고, OIDC 토큰도 요청하지 않는다.
- `release.sh`와 `rollback.sh`도 같은 값을 다시 확인한다. 꺼짐이면 `aws`를 한 번도 호출하지 않고 0으로 끝낸다(시험으로 확인).

## 3. 릴리스 순서

호출자는 같은 실행(run) 안에서 ZIP을 아티팩트로 올린 뒤 이 워크플로를 호출한다. 입력은 `product`, `mode=release`, `test_sha`(호출자 커밋 전체 SHA), `artifact_name`, `artifact_sha256`(ZIP의 SHA-256 소문자 hex 64자)다.

1. 게이트(environment 없는 `gate` 작업): 스위치, 모드, 제품 허용 목록, 호출 저장소, 배포 ref(`refs/heads/dev`), 이벤트(릴리스는 `push`만, 되돌리기는 `push` 또는 `workflow_dispatch`), `test_sha == 호출자 커밋`, 스크립트 체크아웃이 이 워크플로의 커밋(`job.workflow_sha`)과 같은지 확인한다. 실패하면 승인도 OIDC도 없이 멈춘다. 스위치가 꺼져 있으면 여기서 `OFF`로 끝난다.
2. 환경 승인: 릴리스·되돌리기 작업이 저장소별 공용 `dev-lambda` environment에 묶인다(RPL-647 C안, 제품마다 따로 만들지 않는다). 필수 검토자는 environment 설정에서 정한다.
3. 같은 게이트를 한 번 더 확인한 뒤 OIDC로 릴리스 역할을 맡는다(허용 계정 한정).
4. 아티팩트 수신: 같은 실행의 아티팩트 한 개(파일 한 개, `.zip`)만 받는다. devai-oauth와 devai-mcp는 `manifest.txt`도 함께 받는다(12.1절).
4a. 호출자 저장소를 `test_sha`로 전체 이력(`fetch-depth: 0`)까지 체크아웃한다. DB 게이트에 필요하다.
5. ZIP 검사: 파일명이 `^[A-Za-z0-9._-]+\.zip$`인지, SHA-256이 입력과 같은지, ZIP 구조가 맞는지, 압축 해제 크기 합계가 250 MiB 이하인지 본다. 하나라도 틀리면 S3에 올리지 않는다.
5a. 최신 커밋 확인(업로드 전): `dev` 브랜치 tip(`gh api repos/<호출 저장소>/git/ref/heads/dev`)이 `test_sha`와 같아야 한다. 다르면 **superseded**로 건너뛴다. 업로드도 alias 전환도 하지 않고 exit 0이며, 배포 성공으로 보고하지 않는다(`deploy_state=superseded`). 읽기가 실패하면 멈춘다(fail closed).
5b. DB 마이그레이션 게이트(업로드 전): `MIGRATION_PATH_REGEX`가 켜져 있으면 `db_applied_sha_ssm_parameter`(SSM, 우선) 또는 `db_applied_sha` 입력을 기준으로 `git diff --name-only <적용 SHA>..<test_sha>`를 본다. 적용 SHA가 비었거나 0이거나, 이력에 없거나, `test_sha`의 조상이 아니면 막는다. 마이그레이션 경로가 바뀌었어도 막는다. 둘 다 실패(exit 1) + `deploy_state=blocked_db_migration`이며 업로드하지 않는다. SSM 읽기 실패·형식 오류는 멈춘다(fail closed). ECS 규칙(`dev-ecs-release.yml`)과 같은 기준이다.
6. S3: `dev-lambda/<제품>/<커밋 SHA>/<SHA-256>.zip` 불변 키에 보관한다. 같은 키가 이미 있으면 해시 메타데이터가 같을 때만 재사용하고, 다르면 덮어쓰지 않고 실패한다. 버킷 버저닝이 꺼져 있으면 실패한다(고정 객체 버전이 필요하다). 업로드에는 S3 체크섬(SHA-256)을 함께 보낸다.
7. 이전 버전 기록: 현재 alias `live`의 버전(예: 5)을 되돌리기 목표로 기록한다. 숫자 게시 버전이 아니면(예: `$LATEST`) 여기서 멈춘다.
8. 코드 갱신: 함수의 `RevisionId`를 조건으로 `update-function-code`를 고정 S3 객체 버전으로 실행한다. 상태가 `Successful`이 될 때까지 기다린다.
9. 해시 확인: `CodeSha256`이 ZIP의 SHA-256(base64)과 같아야 한다. 다르면 게시하지 않는다.
10. 게시: `publish-version`에 `--code-sha256`과 `RevisionId`를 함께 넘긴다. 새 버전의 해시를 다시 확인한다. 게시 결과가 이전 버전과 같은 번호(같은 아티팩트를 다시 게시)면 **이미 배포됨**으로 본다. alias가 이미 그 버전·해시를 가리키면 alias를 옮기지 않고 공개 확인(12.3절)을 한다. 통과하면 exit 0 + `deploy_state=already_deployed`, 확인이 없거나 응답이 없으면 `deployed_unverified`(실패), 답이 다르면 `failed_manual_required`(실패)다.
10a. (RPL-647) 게시 뒤 alias를 옮기기 전에 게시 버전이 `Active`가 될 때까지 기다린다(읽기만 반복, 기본 한도 600초, `LAMBDA_RELEASE_ACTIVE_TIMEOUT_SECONDS`). SnapStart가 켜져 있으면 `OptimizationStatus`가 `On`이어야 한다. `Failed`·`Inactive`·읽기 실패·시간 초과면 alias를 옮기지 않고 실패로 끝낸다. 되돌리기(rollback.sh)의 목표 버전도 같은 규칙을 따른다. 대상 버전이 `Inactive`면 권한 있는 사람이 그 버전을 한 번 호출해 깨우고, `Active`가 된 뒤 되돌리기를 다시 실행한다. 되돌리기 한도는 300초(15분 job 안에 맞춘 값)다.
10b. alias 전환 직전 최신 커밋을 한 번 더 확인한다(5a와 같은 규칙). 바뀌었으면 alias를 옮기지 않고 `superseded`로 끝낸다. 게시된 버전은 남아도 된다.
11. alias 전환: alias 현재 `RevisionId`를 조건으로 `update-alias`로 새 버전(예: 6)을 가리킨다.
12. 상태 확인: alias가 새 버전을 가리키고, 그 코드 해시가 맞고, 상태가 `Active`인지 본다. 이어서 제품별 공개 확인을 한다. 통과했을 때만 `deploy_state=deployed`다. 확인이 정의되지 않았거나 응답이 없으면 `deployed_unverified`로 실패하고 alias는 새 버전에 둔다.
13. 실패 시 되돌리기: 12단계가 실패하면(공개 확인의 답이 다른 경우 포함) alias를 다시 읽는다. 단, DB·저장 형식 변경이거나 변경이 없다고 증명하지 못하면(12.10절) 되돌리지 않고 `failed_manual_required`로 끝낸다. **이 실행이 게시한 새 버전을 가리킬 때만** 기록해 둔 이전 버전(5)으로 되돌린다. 쓰기는 방금 읽은 `RevisionId`로 한다. 되돌린 뒤 목표 버전이고 `Active`인지 본다. 결과는 **실패**로 보고한다(exit 1, `deploy_state=reverted`).
14. alias가 다른 버전(예: 7)을 가리키면 건드리지 않는다. exit 2와 `Manual check required`를 출력한다(다른 주체의 변경을 덮지 않는다).
15. 되돌리기 쓰기가 오류를 내도, 다시 읽었을 때 목표 버전이고 `Active`면 성공으로 처리한다. 그렇지 않으면 exit 2와 `ROLLBACK FAILED`를 출력하고 사람이 확인한다.

결과를 모르는 쓰기 단계(S3 업로드, `update-function-code`, `publish-version`, `update-alias`)는 자동으로 다시 실행하지 않는다. alias는 다시 읽어서 상태만 판단한다. 충돌 메시지(PreconditionFailed)로 거절되면 alias는 건드리지 않고 실패로 끝낸다.

스크립트 체크아웃 확인: 스크립트는 이 워크플로가 실행된 커밋(`job.workflow_sha`)과 같은 체크아웃에서만 돈다. 호출자가 옛 스크립트를 고를 수 없다.

qualifier 규칙: 함수를 호출할 때는 항상 alias `live` 또는 게시 버전 번호(qualifier)를 지정한다. qualifier 없이 `$LATEST`를 호출하면 건너뛴 실행 뒤에도 옛 코드가 남아 실행될 수 있다. 건너뛴 실행은 `$LATEST`와 게시 버전을 되돌리지 않는다.

출력: 호출자는 `outputs.deploy_state`를 읽는다. 값은 `deployed`, `already_deployed`, `deployed_unverified`, `superseded`, `blocked_db_migration`, `reverted`, `failed_manual_required`, `rolled_back`, `already_at_target` 중 하나다(뜻은 12.2절). `deployed`와 `already_deployed`만 배포 완료다. **빈 값(꺼짐, 쓰기 전 거절)과 나머지 값은 배포 완료가 아니다.** `deployed_unverified`는 새 버전이 이미 공개됐지만 확인하지 못한 상태다. 건너뛸 때는 `::notice`로 이유를 남긴다. 호출자는 `deploy_state`가 `deployed` 또는 `already_deployed`일 때만 성공으로 처리해야 한다.

## 4. 되돌리기 전용 실행

- `mode=rollback`과 `rollback_version`(게시된 숫자 버전)을 넣는다. 호출자 이벤트는 `push` 또는 수동 `workflow_dispatch`(`dev` 브랜치)다. 릴리스는 `push`만 허용한다.
- 되돌리기는 최신 커밋 검사와 DB 게이트를 건너뛴다. 되돌릴 버전이 지금 적용된 스키마와 맞는지는 승인자가 확인한다. DDL은 되돌리지 않는다. 예: 컬럼을 지운 마이그레이션 뒤의 버전으로 옛 버전을 되돌리면 옛 코드가 없는 컬럼을 읽어 장애가 날 수 있다. 저장 형식(예: DynamoDB 항목 모양)이 바뀐 배포도 같다. 도구는 이를 확인하지 않으므로, 실행하는 사람이 옛 코드가 새 데이터를 읽어도 되는지 먼저 확인한다.
- `$LATEST`, 숫자가 아닌 값은 AWS 호출 전에 거절한다.
- 대상 버전이 존재하고 `Active`일 때만 alias `live`만 바꾼다. 코드는 바꾸지 않는다.
- 이미 그 버전이면 아무 것도 바꾸지 않고 `deploy_state=already_at_target`을 기록해 끝낸다.
- 전환 뒤에는 alias 버전과 상태를 다시 확인한다. 공개 API의 경로와 공개 응답은 확인하지 않는다.
- 함수 코드 갱신이나 별칭 변경을 시작한 뒤 실패하면 `deploy_state=failed_manual_required`를 남긴다(exit 1 또는 2).

## 5. 권한과 자원(켜기 전에 사람이 만든다. 이번 변경은 만들지 않았다)

### 5.1 릴리스 IAM 역할 (`dev-lambda-release-<제품>`)

자원은 정확한 ARN으로 한정한다. 와일드카드 자원은 쓰지 않는다.

| 작업 | 권한 | 자원 |
|---|---|---|
| 함수 상태 읽기 | `lambda:GetFunction`, `lambda:GetFunctionConfiguration` | 제품 함수 ARN (버전·alias 한정자 포함) |
| 코드 갱신 | `lambda:UpdateFunctionCode` | 제품 함수 ARN |
| 게시 | `lambda:PublishVersion` | 제품 함수 ARN |
| alias 읽기·전환 | `lambda:GetAlias`, `lambda:UpdateAlias` | 제품 함수 ARN의 alias `live` (문서 허브는 `web`·`mcp`와 함수 ARN) |
| 아티팩트 쓰기 | `s3:PutObject` | `arn:aws:s3:::<버킷>/dev-lambda/<제품>/*` |
| 아티팩트 존재 확인 | `s3:ListBucket`, 조건 `s3:prefix` = `dev-lambda/<제품>/*` | `arn:aws:s3:::<버킷>` (목록 권한이 없으면 없는 키가 403으로 나와 첫 업로드가 실패한다. 삭제 권한은 아니다) |
| SSE-KMS 버킷이면 | `kms:Decrypt`, `kms:GenerateDataKey`, 조건 `kms:ViaService` = `s3.<리전>.amazonaws.com` | 버킷 키 ARN (고정) |
| DB 게이트 적용 SHA 읽기(SSM 사용 시) | `ssm:GetParameter` | 적용 SHA 파라미터 ARN 한 개 |
| 아티팩트 읽기(해시·버전 확인, 코드 갱신이 읽음) | `s3:GetObject`, `s3:GetObjectVersion` | 같은 접두사 |
| 함수 대기 | `lambda:GetFunction` | 제품 함수 ARN (`wait function-updated-v2`) |

RPL-633 이유: `GetAlias`·`UpdateAlias`는 별칭을 Qualifier가 아니라 Name으로 받는다. AWS 권한 참조 자료는 두 작업의 대상을 함수로 적으므로, 별칭 ARN만 허용하면 거절될 수 있다(실제 AWS에서는 확인하지 않음). 그래서 문서 허브만 함수 ARN을 더했다(별칭 ARN은 그대로 둔다). 다른 제품은 바뀌지 않는다.
한계: identity·OAuth·MCP도 같은 문제가 있을 수 있다. 이들의 함수에 같은 권한을 주면 다른 별칭까지 옮길 수 있으므로(identity 함수에는 document-hub 별칭이 있다, 12.7절), 열기 전에 각각 따로 해결해야 한다.

- 삭제 권한(`s3:DeleteObject`, `lambda:DeleteFunction` 등)은 주지 않는다. 버킷 목록은 위 접두사 조건으로만 연다.
- 권한 경계(`dev-boundary`)가 위 작업을 막지 않는지 확인한다.
- 역할 ARN, 버킷 이름, 계정 ID는 저장소 변수로 고정한다. 와일드카드 계정·버킷은 쓰지 않는다.
- 신뢰 정책(켜기 전 필수, 만들지 않음): 아래 조건을 모두 넣는다.
  - `token.actions.githubusercontent.com:sub` = `repo:ranikun-labs@<소유자 ID>/finance-harness-be@<저장소 ID>:environment:dev-lambda`(저장소마다 하나, 전환 뒤 값. 지금 운영 중인 옛 방식은 `environment:dev-lambda-<제품>`이다). `carelog-be`도 같은 규칙. 와일드카드 금지
  - `token.actions.githubusercontent.com:job_workflow_ref` = `ranikun-labs/platform-infra/.github/workflows/dev-lambda-release.yml@<승인된 커밋 SHA 또는 승인된 ref>` 고정 (와일드카드 금지)
  - `aud` = `sts.amazonaws.com`
  - 실제 토큰 클레임은 아직 확인하지 않았다(NOT_RUN). 켜기 전에 한 번 실행해 값을 확인한다.

### 5.2 S3 버킷 (`DEV_LAMBDA_ARTIFACT_BUCKET`, 켜기 전 필수, 만들지 않음)

- 계정: `DEV_AWS_ACCOUNT_ID`의 DEV 계정 한 곳. 리전: `AWS_REGION`과 같은 리전.
- 버저닝 켜기(필수). 버저닝이 꺼져 있으면 릴리스가 실패한다.
- 퍼블릭 접근 차단 4개 옵션 모두 켜기, 기본 암호화 켜기.
- 릴리스 역할 외에는 이 접두사(`dev-lambda/`)에 쓰기 권한을 주지 않는다.
- 수명 규칙(이전 객체 보관 기간)은 Owner가 정한다. 되돌리기는 게시된 Lambda 버전을 쓰므로 S3 객체를 지우면 안 된다.

### 5.3 호출 저장소 변수와 environment

| 이름 | 종류 | 값 |
|---|---|---|
| `DEV_LAMBDA_RELEASE_ENABLED` | 변수 | 꺼짐 상태에서는 설정하지 않는다. 켤 때만 `true` |
| `DEV_LAMBDA_RELEASER_ROLE_ARN` | 옛 환경 `dev-lambda-<제품>`의 환경 변수(제품별) | 전환 전(ffa9bed3 호출)에만 필요. 전환 뒤에는 워크플로가 역할 주소를 계산하므로 쓰지 않는다. 저장소 변수로 새로 만들지 않는다 |
| `DEV_LAMBDA_ARTIFACT_BUCKET` | 변수 | 5.2의 버킷 이름 |
| `DEV_AWS_ACCOUNT_ID`, `AWS_REGION` | 변수 | 기존 값 재사용 |
| `dev-lambda` (저장소마다 하나) | environment | 승인자 0명(관리자 우회 금지), 배포 브랜치 `dev`로 제한(7절). 주의: 문서 허브가 이 환경으로 옮기면 배포마다 받던 Owner 환경 승인이 없어진다(Owner가 이 점을 확인했다고 쓰지 않는다). GitHub 환경 설정은 운영 세션 한 곳만 바꾼다(RPL-400). 기존 `dev-lambda-<제품>` 환경은 지우지 않는다(보호 유지) |

스크립트는 공개 저장소 `ranikun-labs/platform-infra`에서 토큰 없이 체크아웃한다. 비밀 값이 필요 없다.

## 6. 되돌리기 요약

- 자동: 12단계 실패 시 12.10절 조건을 모두 만족하고 alias가 이 실행이 게시한 버전일 때만 이전 버전으로 되돌린다. 되돌림 성공 = 실패 보고(exit 1).
- 다른 버전이면 건드리지 않는다(exit 2, `Manual check required`).
- 수동: `mode=rollback`으로 원하는 게시 버전을 지정한다.
- 되돌리기 쓰기 오류 뒤 다시 읽어 목표 버전이고 `Active`면 성공. 그 밖에는 exit 2와 `ROLLBACK FAILED`.

## 7. 켜기 전 필수 (AWS·GitHub 설정은 이번 변경에서 만들지 않았다)

배포 조건(코드가 강제하는 부분):
- 호출 저장소: `ranikun-labs/finance-harness-be`(finance) 또는 `ranikun-labs/carelog-be`(carelog)만.
- 배포 ref: `refs/heads/dev`만. 두 저장소의 실제 배포 워크플로(`dev-release.yml`)가 `push` on `dev`로 돌므로 그에 맞춘다.
- 이벤트: 릴리스는 `push`만. 되돌리기는 `push` 또는 수동 `workflow_dispatch`(`dev`)를 허용한다. 릴리스를 수동 재실행하는 경로는 만들지 않는다.
- 호출자 워크플로 권한: `contents: read`, `actions: read`(같은 실행 아티팩트 수신), `id-token: write`(OIDC). 저장소 전체 토큰은 넘기지 않는다.
- 최신 커밋 검사는 `dev` 브랜치 읽기(`contents: read`)로 한다. 추가 시크릿은 없다.
- 스크립트 커밋: 체크아웃 커밋 = `job.workflow_sha`(재사용 워크플로 파일의 커밋). 저장소는 `job.workflow_repository`가 `ranikun-labs/platform-infra`여야 하고, 비어 있거나 다르면 자격 증명 전에 실패한다. `github.workflow_sha`는 호출자 기준 값일 수 있어 쓰지 않는다.

설정 조건(사람이 만든다):
- 제품별 DB 변경 경로 정규식(`migration_path_regex`)을 호출자가 정한다. finance·carelog에서 빈 값이면 DB 가드가 꺼지고(`::warning`) 자동 되돌리기도 꺼진다. 새 제품은 빈 값을 거절한다. 켜기 전에 정규식을 지정하고, 마이그레이션 적용 SHA(`db_applied_sha_ssm_parameter`)를 검증 뒤 채운다.
1. GitHub environment `dev-lambda`(저장소마다 하나, 전환 뒤 사용. 지금 운영 중인 옛 이름은 `dev-lambda-finance`·`dev-lambda-carelog`): 승인자 0명, 관리자 우회 금지, 배포 브랜치 `dev`만 허용(deployment branch rule).
2. 신뢰 정책: 5.1절의 `sub`, `job_workflow_ref`(고정 SHA 또는 승인된 ref), `aud`를 모두 넣는다.
3. S3 버킷: 5.2절 조건 전부.
4. 역할·버킷·계정 ARN은 저장소 변수로만 넘기고 와일드카드를 쓰지 않는다.
5. 호출 저장소의 변수(저장소 수준): `DEV_LAMBDA_RELEASE_ENABLED`(켜기 전까지 미설정), `DEV_LAMBDA_ARTIFACT_BUCKET`, `DEV_AWS_ACCOUNT_ID`, `AWS_REGION`, 그리고 `DEV_LAMBDA_RELEASER_ROLE_ARN`은 저장소 변수가 아니다. 옛 환경 `dev-lambda-<제품>`의 환경 변수(제품별, 전환 전 ffa9bed3 호출에만 필요)다. `DEV_AWS_ACCOUNT_ID`는 첫 게이트 단계에 environment가 없으므로 저장소 변수여야 한다.

실제 호출로 확인할 항목(NOT_RUN, 켜기 전에 한 번 실행):
- 호출 실행에서 `job.workflow_sha`와 `job.workflow_repository`가 기대한 값(platform-infra, 승인된 커밋)으로 나오는지 로그로 확인한다.
- 체크아웃된 `scripts/dev-lambda-release/lib.sh`의 `git rev-parse HEAD`가 `job.workflow_sha`와 같은지 확인한다(gate.sh가 이미 검사).
- OIDC 토큰의 `sub`, `job_workflow_ref` 값이 5.1절 신뢰 정책과 맞는지 확인한다.

절차 조건:
1. Owner 승인(켜기는 Owner 확인 대상). 실제 AWS 실행 전 별도 승인이 필요하다.
2. 소유권 결정(아래 8절)을 반영하는 Terraform 변경을 먼저 머지한다. 이 변경이 없으면 다음 `terraform plan`이 릴리스 결과를 되돌린다.
3. 5.1 역할, 5.2 버킷, 5.3 변수·environment를 만든다.
4. 제품 저장소에 호출 워크플로를 붙인다. ZIP을 만들고 아티팩트로 올린 뒤 이 워크플로를 호출한다. 이 호출 워크플로는 아직 없다.
5. 첫 실행은 DEV에서 Owner가 지켜본 상태로 한다. 이전 alias 버전이 있는지 먼저 확인한다.

## 8. 소유권 충돌과 추천 (모듈은 수정하지 않았다)

이 변경 전 `modules/product-lambda` 코드:

- `aws_lambda_function.this`: `publish = true`, `s3_key = var.artifact_s3_key`, `source_code_hash = var.artifact_source_code_hash`로 코드를 관리한다.
- `aws_lambda_alias.live`: `function_version = coalesce(var.alias_version, aws_lambda_function.this[0].version)`로 alias를 관리한다.

충돌: 릴리스가 코드와 alias를 바꾼 뒤 `terraform plan`을 돌리면, Terraform 값(예: 최초 ZIP, 최신 게시 버전)으로 되돌리려는 변경이 나온다. 반대로 Terraform apply가 릴리스 결과를 덮는다. 두 주체가 서로 되돌린다.

추천 1개: **릴리스 도구가 코드 버전과 alias `live`를 소유하고, Terraform은 역할·로그·API·권한 등 인프라만 소유한다.**

이유: 되돌리기가 즉시 되어야 한다. Terraform apply로 되돌리면 상태 접근과 긴 계획이 필요하고, plan 자격 증명이 릴리스 경로에 들어간다.

필요한 모듈 변경(다음 PR, 이번에는 하지 않음):

```hcl
resource "aws_lambda_function" "this" {
  # ...기존 설정 유지...
  lifecycle {
    ignore_changes = [s3_key, source_code_hash] # 코드 버전은 릴리스 도구 소유
  }
}

resource "aws_lambda_alias" "live" {
  # ...기존 설정 유지...
  lifecycle {
    ignore_changes = [function_version] # alias 포인터는 릴리스 도구 소유
  }
}
```

후속 상태(RPL-641, 2026-12-29 기준):
- 완료: `modules/product-lambda`의 `live` 별칭에 `ignore_changes = [function_version]`을 넣었다. 이제 Terraform apply는 배포 도구가 옮긴 별칭을 옛 버전이나 최신 버전으로 되돌리지 않는다. `alias_version`은 별칭을 처음 만들 때만 쓰인다(설명과 Finance·Carelog 루트 설명도 같이 고쳤다). 되돌리기는 릴리스 도구로 한다.
- 완료: 시험 `modules/product-lambda/tests/alias_ownership.tftest.hcl`을 추가했다. 생성 때 `alias_version`이 가리키는 버전, 미지정 때 최신 게시 버전을 확인하고, 별칭 블록에 `ignore_changes`가 있는지 블록 본문으로 검사한다. 실제 드리프트 재현(배포 뒤 apply)은 시험으로 보지 못한다(실계정 NOT_RUN).
- 아직 아님: `published_version` 출력이 최신 값을 보장하지 않는다는 설명. 제품 함수의 코드 필드(`s3_key`·`source_code_hash`)는 `ignore_changes`가 없어 배포 뒤 apply가 옛 코드 ZIP으로 되돌릴 수 있다. 이 항목은 Owner 결정 뒤 별도 PR로 한다(SnapStart 기본값과 함께 묶지 않는다).

숨은 비용: Terraform이 코드 드리프트를 더 이상 잡지 못한다. 현재 배포 상태의 근거는 S3 키, Lambda 버전 기록, 워크플로 로그로 옮겨간다. 감사 추적은 이 세 곳에서 확인해야 한다.

### 8.1 문서 허브(RPL-633)의 소유권 충돌 (추천 A를 이 변경으로 적용해 해결)

`environments/dev/document-hub/main.tf`에서 확인했다. 이 변경 전에는 Terraform이 두 별칭(`web`, `mcp`)의 버전을 `coalesce(var.<alias>_alias_version, 최신 게시 버전)`으로 관리했고, 함수 코드도 `s3_key`·`source_code_hash`로 관리했다. 릴리스 도구가 별칭을 옮기면 다음 `terraform plan`이 변수 값(없으면 최신 게시 버전)으로 되돌리려 했다. finance·carelog도 같은 충돌이며 8절이 이미 같은 결론을 낸다. 이번 변경으로 `ignore_changes`를 두어 Terraform이 별칭 버전과 함수 코드를 되돌리지 않게 했다(Owner 결정 대상이었던 추천 A).

- 주석: `main.tf`의 별칭 주석은 "두 별칭이 각자 되돌아간다"에서 "릴리스 도구가 두 별칭을 함께 옮기고 함께 되돌린다"로 고쳤다. 도구는 두 별칭을 함께 옮기고 함께 되돌린다.

추천 A: 릴리스 도구가 코드 버전과 두 별칭을 소유한다. Terraform은 별칭에 `ignore_changes = [function_version]`, 함수에 `ignore_changes = [s3_key, source_code_hash]`를 둔다. 되돌리기가 즉시 된다. 숨은 비용: `*_alias_version` 변수는 최초 생성 때만 의미가 있고, 현재 배포 상태의 근거는 S3 키·게시 버전·워크플로 로그로 옮겨간다.
- 선택지 B: Terraform이 계속 소유하고 릴리스 도구는 쓰지 않는다. 버전 변경은 변수 PR과 apply로 한다. 되돌리기가 느려지고, 릴리스 경로에 plan 자격 증명이 들어간다.

### 8.2 문서 허브 절 (RPL-633, 기본 꺼짐)

- 함수 `dev-platform-document-hub`, 호출 저장소 `ranikun-labs/platform-services`, 별칭 `web` 다음 `mcp`(같은 버전으로 함께 이동).
- 함수 ARN: `arn:aws:lambda:<리전>:<계정>:function:dev-platform-document-hub`. 별칭 권한 자원에 이 함수 ARN을 더한 것이 이 절의 권한 변경이다(계정 번호는 적지 않는다).
- 데이터베이스가 없다. `lib.sh`에서 `PRODUCT_HAS_DB=no`로 선언했고, 마이그레이션 입력(`migration_path_regex`, `db_applied_sha*`)이 하나라도 있으면 멈춘다. 빈 값은 "해당 없음"으로 안내하며 `::warning`을 내지 않는다.
- 두 별칭이 처음부터 다른 버전이면 쓰기 전에 멈춘다. 릴리스 중 두 번째 별칭이 실패하면 이미 옮긴 별칭을 이전 버전으로 되돌리고 실패로 끝낸다(`deploy_state=reverted`). 결과를 모르는 별칭(쓰기는 오류였지만 실제로 옮겨졌을 수 있는 별칭)도 되돌리기 대상이다. 다만 이번 실행이 게시한 버전일 때만 되돌리고, 다른 실행이 옮긴 버전은 건드리지 않는다. 마지막에 모든 별칭을 다시 읽어 전부 이전 버전일 때만 `reverted`(exit 1)로 기록한다. 하나라도 다르거나 못 읽으면 별칭별 상태를 출력하고 exit 2로 끝내며 `reverted`를 기록하지 않는다.
- 되돌리기(`mode=rollback`)는 두 별칭을 같은 게시 버전으로 옮긴다. 시작 버전이 다르면 추측하지 않고 멈춘다.
- 아직 없음, Owner 승인 필요(이번 변경에서 만들지 않았다). 계정 번호와 실제 값은 적지 않는다(예시는 111122223333):
  - `platform-services` 저장소의 변수(저장소 수준): `DEV_LAMBDA_RELEASE_ENABLED`(켜기 전 미설정), `DEV_LAMBDA_ARTIFACT_BUCKET`, `DEV_AWS_ACCOUNT_ID`, `AWS_REGION`(기존 값 재사용), `DEV_LAMBDA_RELEASER_ROLE_ARN`은 옛 환경 `dev-lambda-<제품>`의 환경 변수다(전환 전 ffa9bed3 호출에만 필요, 저장소 변수 아님).
  - environment `dev-lambda`(platform-services 저장소, 전환 뒤 사용): 승인자 0명, 관리자 우회 금지, 배포 브랜치 `dev`만 허용. 옛 `dev-lambda-document-hub`(필수 검토자)는 전환 뒤 더 쓰지 않는다. 주의: 문서 허브가 `dev-lambda`로 옮기면 배포마다 받던 Owner 환경 승인이 없어진다. 이 점을 Owner가 확인했다고 쓰지 않는다(별도 Owner 결정 대상).
  - 신뢰 정책(5.1절과 같은 조건, 제품만 바꾼다): `token.actions.githubusercontent.com:sub` = `repo:ranikun-labs@<소유자 ID>/platform-services@<저장소 ID>:environment:dev-lambda`(전환 뒤 값; 옛 값은 `environment:dev-lambda-document-hub`), `job_workflow_ref` = `ranikun-labs/platform-infra/.github/workflows/dev-lambda-release.yml@<40자리 커밋>`, `aud` = `sts.amazonaws.com`. 와일드카드 없음.
  - S3 접두사: 버킷의 `dev-lambda/document-hub/` 아래만 쓰기·읽기·목록(목록은 접두사 조건). 삭제 권한 없음.
  - 릴리스 역할 권한(정확한 ARN, 와일드카드 없음): `lambda:UpdateFunctionCode`, `lambda:PublishVersion`, `lambda:GetFunction`, `lambda:GetFunctionConfiguration`, 그리고 함수 `dev-platform-document-hub`의 별칭 `web`과 `mcp`에 대한 `lambda:GetAlias`, `lambda:UpdateAlias`.
  - 8.1의 Terraform 소유권 결정.
- 별칭이 갈렸을 때 사람이 복구하는 순서(자동 되돌리기가 실패해 exit 2가 나온 경우):
  1. 실행 로그의 `alias web is at N`, `alias mcp is at N` 줄을 확인한다. `version unknown`이면 읽기 권한으로 `aws lambda get-alias`를 한 번 실행해 현재 버전을 본다.
  2. `deploy_state`는 `reverted`가 아니다. 배포로도 되돌림으로도 보고하지 않는다.
  3. 두 별칭이 같은 게시 버전이면(시작 버전이 같을 때만 되돌리기가 실행된다) Owner가 목표 버전을 정해 `mode=rollback`을 한 번 실행한다.
  4. 두 별칭이 다르면 자동 도구는 추측하지 않고 멈춘다. Owner 승인 아래 사람이 `aws lambda update-alias`로 두 별칭을 같은 게시 버전으로 맞춘 뒤 3을 한다. 맞추는 명령은 별칭별로 RevisionId를 먼저 읽어 넣는다.
  5. 복구 뒤 `aws lambda get-alias`로 두 별칭과 `get-function-configuration --qualifier`의 `State`를 확인하고 결과를 기록한다.
- 주의: environment 이름을 워크플로가 참조하므로, 설정 전에 호출하면 GitHub가 보호 규칙 없는 environment를 만들 수 있다. 호출 워크플로를 붙이기 전에 environment를 먼저 만들고 보호 규칙을 건다.

## 9. 시험 (이번 변경)

| 명령 | 목적 |
|---|---|
| `python3 -m unittest discover -s scripts/tests -p 'test_dev_lambda_release.py' -v` | 가짜 `aws`·`gh`·`curl`로 시험(새 제품의 경로·설정·공개 확인·되돌리기 보류·결과 상태 포함. RPL-647 가드 포함: 최신 커밋 건너뜀, 게시 뒤 최신 커밋 변경, `gh` 읽기 실패 멈춤, 마이그레이션 차단·허용·적용 SHA 불명, SSM 읽기 실패 멈춤, 같은 버전 재실행 = 이미 배포됨, 되돌리기만 `workflow_dispatch` 허용)(꺼짐 0회 호출, 해시 불일치 시 전환 없음, 확인 실패 시 되돌림, 되돌림 실패 표시, 허용 안 된 제품·저장소 거절, RevisionId 충돌 거절, 응답 본문 미출력 등) |
| `bash -n scripts/dev-lambda-release/*.sh` | 문법 |
| `python3 -c "import yaml; yaml.safe_load(open('.github/workflows/dev-lambda-release.yml'))"` | YAML 문법 |
| `python3 -m unittest discover -s .github/scripts -p 'test_plan_destroy_gate.py' -v` | DEV 규칙(`dev_files`)과 역할을 맡는 워크플로 목록에 새 워크플로를 넣고 기존 규칙을 그대로 통과 |

## 10. 보호 대상과 남은 주의점

- `.github/scripts/test_plan_destroy_gate.py`의 `role-to-assume:` 목록에 `.github/workflows/dev-lambda-release.yml`을 추가했다. 이는 OIDC 역할을 맡는 워크플로 목록을 넓히는 **보호 규칙 변경**이다. `.github/workflows/**`와 함께 Owner 확인 대상이다.
- 재사용 워크플로는 `.github/workflows/**`(신뢰 루트)에 속하므로 병합은 Owner 확인을 거친다.
- 워크플로는 `actions/download-artifact`를 쓰지 않는다. 저장소에서 검증된 고정 SHA를 찾지 못했기 때문이다. 대신 `gh run download`(같은 실행 안에서, `actions: read` 권한)로 받는다.
- `dev_files()`에도 새 워크플로를 넣어 기존 DEV 규칙(예: `secrets[` 금지)을 그대로 적용한다. 규칙은 완화하지 않았다.
- 비밀 값을 쓰지 않는다. 호출자가 넘길 토큰도 없다.

## 11. 아직 안 되는 일 (NOT_RUN 포함)

- 실제 AWS 조회·적용·배포: 하지 않았다(NOT_RUN, 금지 범위).
- 최신 커밋 검사는 `gh api`로 `dev` tip을 읽는다. 읽기와 alias 전환 사이에 새 push가 들어오면 그 사이는 막지 못한다(ECS와 같은 한계, 게시 버전은 남을 수 있다).
- 실제 GitHub Actions 실행: 이 변경을 push한 뒤 CI가 `scripts/tests`와 platform 행렬을 돌린다. 재사용 워크플로를 호출하는 실행은 아직 없다(NOT_RUN).
- `shellcheck`: 실행하지 않았다(NOT_RUN). `actionlint`는 CI의 platform 행렬이 실행한다.
- 상태 확인은 alias 버전, 코드 해시, `Active` 상태와, 제품별로 코드에서 근거를 찾은 읽기 전용 공개 확인 1~2개만 본다(12.3절). 확인 주소가 없는 제품은 `deployed_unverified`(실패)로 끝난다.
- Terraform 소유권 변경(8절), 제품 호출 워크플로, 역할·버킷·environment·secret 생성: 이번 변경에 없다.
- 비밀 값 전달 방식(`secret_delivery_ready`)은 여전히 Owner 게이트다. 이 절차는 비밀 값을 다루지 않는다.
- 동시 실행: 같은 제품은 워크플로 동시성 그룹으로 한 번에 한 실행만 한다. 다른 제품 저장소가 같은 함수를 바꾸는 경우는 막지 못한다(RevisionId가 충돌을 거절하는 것이 마지막 방어선이다).

## 12. 2026-12-28 추가: 제품 확장, 설정 비교, 공개 확인 (아직 켜지 않음)

이 절은 무엇이 실제로 가능한지, 무엇이 아직 아닌지를 구분한다. 여기 적힌 것은 코드와 시험(가짜 aws·gh·curl)으로 확인했고, 실제 AWS·GitHub·공개 주소에서는 아직 실행하지 않았다.

### 12.1 호출 입력 (호출 저장소 워크플로가 넘기는 값)

공개 Beta 이용자는 이 함수들의 공개 응답에 영향을 받는다. 배포는 DEV에 한정되지만 DEV 주소가 실제 이용자에게 열려 있다.

"새 제품"은 identity, devai-oauth, devai-mcp다.

| 입력 | 형식 | 필수 | 뜻 |
|---|---|---|---|
| `product` | `identity`, `devai-oauth`, `devai-mcp`, `finance`, `carelog`, `document-hub` | 예 | 허용 목록의 함수·별칭·공개 도메인·공개 확인을 고른다. 목록에 없으면 거절한다 |
| `mode` | `release` 또는 `rollback` | 아니오(기본 `release`) | 릴리스는 `push`(dev)만, 되돌리기는 `push` 또는 수동 `workflow_dispatch`(dev) |
| `test_sha` | 커밋 전체 SHA 40자리 | 릴리스 때 | 호출 저장소가 테스트한 커밋. 호출 실행의 `github.sha`와 같아야 한다 |
| `artifact_name` | 같은 실행의 아티팩트 이름 | 릴리스 때 | 패키지 ZIP 한 개가 든 아티팩트. devai-oauth·devai-mcp는 `manifest.txt`도 있어야 한다(아래) |
| `artifact_sha256` | 소문자 16진수 64자 | 릴리스 때 | 패키지 ZIP의 SHA-256 |
| `migration_path_regex` | 확장 정규식 | 새 제품은 필수(비우면 거절) | DB 변경 경로. finance·carelog에서 비우면 DB 게이트가 꺼지고 자동 되돌리기도 꺼진다. document-hub는 비워야 한다 |
| `db_applied_sha_ssm_parameter` | SSM 이름(`/...`) | 정규식을 넣으면 이 값이나 `db_applied_sha` 중 하나 | 확인된 DB 적용 SHA(우선) |
| `db_applied_sha` | 커밋 전체 SHA 40자리 | 위와 같음 | SSM을 쓰지 않을 때의 DB 적용 SHA |
| `db_or_format_change` | `true` 또는 `false` | 새 제품은 필수(비우면 거절). 나머지는 빈 값 = `false` | DB나 저장 형식이 바뀌면 `true`. 실패해도 자동으로 되돌리지 않는다. DynamoDB 항목 모양 변경은 경로로 알 수 없으므로 호출자가 적는다 |
| `release_confirm_config_diff` | `true` 또는 `false`(기본) | 릴리스 때, 설정이 다를 때만 | `$LATEST`와 `live` 버전의 설정이 다른 이유를 사람이 확인했다는 표시. `true`가 아니면 쓰기 전에 거절한다 |
| `rollback_version` | 게시된 숫자 버전 | 되돌리기 때 | `$LATEST`는 거절 |
| `rollback_confirm_config_diff` | `true` 또는 `false`(기본) | 되돌리기 때, 설정이 다를 때만 | 대상 버전과 현재 설정이 다를 때 사람이 확인했다는 표시 |

공개 API의 ID는 입력이 아니다. 도구가 제품별 공개 도메인에서 직접 찾는다(12.3절).

devai-oauth와 devai-mcp의 아티팩트에는 `manifest.txt`도 넣는다. oh-my-ai `scripts/deploy/build-lambda-zip.sh`의 표준 출력을 그대로 저장한 파일이다. 이 빌더는 비밀 파일 검사 외의 검사에 실패하면 ZIP을 남긴 채 실패한다. 그래서 ZIP이 있다는 것만으로는 진행하지 않는다.

- `head_sha`, `package_zip`, `package_sha256`, `package_bytes`가 한 번씩 있어야 한다. 빌더는 모든 검사를 통과한 뒤 마지막에만 이 네 줄을 낸다. 도구는 종료 코드를 직접 볼 수 없고, 이 네 줄을 종료 코드 0의 근거로 쓴다.
- `head_sha`는 `test_sha`, `package_sha256`은 ZIP의 실제 해시, `package_bytes`는 실제 크기와 같아야 한다. 하나라도 다르거나 파일이 없으면 AWS를 부르기 전에 멈춘다.
- 호출자는 빌더가 실패하면 그 단계에서 멈춰야 한다(`set -euo pipefail`). `BUILD_PACKAGE_SKIP_NPM=1`은 쓰지 않는다. 이 값으로 만든 ZIP은 의존성이 없지만 출력 네 줄로는 구분되지 않는다.

패키지 경로는 아티팩트 안의 `.zip` 파일 한 개(파일명은 `^[A-Za-z0-9._-]+\.zip$`)다. 함수 이름과 호출 저장소는 입력이 아니라 허용 목록(`config/dev-lambda-products.json`)이 정한다. 스위치는 호출 저장소 변수 `DEV_LAMBDA_RELEASE_ENABLED`이며 정확히 `true`일 때만 AWS를 부른다. 새 제품은 변수 `DEV_AWS_ACCOUNT_ID`도 경로 확인에 쓰며, 비어 있으면 거절한다.

호출 예시(값은 모두 자리표시자다. 실제 계정·ID·SHA를 적지 않는다):

```yaml
jobs:
  build:
    # ...ZIP을 만들고(oauth·mcp는 manifest.txt도) 아티팩트 <ARTIFACT_NAME>으로 올린다...
  release:
    needs: build
    permissions:
      contents: read
      actions: read
      id-token: write
    uses: ranikun-labs/platform-infra/.github/workflows/dev-lambda-release.yml@<승인된 커밋 SHA>
    with:
      product: <PRODUCT>                 # identity | devai-oauth | devai-mcp
      mode: release
      test_sha: ${{ github.sha }}
      artifact_name: <ARTIFACT_NAME>
      artifact_sha256: <PACKAGE_SHA256>  # 64자리 소문자 16진수
      migration_path_regex: <DB_PATH_REGEX>
      db_applied_sha_ssm_parameter: <SSM_NAME>
      db_or_format_change: <true|false>  # 배포마다 판단해 적는다
```

`uses:`의 ref는 승인된 커밋 SHA로 고정한다(5.1절 신뢰 정책과 같은 값).

### 12.2 결과 상태 (`outputs.deploy_state`)

| 상태 | 뜻 | 결론 | 종료 코드 |
|---|---|---|---|
| `deployed` | 별칭이 새 버전을 가리키고 공개 확인까지 통과했다 | 성공 | 0 |
| `already_deployed` | 같은 버전·같은 코드가 이미 별칭에 있고 공개 확인을 통과했다 | 성공(별칭 변경 없음) | 0 |
| `rolled_back` | 되돌리기 실행이 끝났다. 공개 응답은 확인하지 않는다 | 되돌리기 성공 | 0 |
| `already_at_target` | 되돌리기 대상이 이미 현재 버전이다 | 되돌리기 성공(변경 없음) | 0 |
| `superseded` | dev의 새 커밋이 테스트한 커밋의 후손이다. 이 실행은 별칭을 옮기지 않았다 | 건너뜀(배포 안 됨) | 0 |
| `blocked_db_migration` | DB 마이그레이션이 적용되지 않았을 수 있다. 쓰기 전에 멈췄다 | 실패 | 1 |
| `deployed_unverified` | 별칭은 새 버전을 가리키지만 공개 확인이 정의되지 않았거나, 응답을 받지 못했거나, 요청 제한(429)이 풀리지 않았다. 되돌리지 않았다 | 실패(사람 확인 필요) | 1 |
| `reverted` | 확인 실패 뒤 이전 버전으로 자동 되돌렸다 | 실패 | 1 |
| `failed_manual_required` | 함수 코드 갱신이나 별칭 변경을 시작한 뒤 멈췄다. 자동으로 되돌리지 않았거나, 되돌리기가 실패했거나, 중간 단계에서 실패·취소됐다. 사람이 함수·별칭·버전을 확인한다 | 실패(사람 확인 필요) | 1 또는 2, 취소는 130·143 |
| (빈 값) | 스위치 꺼짐 또는 쓰기 전 거절(별칭 없음, 경로 불일치, 설정 차이, 필수 입력 없음, 후손 아님 등). S3 업로드만 하고 멈춘 경우도 여기다. 함수와 별칭은 그대로이고, 남았을 수 있는 S3 키를 로그 알림에 적는다 | 배포 안 됨 | 0(스위치 꺼짐) 또는 1 |

`deployed`와 `already_deployed`만 배포 성공이다. 실행기 자체가 강제로 사라지면(예: 러너 중단) 상태를 남기지 못해 빈 값일 수 있다. 실행이 실패인데 상태가 비어 있으면 로그에서 어디까지 갔는지 확인한다.

### 12.3 제품별 공개 경로와 공개 확인

| 제품 | 함수 | 호출 저장소 | 별칭 | 고정된 공개 도메인 | 공개 확인 | 현재 |
|---|---|---|---|---|---|---|
| identity | `ranikun-platform-dev-identity` | `platform-services` | `live`만 옮긴다 | `api.devai.ranikunlabs.com` | 토큰 없는 `POST /api/v1/auth/dev-ai/consent/token`이 401과 `UNAUTHENTICATED` | 켜지 않음. 12.4절 순서 필요 |
| devai-oauth | `dev-platform-oauth` | `oh-my-ai` | `live` 없음 | `oauth.devai.ranikunlabs.com` | `GET /.well-known/oauth-authorization-server`가 200과 `issuer`, 파라미터 없는 `GET /disconnect/start`가 400과 `invalid_request` | 쓰기 전 거절. 12.5절 AWS 변경 전까지 불가 |
| devai-mcp | `dev-platform-mcp-resource` | `oh-my-ai` | `live` 없음 | `mcp.devai.ranikunlabs.com` | `POST /mcp`가 토큰 없이 401, 가짜 access token으로 401(둘 다 앱 오류 코드 `-32001`) | 쓰기 전 거절. 12.5절 AWS 변경 전까지 불가 |
| finance·carelog | 기존 | 기존 | 기존 | 확인 안 함 | 없음 | 배포해도 `deployed_unverified`(실패)로 끝난다. 의도된 동작이다. 근거 있는 확인 주소를 `lib.sh`에 추가하면 성공할 수 있다 |
| document-hub (RPL-647) | `dev-platform-document-hub` | `platform-services` | `web`, `mcp` (같은 버전) | 없음(도메인 확인 안 함) | 별칭 전환 뒤 `web` 별칭을 인증 없이 1회 호출(12.3.1절). **`mcp`는 보증하지 않는다** | 권한 `invoke_web_alias`를 Owner가 켜고 경계에도 같은 값을 줄 때만 확인된다. 그 전에는 `deployed_unverified`(실패) |

#### 12.3.1 문서 허브 web 별칭 확인 (RPL-647, 기본 꺼짐)

- 전환 뒤 `web` 별칭을 `lambda invoke`로 1회 부른다. 이벤트는 `GET /api/v1/document-hub/documents`이고 `Authorization` 헤더가 없다. 응답 본문은 임시 파일에만 두고 로그·요약에 쓰지 않으며 곧바로 지운다.
- 통과 조건: HTTP 401과 본문 `error=UNAUTHENTICATED`이고, 호출 응답의 `ExecutedVersion`이 방금 게시한 버전과 같다. 근거: `DocumentHubController.java`의 인증 판정이 데이터 접근(한도 DynamoDB) 전에 실행되고, `IdentityCurrentAccount.java`가 헤더가 없으면 Identity를 부르지 않고 거절한다.
- 확인 못 함(실패 아님, 되돌리지 않음, `deployed_unverified`): 호출 거부(권한 없음), 제한(동시 실행 0이면 429), 전달 오류.
- 확인 실패(기존 규칙을 따른다): 함수 오류, 다른 버전(`ExecutedVersion`이 다름), 401 외의 응답.
- **한계: `mcp` 별칭은 이 확인이 보증하지 않는다.** 버전 전환 전 버전 번호로 호출하는 방식은 불가능하다(핸들러가 별칭 `web`·`mcp`만 받는다, `DocumentHubLambdaHandler.java`의 `aliasOf`).
- 켜기 조건(Owner 승인 전 적용하지 않는다): (1) 문서 허브 동시 실행 상한을 1 이상으로 정한다(`reserved_concurrency`, Owner 값). (2) `environments/dev/release-iam`의 `document_hub_invoke_web_alias = true`와 `environments/dev/release-boundaries`의 같은 값을 함께 설정한다. 경계를 넓히지 않고 역할만 켜면 경계가 막는다. (3) 권한은 `web` 별칭 ARN 하나의 `lambda:InvokeFunction`뿐이다.

경로 확인(새 제품만, 읽기 전용, 첫 쓰기 전과 코드 갱신 직전 두 번):

1. 공개 도메인의 API 연결(mapping)을 모두 읽는다.
2. 연결된 API마다 모든 경로를 페이지 끝까지 읽고, 각 경로의 통합을 읽는다.
3. 이 함수를 부르는 통합이 하나 이상이고, 전부 계정·리전·함수·별칭 `live`까지 정확히 일치해야 한다. 한정자 없는 연결, `$LATEST`, 버전 번호, 다른 별칭, 다른 계정·리전은 거절한다.
4. 한정자 없는 함수 URL이 있으면 거절한다.
5. 하나라도 읽지 못하거나 대상을 알 수 없으면(예: 스테이지 변수) 거절한다.

identity의 다른 별칭 `document-hub`도 API 통합으로는 허용하지 않는다. Terraform에서 이 별칭은 문서 허브 역할이 직접 부르고(`environments/dev/identity-lambda/main.tf`), 이를 부르는 API 통합은 없다.

공개 확인 규칙:

- 정해진 답일 때만 통과한다. 다른 답이면 실패이고, 되돌려도 안전하다고 증명된 경우에만 자동으로 되돌린다(12.10절).
- 무응답, 429, 502, 503, 504만 최대 2번 다시 시도한다. 끝까지 무응답이거나 429면 `deployed_unverified`이고 되돌리지 않는다. 끝까지 5xx면 실패다.
- 섞여 나온 경우: 같은 확인에서 5xx가 한 번이라도 나온 뒤 429로 끝나면 실패다. 429 뒤에 다른 오류로 끝나도 실패다. 확인이 두 개면 하나라도 실패일 때 전체가 실패다. 5xx 뒤 무응답으로 끝나면 `deployed_unverified`다.
- 근거: identity는 platform-services `DevAiConsentBearerFilter.java:107`(401 `UNAUTHENTICATED`), OAuth는 `server/oauth/lambda-entry.mjs`, MCP는 `server/src/lambda.mjs:100-124`와 `server/oauth/verify-access.mjs:45-49`(oh-my-ai dev `e37e7001`).
- identity 확인이 쓰는 데이터는 IP 요청 제한 횟수뿐이다(`DevAiConsentHttpConfiguration.java:89-95`, `DynamoDevAiIpRateLimiter.java:66`). 토큰이 없으면 계정 조회 전에 거부하고(`DevAiAccessCheck.java:73-74`) 컨트롤러까지 가지 않는다(`DevAiConsentBearerFilter.java:105-111`).
- **이 확인은 로그인 성공이나, 해제한 토큰이 거부되는 것을 증명하지 않는다.** 같은 뜻의 영어 문장이 배포 성공 로그와 요약에도 나온다.
- 한계: 모든 확인은 옛 코드도 같은 답을 낸다. "새 버전이 응답했다"를 증명하지 않는다. 새 버전이라는 근거는 별칭 버전, 코드 해시, 경로 확인을 합친 것이다.
- MCP의 가짜 토큰 확인은 토큰 테이블을 한 번 읽는다. 쓰는 데이터는 없다(실패 횟수는 함수 메모리에만 있다). 저장소를 읽지 못하면 503이라 실패로 끝난다.
- OAuth의 `GET /disconnect/start`는 파라미터 없이 보내고 400과 `"error":"invalid_request"`만 통과로 본다.
  - 파라미터 검사가 저장보다 먼저라 쓰는 데이터가 없다(`server/oauth/disconnect-flow.mjs:50-57`, 저장은 그 뒤다). 유효한 파라미터를 넣으면 기록이 생기므로 넣지 않는다.
  - Origin 헤더도 보내지 않는다. 있으면 403이다(`server/oauth/lambda-entry.mjs:180-187`).
  - 503은 연결 해제 기능이 꺼졌거나 설정이 없다는 뜻이라 확인 실패다. 이 기능이 꺼져 있으면 OAuth 배포는 성공할 수 없다.
- 가짜 refresh token 거부는 배포 뒤에 확인하지 않는다. 데이터를 쓰지 않는다는 근거가 없다. **배포 전 oh-my-ai CI로만 본다.**
- 한계: identity 확인은 앱 설정 `platform.identity.dev-ai.consent-confirm.enabled=true`일 때만 정해진 답을 낸다. 꺼져 있으면 배포가 실패로 끝난다.

### 12.4 로그인 서버(identity) 첫 배포: 수동 관찰 후 자동

공개 로그인 서버의 현재 공개 버전은 `03ed85d8`이고 dev는 그보다 40커밋 넘게 앞서 있다(다른 세션 보고, 직접 확인 안 됨). 한 번에 자동으로 켜지 않는다.

**첫 사용 조건(identity, devai-oauth, devai-mcp 공통): 실계정 시험 종료 확인.** Owner의 실제 계정 시험이 끝났다고 Owner가 확인하기 전에는 스위치를 켜지 않는다. 시험 중에 코드가 바뀌면 시험 결과가 어느 버전의 것인지 알 수 없다. 도구는 이 조건을 검사하지 못하므로 사람이 지킨다.

1. 배포할 커밋과 패키지 해시를 적고, 게시 버전 설명(commit, package_sha256)을 미리 확인한다.
2. Owner가 지켜보는 상태에서 `DEV_LAMBDA_RELEASE_ENABLED=true`로 한 번만 실행한다. 실행 전 `aws lambda get-alias`로 `live`의 현재 버전을 기록한다.
3. 실행 로그의 요약(버전, 설명, 패키지 해시 일치), 경로 확인, 설정 비교, 공개 확인 결과를 기록한다. 공개 확인은 로그인 성공을 증명하지 않으므로 Owner가 실제 로그인을 한 번 확인한다.
4. 현재 `live` 버전은 이 도구가 게시하지 않아 커밋 기록이 없을 수 있다. 그러면 첫 배포는 실패해도 자동으로 되돌리지 않는다(12.10절). 되돌릴 버전 번호를 미리 적고, 문제가 있으면 `mode=rollback`으로 되돌린다.
5. 자동 실행은 첫 배포가 `deployed`로 끝나고 Owner가 자동 실행을 승인한 뒤에만 켠다.

### 12.5 OAuth·MCP: 별칭과 경로 전환이 먼저다 (AWS 변경, Owner 승인 필요)

현재 두 함수에는 별칭이 없고, 공개 API가 `$LATEST`를 부른다. 그래서 `update-function-code`는 곧바로 공개 반영이다. 도구는 이 상태를 쓰기 전에 거절한다. 아래 변경은 이 도구가 하지 않는다. 사람이 Owner 승인 후 AWS에서 한다.

| 단계 | 현재 | 변경 | 확인 | 되돌리기 |
|---|---|---|---|---|
| 1 | 별칭 없음 | 게시 버전 하나를 만들고 별칭 `live`를 만든다(버전·설정은 현재 `$LATEST`와 같아야 한다) | `get-alias --name live` 성공, 설정 지문 일치 | 별칭 삭제(공개 영향 없음, API는 아직 `$LATEST`) |
| 2 | API 통합이 `…function:<이름>/invocations`(`$LATEST`) | 통합 URI를 `…function:<이름>:live/invocations`로 바꾼다. 권한의 한정자도 `live`로 맞춘다 | 계정·리전·함수·`:live`까지 정확히 일치(12.3절 경로 확인과 같은 기준) | 통합 URI를 이전 값으로 되돌린다 |
| 3 | 확인 없음 | 공개 확인 주소로 읽기 요청(12.3절)을 보낸다 | 확인 주소 응답 | 2단계 되돌림 |

12.4절의 첫 사용 조건(실계정 시험 종료 확인)은 이 전환에도 적용한다. 이 전환이 끝나야 도구가 OAuth·MCP를 받는다. 2단계의 통합 변경은 Terraform이 관리하는 경로(`devai-api-domains.tf`, `devai-mcp-domain.tf`)라서, 같은 값을 Terraform 변수나 계획에도 맞춰야 한다. 순서는 12.8절.

### 12.6 IAM·environment 권한 (현재 없는 것 표시)

5.1절 역할 권한은 그대로 필요하다. 추가로 아래가 필요하다. 하나라도 없으면 새 제품의 릴리스는 쓰기 전에 거절된다. IAM에서 API Gateway 읽기 권한의 이름은 `apigateway:GET`이다(`apigatewayv2:*`가 아니다).

| 대상 | 권한 또는 설정 | 자원 | 현재 |
|---|---|---|---|
| 릴리스 역할(새 제품) | `apigateway:GET`: 도메인의 API 연결 읽기(`get-api-mappings`) | `arn:aws:apigateway:<리전>::/domainnames/<공개 도메인>/apimappings` | 없음 |
| 릴리스 역할(새 제품) | `apigateway:GET`: 경로 읽기(`get-routes`) | `arn:aws:apigateway:<리전>::/apis/<API ID>/routes` | 없음 |
| 릴리스 역할(새 제품) | `apigateway:GET`: 통합 읽기(`get-integration`) | `arn:aws:apigateway:<리전>::/apis/<API ID>/integrations/*` | 없음. 통합 ID는 바뀔 수 있어 끝만 와일드카드다. API는 고정한다 |
| 릴리스 역할(새 제품) | `lambda:GetFunctionUrlConfig` | 제품 함수 ARN | 없음 |
| 릴리스 역할 | `lambda:GetFunctionConfiguration` | 제품 함수 ARN(한정자 포함) | 5.1절에 있음 |
| 릴리스 역할 | 환경 변수가 고객 관리 키로 암호화된 함수면 `kms:Decrypt` | 그 키 ARN | 확인 안 됨. 없으면 설정 비교가 환경 오류로 거절된다 |
| 릴리스 역할 | `lambda:PublishVersion`, `lambda:UpdateAlias`, `lambda:GetAlias` | identity: `live`만. oauth·mcp: 별칭 생성 후 `live` | oauth·mcp 별칭 없음 |
| 신뢰 정책 | `sub` = `repo:<호출 저장소>:environment:dev-lambda` | 제품별 역할 한 개(환경은 저장소 공용) | identity(`platform-services`), oauth·mcp(`oh-my-ai`) 없음 |
| environment | 현재(전환 전): `dev-lambda-identity`, `dev-lambda-devai-oauth`, `dev-lambda-devai-mcp`. 전환 뒤: 저장소별 `dev-lambda` 하나를 공유. 두 경우 모두 필수 검토자 없음(추천), 배포 브랜치 `dev`만 |  호출 저장소마다 | 없음. 검토자 설정은 Owner 결정 |
| 호출 저장소 변수(저장소 수준) | `DEV_LAMBDA_RELEASE_ENABLED`(꺼짐), `DEV_LAMBDA_ARTIFACT_BUCKET`, `DEV_AWS_ACCOUNT_ID`, `AWS_REGION`. `DEV_LAMBDA_RELEASER_ROLE_ARN`은 옛 환경(`dev-lambda-<제품>`)의 환경 변수다(전환 전에만) | 저장소 / 옛 환경 | 확인 안 됨(켜기 전 필요) |

IAM Terraform은 이번에 만들지 않았다. 위 표가 필요한 권한의 목록이다. 자원 형식은 실제 역할로 아직 시험하지 않았다(NOT_RUN).

### 12.7 document_hub 별칭은 이 도구도 Terraform도 옮기지 않는다

- 근거: `environments/dev/identity-lambda/main.tf`의 `document-hub` 별칭은 앱이 이 이름으로 검사를 고르므로, 버전은 검사를 아는 빌드여야 한다. 이 조건을 Terraform이 검증하지 않는다.
- 배포 도구도 Terraform도 이 별칭을 옮기지 않는다(`ignore_changes`). 자동으로 옮기는 주체가 없다.
- `live`를 옮길 때마다 이 별칭도 옮길지 운영자가 확인한다. 옮기면 같은 버전으로 옮기고 허브 본인 확인을 1회 시험한다. 별칭 이동은 공통 인프라 담당, 시험은 제품 담당이다. 실행은 매번 Owner 승인을 받는다.
- 허브를 열기 전에 담당을 정한다(미결정이면 열지 않는다).
- 되돌릴 때는 허브 쓰기를 먼저 멈춘다. 되돌릴 버전에 허브 확인 코드가 있고 `PLATFORM_IDENTITY_DOCUMENTHUBACCOUNTCHECK_ENABLED`가 `true`일 때만 별칭도 되돌린다. 없으면 허브를 동시 실행 0으로 닫는다.
- 별칭은 손으로 만들지 않는다. 허브 확인 설정을 켜는 Terraform 적용에서 처음 만든다(12.8절 4번). 손으로 만들면 나중에 Terraform 생성과 충돌해 가져오기가 필요해진다.

### 12.8 Terraform 순서 (identity는 fix/RPL-633-identity-release-ownership에 넣었다)

1. 문서 허브의 Terraform 계획을 먼저 머지한다(별도 작업).
2. identity-lambda의 `ignore_changes`는 이 브랜치에 넣었다. 대상: `aws_lambda_function.identity`(`filename`, `s3_bucket`, `s3_key`, `source_code_hash`), `aws_lambda_alias.live`와 `aws_lambda_alias.document_hub`(`function_version`). 효과: Terraform은 코드를 배포하지 않고 별칭을 옮기지 않는다. 환경 변수·메모리·역할·동시 실행은 계속 Terraform이 관리한다. `tests/release_ownership.tftest.hcl`이 코드 필드 무시와 환경·메모리 변경 계획을 확인한다. 별칭 무시는 두 블록에 설정이 있는지만 `tests/release_ownership.tftest.hcl`의 소스 검사로 확인한다. 실제 동작(AWS에서 apply가 별칭을 옮기지 않는지)은 NOT_RUN이다.
3. 환경·메모리·역할을 바꾼 apply는 새 버전만 게시한다. `live`는 옛 설정을 계속 쓴다. 그래서 가입 닫기 같은 설정 변경은 `live` 이동 전에는 이용자에게 닿지 않는다. 배포 도구를 켜기 전의 반영 순서(Owner 승인):
   - a. `live` 버전과 RevisionId를 기록한다(`aws lambda get-alias --function-name <이름> --name live`).
   - b. apply한다. 새 버전만 게시되고 `live`는 옮겨지지 않는다.
   - c. 새 버전과 옛 `live`의 CodeSha256이 같은지 확인한다. 새 버전 번호는 `aws lambda list-versions-by-function --function-name <이름> --query 'Versions[].Version' --output text`에서 가장 큰 숫자다. CodeSha256은 `aws lambda get-function-configuration --function-name <이름> --qualifier <새 버전> --query CodeSha256 --output text`로 읽는다. 옛 `live`의 CodeSha256은 `--qualifier live`로 같은 방식으로 읽는다. `--query` 없이 실행하지 않는다(환경 변수 값이 출력된다). 다르면 이동하지 않고 중지한다(코드가 바뀌었다). 가입을 닫는 중이었다면 가입은 아직 열려 있으므로 마지막 수단의 승인을 이때 함께 요청한다(e2e 10절).
   - d. `aws lambda update-alias --function-name <이름> --name live --function-version <새 버전> --revision-id <a에서 기록한 값>`을 1회 실행한다.
   - e. `live` 설정과 로그인을 확인한다. 실패하면 `get-alias`로 현재 RevisionId를 다시 읽고, `live`가 방금 옮긴 새 버전을 가리키는지 확인한 뒤, 기록한 이전 버전으로 1회 되돌린다. 이동 전에 기록한 RevisionId는 이동 뒤에 쓸 수 없다. 되돌리면 가입이 다시 열릴 수 있으므로 e2e 10절의 마지막 수단을 함께 본다.
   - IAM이 함께 바뀌면 옛 권한을 둔 채 새 권한을 먼저 더하고, `live`를 옮긴 뒤 옛 권한을 뺀다.
4. `document-hub` 별칭은 로그인 서버 배포(3번 d·e)를 끝내고, 새로 읽은 plan에서 코드와 `live` 변경이 0임을 확인한 뒤, 허브 확인 설정을 켜는 Terraform 적용에서 처음 만든다. 손으로 만들지 않는다.
   - 적용 전: 새로 읽은 plan에서 코드와 `live` 변경이 0이다. 게시될 코드는 입력 파일이 아니라 그때의 `$LATEST`이므로, `$LATEST`의 CodeSha256이 허브 확인을 포함한 빌드와 같은지 확인한다.
   - 적용 후: 별칭이 가리키는 버전의 CodeSha256과 허브 확인 설정을 확인한다. 다르면 허브를 열지 않는다.
   - 별칭의 첫 `function_version`이 그 적용에서 게시되는 새 버전을 가리키는지 `main.tf`의 `aws_lambda_alias.document_hub`(`one(aws_lambda_function.identity[*].version)`)로 확인한다. 아니면 고치지 말고 보고한다.
5. 로그인 서버 배포의 마지막 단계: `live` 이동과 로그인 확인 뒤 `document-hub` 별칭이 있으면 같은 버전으로 옮기고 허브 본인 확인을 1회 시험한다(12.7절). 이동은 공통 인프라 담당, 시험은 제품 담당이다.
6. 그 뒤에 12.4절의 첫 배포를 한다.
7. oauth·mcp의 API 통합 변경(12.5절 2단계)은 Terraform 변수와 함께 맞춘다.

### 12.9 확인되지 않은 것 (UNKNOWN)

- 공개 확인의 실제 응답: 실제 주소로 보내지 않았다. 답은 코드에서 읽은 것이다.
- identity의 `var.api_id`가 `api.devai.ranikunlabs.com` 뒤의 API인지: 코드 설명으로만 확인했다. 아니면 경로 확인이 거절한다.
- 토큰 클레임(5.1절 신뢰 정책): 실제 실행으로 확인하지 않았다.
- 실제 AWS 현재 상태(별칭, 설정, 통합, 함수 URL): 읽지 않았다.
- 읽기와 쓰기 사이의 변경: 최신 커밋(11절)과 마찬가지로, 마지막 경로 확인과 코드 갱신 사이에 경로가 바뀌면 막지 못한다.
- 경로 확인이 보지 않는 길: 다른 도메인, 이벤트 소스, 직접 호출, 자동 배포가 꺼진 스테이지의 옛 배포본.
- 되돌리기(`mode=rollback`)는 경로와 공개 응답을 확인하지 않는다. 공개 API가 별칭을 부르지 않으면 `rolled_back`이어도 공개 코드는 그대로일 수 있다.
- 다른 저장소가 같은 함수를 바꾸는 경우: 막지 못한다(RevisionId가 마지막 방어선).

### 12.10 자동으로 되돌리는 조건과 설정 비교

확인에 실패했을 때 자동으로 되돌리는 것은 아래가 모두 참일 때뿐이다. 하나라도 아니면 `failed_manual_required`로 멈춘다.

- `db_or_format_change`가 `true`가 아니다.
- DB가 있는 제품이면 `migration_path_regex`가 있고, 현재 `live` 버전의 커밋(버전 설명에 기록된 값)부터 이번 커밋까지 그 경로가 바뀌지 않았다. 커밋을 알 수 없으면 되돌리지 않는다. 그래서 finance·carelog는 정규식을 넣지 않으면 자동 되돌리기가 없다.
- 새 버전과 이전 버전의 설정이 같다.

설정 비교 항목: 환경 변수 이름과 값, 메모리, 제한 시간, 런타임, 핸들러, 역할, 아키텍처, 레이어, VPC, 임시 저장소, KMS 키, 추적, 실패 대상(DLQ), 파일 시스템, SnapStart, 로그 설정. 로그에는 다른 항목의 이름만 남고 값과 해시는 남지 않는다. 환경 변수를 읽지 못했다는 오류(`Environment.Error`)가 있으면 비교하지 않고 거절한다.

Terraform이 `$LATEST`의 설정을 바꾼 뒤 배포하는 순서:

1. 첫 실행은 쓰기 전에 거절되고 다른 항목의 이름이 로그에 남는다.
2. 사람이 그 항목이 의도한 Terraform 변경인지 확인한다.
3. `release_confirm_config_diff: 'true'`로 배포한다. 확인한 설정과 게시된 버전의 설정이 다르면 별칭을 옮기지 않는다.
4. 다음 배포 전에 값을 다시 `false`로 돌린다.

### 12.11 devai-mcp 예약 동시 실행 (Terraform 밖, 수동 관리)

- 현재 값: 10(2026-12-29 적용). 2026-12-28 08:35Z에 Owner 승인으로 AWS에서 2에서 5로 직접 바꿨고, 2026-12-29에 5에서 10으로 올렸다.
- 관리 위치: Terraform에는 없다. `dev-platform-mcp-resource`는 Terraform 자원이 아니며, 이 저장소의 배포 도구도 예약 동시 실행을 바꾸지 않는다. 그래서 Terraform apply와 일반 배포는 값을 되돌리지 않는다. 예외: oh-my-ai의 `server/deploy/lambda-pilot.sh`를 이 함수 이름으로 실행하면 stop은 0으로, resume은 2로 바꾼다(`RESERVED_CONCURRENCY=2`). 함수를 새로 만드는 deploy도 2로 시작한다. resume이나 새로 만들기 뒤에는 값을 확인하고, 필요하면 아래 명령으로 다시 10으로 맞춘다. 재개할 때는 resume 명령에 `--reserved-concurrency 10`을 붙인다. 환경 변수 `RESERVED_CONCURRENCY`는 스크립트가 2로 덮어쓰므로 쓰지 않는다(스크립트 원본은 oh-my-ai 저장소).
- 바꾸는 절차(Owner 승인 후 관리자가 AWS에서 한 번 실행): `aws lambda put-function-concurrency --function-name dev-platform-mcp-resource --reserved-concurrent-executions <N>`, 확인은 `aws lambda get-function-concurrency --function-name dev-platform-mcp-resource`.
- 되돌리는 값: 5(10 적용 직전 값). 같은 명령에 `--reserved-concurrent-executions 5`를 넣는다. 2는 그보다 앞선 과거 값이다. 0으로 두면 MCP 호출이 모두 막히므로 긴급 차단에만 쓴다. 긴급 차단을 풀 때는 아래 확인 명령으로 10인지 본다.
- Terraform으로 넘길 때: 기존 함수를 import하고 `reserved_concurrent_executions`를 그때의 AWS 값과 같게 적는다. plan에 이 값의 변경이 없는지 확인한 뒤 적용한다.
- 확인하지 않은 것(UNKNOWN): 계정의 미예약 동시 실행 풀 여유. 이 저장소에서 확인하지 않았다.

### 12.12 새 Lambda 추가 절차와 DEV 배포 환경 (RPL-647 C안)

결정(Owner 승인): 저장소마다 DEV 배포 environment `dev-lambda` 하나를 쓰고, 함수마다 역할 `dev-lambda-release-<제품>`을 둔다. 함수 권한은 역할별로 따로 제한한다.

- 역할 주소: 워크플로가 `arn:aws:iam::<DEV_AWS_ACCOUNT_ID>:role/dev-lambda-release-<제품>`으로 만든다. 제품 이름은 게이트의 허용 목록을 통과한 뒤에만 쓰인다.
- 역할 신뢰: `sub`는 `environment:dev-lambda`, `job_workflow_ref`는 제품별로 정한다(`job_workflow_ref_by_product`). 한 제품의 도구 버전을 올려도 다른 제품 역할은 바뀌지 않는다.
- 함수 실행 설정(SSM 파라미터)과 GitHub 배포 환경은 다른 것이다. 실행 비밀값은 GitHub 환경에 넣지 않는다.

| 순서 | 담당 | 내용 | Owner 승인 |
|---|---|---|---|
| 1 | 제품 저장소 담당 | 호출 워크플로(배포·되돌리기)를 dev 브랜치에서 `uses:`로 호출, `DEV_AWS_ACCOUNT_ID`·`AWS_REGION` 변수 확인 | 병합 |
| 2 | 공통 인프라 담당 | 함수 허용 목록(`config/dev-lambda-products.json`)에 제품 한 줄, 역할 목록(`release-iam`)과 상한(`release-boundaries`)에 제품 한 항목, 필요하면 `job_workflow_ref_by_product` | 한 번에 묶은 AWS 계획 승인 |
| 3 | 공통 인프라 담당 | 상한 계획 → 역할 계획 → 적용(순서 고정) | 위 승인에 포함 |
| 4 | 공통 인프라 담당 | 저장소 `dev-lambda` 환경이 있는지 확인(없으면 GitHub 설정 세션이 만든다) | GitHub 설정 승인 1회 |

한계(알려진 것):
- 호출 파일 검사(`github.workflow_ref`)는 게이트에 넣었다. 공식 문서 "Reusing workflow configurations"는 재사용 워크플로가 호출되면 `github` 컨텍스트가 호출자 워크플로와 연결된다고 명시한다. 실제 실행 확인은 아직 NOT_RUN이다(한 번의 실제 배포로 확인해야 한다). 이 검사는 실수를 막는 장치다. dev에 병합할 수 있는 사람이 허용 파일 목록 자체를 바꾸는 것은 막지 못한다. 한계: 롤백 파일은 입력으로 제품을 고르므로 OAuth·MCP 두 제품을 파일 수준에서 나누지 못한다. OAuth·MCP 자동 배포 파일이 나뉘는 이유는 파일 자체에 제품이 고정돼 있어서다(호출 입력으로 고르지 않는다).
- `dev-lambda` 환경은 같은 저장소의 모든 제품이 공유한다. 승인자 0명, 관리자 우회 금지, 배포 브랜치 `dev`만 허용은 PR 227(`feat/RPL-647-dev-lambda-github-environment`)이 코드로 정의하고 dev에 병합돼 있다. 이것은 코드 반영이며, 실제 GitHub 환경 적용은 별도 Owner 승인 단계다.
- 환경이 없으면 GitHub이 보호 없이 자동으로 만든다. 그래서 호출 저장소의 고정 버전을 올리기 전에 환경을 먼저 만든다(아래 병합 순서).

남는 위험 (환경 공유 이후):

| 위험 | 실제로 막는 것 | 남는 것 |
|---|---|---|
| 환경 공유만으로 함수가 격리되지 않는다 | 역할 신뢰 조건과 함수별 권한 상한은 제품마다 다르다 | 같은 환경을 쓰는 제품 역할들은 환경 승인 경계를 공유한다 |
| 새 파일·다른 저장소·다른 브랜치 | 허용 목록, dev 브랜치 조건, 신뢰 정책의 `sub`·`job_workflow_ref`가 막는다 | 허용 목록에 있는 파일을 dev에 병합할 수 있는 사람은 그 파일로 배포할 수 있다 |
| oh-my-ai의 OAuth와 MCP 허용 파일 | 자동 배포 파일은 파일에 제품이 고정돼 있다 | 롤백 파일은 입력으로 제품을 고르므로 두 제품을 파일 수준에서 나누지 못한다 |
| 문서 허브 배포별 Owner 승인 | 승인자 0명으로 제거된다 | dev 병합이 마지막 관문이 된다 |


병합 순서 (전환 절차, 스위치는 끈 상태에서 시작):
1. PR 227 병합과 main 반영(환경 정의 코드). 호출 저장소에 영향이 없다.
2. `dev-lambda` 환경 적용과 보호 확인(platform-services, oh-my-ai). 승인자 0명, 관리자 우회 금지, 배포 브랜치 `dev` 제한이 실제로 설정됐는지 확인한다. Owner 승인 1회.
3. 이 저장소(platform-infra) 병합. 병합 커밋 SHA를 확정한다.
4. 스위치를 끈 채 권한 상한(release-boundaries)과 역할(release-iam)을 3번의 SHA로 적용한다(순서 고정). 역할 신뢰의 `sub`는 `environment:dev-lambda`를 요구한다.
5. 같은 시간대에 호출 저장소의 고정 버전을 3번 SHA로 바꾼다. 현재는 호출 파일이 ffa9bed3에 고정돼 있고 스위치는 꺼져 있다.
6. 스위치(`DEV_LAMBDA_RELEASE_ENABLED`)를 켠다. Owner 결정.

4번과 5번 사이는 짧게 한다. 이 구간에는 옛 고정 버전 호출이 `dev-lambda-<제품>`으로 인증하려다 실패하므로, 문서 허브 배포와 되돌리기가 실패할 수 있다. 실패하면 역할 신뢰를 옛 값으로 되돌려야 한다.

위험한 순서: 5번(호출 고정 버전 변경)을 2번(환경 적용)보다 먼저 하고 스위치까지 켜면, `dev-lambda`가 보호 없이 자동 생성된 채 배포가 실행될 수 있다. 3번(이 PR 병합)과 2번은 순서를 바꿔도 안전하다(호출 쪽은 ffa9bed3 고정, 스위치 꺼짐). 4번보다 먼저 5번을 하면 역할 인증이 실패한다(닫힌 실패, 배포는 안 된다). 역할 신뢰를 바꾸면 옛 고정 버전 호출은 실패하므로, 역할 적용과 호출 고정 버전 올리기는 같은 시간대에 한다.
적용 전 확인과 덮어쓰기 방지 (읽기 전용 조회만, 값은 출력하지 않는다):
- 같은 이름의 environment가 있는지 `gh api repos/<owner>/<repo>/environments/dev-lambda`로 본다. 있으면 보호 규칙과 배포 브랜치 정책을 읽고, 다르면 적용을 멈춘다. 없으면 만든다. 기존 environment는 지우거나 덮어쓰지 않는다.
- 변수는 `gh api --paginate 'repos/<owner>/<repo>/actions/variables?per_page=30' --jq '.variables[].name'`로 이름만 보고, 같은 이름이 있으면 값을 바꾸지 않는다(값이 맞는지만 확인, 값은 출력하지 않는다).
- 전환이 끝날 때까지 옛 환경(`dev-lambda-document-hub`, `dev-lambda-finance`, `dev-lambda-carelog`, `dev-lambda-identity`, `dev-lambda-devai-oauth`, `dev-lambda-devai-mcp`)은 지우지 않는다. 되돌리기에 필요하다.

멈출 수 있는 구간:
- 역할 신뢰 적용 뒤 ~ 호출 고정 버전 변경 전: 옛 고정 버전(ffa9bed3) 호출은 `dev-lambda-<제품>`으로 인증하므로 배포·되돌리기가 실패한다(닫힌 실패).
- 호출 고정 버전 변경 뒤 ~ 역할 적용 전: 새 고정 버전 호출이 `dev-lambda`로 인증하지 못해 실패한다.
- 문서 허브 배포와 되돌리기는 이 두 구간에서 실패할 수 있으므로, Product 시험 기간과 겹치지 않게 같은 시간대에 끝낸다.

되돌리는 순서 (옛 환경이 남아 있어야 한다. 한 시간대에 끝낸다):
1. 스위치(`DEV_LAMBDA_RELEASE_ENABLED`)를 끈다.
2. 옛 환경 `dev-lambda-<제품>`이 있고, 보호 설정이 맞는지 읽기로 확인한다(`gh api repos/<owner>/<repo>/environments/dev-lambda-<제품>`). 없으면 멈춘다. GitHub은 없는 환경을 보호 없이 자동으로 만들 수 있어 배포가 열릴 수 있다. 조회가 성공해도 통과가 아니다. 필수 검토자가 있고 배포 브랜치가 `dev`로만 제한돼 있어야 한다. 허용 브랜치 이름은 `gh api repos/<owner>/<repo>/environments/dev-lambda-<제품>/deployment-branch-policies --jq '.branch_policies[].name'`로 보고, 결과가 `dev` 하나여야 한다. 하나라도 없으면 멈춘다. 1단계 뒤 진행 중인 배포(실행 중 workflow run)가 없는지도 확인한다. 6단계 직전에 한 번 더 확인한다.
3. 역할 신뢰를 되돌린다. 이 적용은 켜진 모든 제품의 역할 신뢰를 함께 되돌린다. 한 제품만 되돌릴 수 없다. 1~2단계와 4~7단계를 켜진 모든 제품과 그 호출 저장소에 똑같이 한다. 역할 코드는 `295abe152843919ba0a02785b2a673736131fda2`(PR 231 병합 직전 dev 커밋)를 쓰고, `job_workflow_ref` 값만 `ffa9bed34fe34138038c3175a44ca75629a4c92f`(ffa9bed3) 커밋으로 넣는다. `ffa9bed3` 코드로 계획하면 문서 허브 별칭 권한이 빠지므로 쓰지 않는다. 계획에 신뢰 정책 말고 다른 변경이 있으면 멈춘다. 계획을 만든 뒤 승인을 받는다.
4. 호출 저장소의 고정 버전을 `ffa9bed3`으로 되돌린다(3단계와 같은 시간대).
5. 옛 환경 `dev-lambda-<제품>`에 `DEV_LAMBDA_RELEASER_ROLE_ARN` 환경 변수가 있는지 이름만 확인한다. 문서 허브는 환경 `dev-lambda-document-hub`의 환경 변수다: `gh api --paginate 'repos/<owner>/<repo>/environments/dev-lambda-document-hub/variables?per_page=30' --jq '.variables[].name'`. 저장소 변수로 새로 만들지 않는다. 없으면 멈춘다. 값은 출력하지 않는다.
6. Owner 결정으로 스위치(`DEV_LAMBDA_RELEASE_ENABLED`)를 다시 켠다. 문서 허브 전용 스위치는 없다(platform-services PR 260 병합 뒤 유효). 켜기 직전에 2단계 확인을 한 번 더 한다.
7. 배포와 되돌리기를 시험 1회 한다.
옛 environment는 되돌리기 가능 기간 동안 남겨 둔다.

되돌리기: 호출 고정 버전을 옛 커밋으로 되돌리면 옛 환경 이름을 쓰므로, 위 순서대로 역할 신뢰도 함께 되돌려야 한다.

### 12.13 새 Lambda 묶음 승인 절차 (제안, 실제로 해 본 적 없음: NOT_RUN)

상태: 설계 제안이다. 실제 AWS 적용을 한 번도 해 보지 않았다. 이 문서가 승인 권한을 만들지 않는다. 승인은 Owner의 별도 결정으로만 생긴다. 묶음 승인 자체는 한 번이다.

대상: 이미 등록된 저장소(호출 저장소)의 비공개 함수. 목표는 AWS 적용 승인 1회.

순서 (제안)
1. 코드 병합으로 신뢰할 workflow 커밋을 확정한다(`job_workflow_ref`에 들어갈 SHA). 새 제품이면 `job_workflow_ref_by_product`에 넣고, 그 검증 목록도 같은 코드 병합 때 늘린다.
2. 보관소가 있어야 한다. 없으면 묶음을 만들지 않는다. 보관소는 역할과 같은 루트라서, 먼저 따로 승인받아 만든 뒤 계획 3개를 만든다.
3. 계획은 배포 역할 상한, 배포 역할, 함수다. 함수 실행 역할 상한은 묶음에 넣지 않는다. 묶음을 만들기 전에 따로 승인받아 이미 있어야 한다. 함수 실행 역할 상한은 코드가 준비 중이다. 계획에는 이 제품의 자원만 있어야 한다. 같은 루트의 다른 변경이 보이면 묶음을 만들지 않는다. 첫 ZIP의 SHA-256을 고정한다.
4. Owner가 묶음 전체를 하나의 결정으로 승인한다. 승인 뒤에는 Owner가 확인한 저장 계획 파일만 적용한다.
5. 적용 순서: 상한 → 보관소 확인(읽기만) → ZIP → 함수 → 역할.
   - 각 적용 직전에 저장 계획 파일의 해시와 state의 serial·lineage를 대조한다(`docs/decisions/0003-terraform-execution-tiers.md` 4절). 다르거나, 승인 뒤 같은 루트에 다른 적용이 있었으면 멈추고 재승인을 받는다.
   - 단계마다 변경 0을 확인한 뒤 다음 단계로 간다.

묶음에 적을 것
- 계획 해시 3개, ZIP 해시
- 적용 순서와 단계별 예상 변경 수
- `secret_delivery_ready = true` 여부: Owner만 확정한다. AI는 계획을 만들 때만 값을 넣고, 묶음에 "Owner 확인 필요"와 근거(값을 읽는 코드 위치, 비밀 이름)를 적는다. Owner가 따로 확인하지 않으면 묶음 승인은 무효다. 값은 적지 않는다.
- 권한 변화 요약(추가되는 행동과 자원)
- 함수 계획이 만드는 전용 API와 경로는 묶음에 목록으로 적는다. 근거: `modules/product-lambda`는 제품별 HTTP API(`<name>-api`), `$default` 스테이지(자동 배포), 경로마다 `AWS_IAM` 인증, 경로마다 `live` 별칭에 대한 `lambda:InvokeFunction` 허용을 만든다. 공개 도메인과 Gateway 연결은 묶음에서 제외한다.
- 중단 조건

묶음에서 빼고 따로 승인 (상한 확대)
- 기존 제품의 상한 변경.
- 새 제품 상한에 공통 모듈 `dev-lambda-release-policy`의 행동·자원 형태 밖의 것을 넣는 것.
- 함수 실행 역할 상한(코드 준비 중)은 묶음에 넣지 않고 따로 승인받는다.

재승인이 필요한 경우
- 계획, ZIP, 신뢰 커밋, 입력값 중 하나가 바뀜
- 삭제나 교체, 또는 예상 밖 변경
- 일부만 적용되고 실패
- 단계 뒤 변경이 0이 아님
- 해시 또는 state serial·lineage가 다름

묶음에 포함하지 않는 것
- 기존 제품의 역할·신뢰·상한 변경
- 공개 주소 연결, Gateway 연결, 자동 배포 켜기, PROD, DB 변경, 새 저장소 등록
- 상한을 기존 형태보다 넓히는 변경

부분 적용 때
- 남기는 것: 적용된 단계, 남은 단계, 저장 계획 파일 해시, 적용 뒤 state serial. 자동으로 되돌리지 않고 멈춘다.
- 앞 단계(상한·ZIP)는 뒤 단계(함수·역할)가 실패해도 남는다. 되돌리기는 역할을 먼저 빼고 상한을 나중에 판단한다(runbook 9절). 보관소는 끌 수 없으므로 객체를 지우지 않는다.

첫 ZIP: 지금은 운영자가 직접 올린다(현재 수동 절차). 자동화 여부는 별도 결정이다.
