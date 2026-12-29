# DEV 문서 허브 쓰기 중단·재개 실행서 (RPL-633)

목적: DEV 문서 허브의 쓰기(저장·수정·삭제, 웹과 AI 쪽 생성)를 멈추고 다시 여는 순서를 정한다. 읽기는 계속 된다.
대상 코드: `environments/dev/document-hub`(환경 값·한도), `scripts/dev-lambda-release`(별칭 이동과 되돌리기), `docs/dev-lambda-release.md`(3절, 릴리스 문서(`docs/dev-lambda-release.md`) 8.2절, 12.10절).

상태: 이 실행서는 문서다. 이 변경에서 AWS를 호출하거나 적용하지 않았다. 아래 AWS·릴리스 명령은 실행하지 않았다(NOT_RUN). 소요 시간은 미측정(NOT_RUN)이다. 배포 도구는 아직 켜지 않았다(릴리스 문서(`docs/dev-lambda-release.md`) 8.2절의 선행 조건이 남아 있다).

## 0. 먼저 알아 둘 것

- 쓰기 스위치는 환경 값 `PLATFORM_DOCUMENT_HUB_WRITES`다. `paused`면 서버가 쓰기를 DynamoDB에 닿기 전에 거부하고 읽기는 된다(서버 커밋 7dcc99e5f3ccc558ab19f912b2ba76ecc07b592c 기준). 웹은 `503`과 `{"error":"WRITES_PAUSED"}`, AI(`mcp`)는 `{"error":"WRITES_PAUSED","ok":false}` 봉투로 답한다. AI 쪽의 HTTP 상태 코드는 이번에 확인하지 않았다(NOT_RUN).
- 서버 필수 값은 `PLATFORM_DOCUMENT_HUB_` 10개(한도 9개 + `PLATFORM_DOCUMENT_HUB_WRITES`)다. 서버는 여기에 더해 `PLATFORM_DOCUMENT_HUB_TABLE`과 `PLATFORM_DOCUMENT_HUB_IDENTITY_ALIAS_ARN`도 필수로 요구한다. 이 둘은 Terraform plan이 검사하지 않는다. 값은 운영자가 넘기는 `environment` 맵으로만 들어가며, 저장소에는 값이 없다.
- 값은 gitignore된 로컬 `terraform.tfvars` 또는 `TF_VAR_environment`로 넘긴다. plan의 검사(`variables.tf`, `tests/limits_env.tftest.hcl`)는 10개 이름, 형식, 상한, 관계, `WRITES`의 정확한 값(`enabled` 또는 `paused`, null 포함 거부)을 본다.
- 환경 값을 바꾸면 Terraform이 `$LATEST`를 바꾸고 새 게시 버전 하나를 만든다. 별칭(`web`, `mcp`)은 움직이지 않는다(`main.tf` 주석). `$LATEST`에는 실패해 되돌린 릴리스의 코드가 남아 있을 수도 있다. 그래서 별칭을 옮기기 전에 M1 확인을 반드시 한다(4절).
- Terraform은 함수의 `s3_bucket`, `s3_key`, `source_code_hash`를 최초 생성 뒤 무시한다(`ignore_changes`). 따라서 ZIP 변경은 Terraform으로 들어가지 않는다. ZIP은 릴리스 도구만 올린다(6절).
- 장애 시 빠른 차단으로 `reserved_concurrency = 0`을 쓸 수 있다. 이 방법은 읽기까지 막는다. 쓰기만 멈추려면 이 실행서의 절차를 쓴다.

## 1. 선행 조건 (모두 끝나기 전에는 이 실행서를 실행하지 않는다)

1. `scripts/dev-terraform`의 허용 루트에 `document-hub`가 없다(`case "$root"` 목록). PR 175가 병합돼 루트가 허용된 뒤에만 `scripts/dev-terraform` 명령이 돈다.
2. 호출 워크플로(`ranikun-labs/platform-services`), 저장소 변수 `DEV_LAMBDA_RELEASE_ENABLED`, 버킷 `DEV_LAMBDA_ARTIFACT_BUCKET`, 배포 역할 `DEV_LAMBDA_RELEASER_ROLE_ARN`(전환 전 ffa9bed3 호출에만 필요), environment(현재 운영 중: `dev-lambda-document-hub`, 필수 검토자. 전환 뒤: 저장소 공용 `dev-lambda`, 승인자 0명, 배포 브랜치 `dev`만), 신뢰 정책과 S3 접두사 권한은 릴리스 문서(`docs/dev-lambda-release.md`) 8.2절에 따라 Owner가 만든다. 이번 변경에서는 만들지 않았다.
3. 릴리스 도구의 초록 결과만으로 성공이라고 보지 않는다. 실행 결과의 `deploy_state`와 두 별칭의 버전을 직접 확인한다(5절, 7절). `deployed_unverified`, `failed_manual_required`, `reverted`, `superseded`는 성공이 아니다. 단 document-hub는 공개 확인 주소가 없어 `deployed_unverified`가 정상 결과일 수 있다. 이때는 5절의 해시·버전 대조로 판단한다.
4. Terraform 적용과 별칭 이동은 각각 별도 Owner 승인이 있어야 한다.

## 2. 경로 고르기

| 변경 | 경로 |
|---|---|
| 쓰기 중단·재개, 한도 변경 (ZIP 변경 없음) | 3·4절 |
| ZIP(함수 코드)도 바뀜, 함수가 아직 없음 (최초 생성) | 6.1절: ZIP과 값을 같은 Terraform 적용에 넣는다 |
| ZIP(함수 코드)도 바뀜, 함수가 이미 있음 | 6.2절: 환경 값을 먼저 적용하고, 새 ZIP은 릴리스 도구로 배포한다 |

## 3. 계획과 적용 (Terraform)

1. 로컬 `terraform.tfvars`(또는 `TF_VAR_environment`)에서 `PLATFORM_DOCUMENT_HUB_WRITES`를 `paused`(중단) 또는 `enabled`(재개)로 바꾼다. 나머지 값은 그대로 둔다. 값을 채팅·티켓·로그에 옮겨 적지 않는다.
2. 계획을 만든다. 적용은 하지 않는다.

```bash
scripts/dev-terraform plan document-hub /private/path/document-hub.tfplan
```

3. 저장된 계획을 확인한다. 아래가 모두 맞을 때만 다음 단계로 간다. 하나라도 어긋나면 멈춘다.
   - 변경은 `aws_lambda_function.document_hub[0]`의 `environment`뿐이다.
   - 삭제·교체가 0건이다.
   - 표, 역할, 정책, 로그 그룹, 경보, 별칭(`aws_lambda_alias.document_hub`)에 변경이 없다.
   - 계획에 변수 값이 찍혀 나오면 공유 로그에 붙이지 않는다.
4. Owner가 계획 파일과 표시된 SHA-256을 명시 승인한 뒤에만 적용한다.

```bash
scripts/dev-terraform apply document-hub /private/path/document-hub.tfplan REVIEWED_64_CHARACTER_SHA256
```

- 계획이 오래되어 Terraform이 거부하면 우회하지 않고 새 계획을 만들어 다시 한다.
- 적용하면 새 게시 버전 N이 생긴다. 별칭은 그대로다.

## 4. 별칭 이동 전 정지 조건 (M1) 과 이동

M1 (모든 중단·재개와 한도 변경에 적용): 별칭을 옮기기 전에 다음을 모두 확인한다.

1. 새 버전 N의 `CodeSha256`을 읽는다(함수 설정 조회, `fn_config`와 같은 읽기 방식, `--qualifier N`).
2. 현재 `web`이 가리키는 버전의 `CodeSha256`, 현재 `mcp`가 가리키는 버전의 `CodeSha256`을 읽는다.
3. 세 값이 모두 같아야 한다. 같지 않거나, 하나라도 읽지 못하면 아무 별칭도 옮기지 않고 멈춘 뒤 보고한다. (ZIP 변경이 없는 경우 N의 코드는 현재 살아 있는 코드와 같아야 한다. 다르면 `$LATEST`에 실패한 릴리스의 코드가 남은 것일 수 있다.)
4. 두 별칭의 시작 버전이 같은지 확인한다. 다르면 릴리스 도구가 거절한다(`rollback.sh`: "aliases do not point at the same version"). 이때는 릴리스 문서(`docs/dev-lambda-release.md`) 8.2절 "별칭이 갈렸을 때 사람이 복구하는 순서"를 따른다. 이 실행서로 임의로 맞추지 않는다.
5. 시작 버전과 두 별칭의 RevisionId를 실행 기록에 남긴다.

M1을 통과하면 되돌리기 모드로 두 별칭을 N으로 옮긴다.

- 워크플로: `ranikun-labs/platform-services`의 `dev-lambda-release.yml` 호출. `product=document-hub`, `mode=rollback`, `rollback_version=N`, `rollback_confirm_config_diff=true`.
- `rollback_confirm_config_diff=true`는 환경 값이 바뀌었다는 사실을 사람이 확인했다는 표시다. 확인 없이 실행하면 도구가 설정 차이(환경 값 포함)를 보고 멈춘다(`rollback.sh`의 설정 비교, `lib.sh`의 `CONFIG_FIELDS`).
- 환경 승인: 현재는 `dev-lambda-document-hub` environment의 필수 검토자가 승인해야 실행된다. 전환 뒤에는 승인자 0명이라 이 승인 단계가 없어진다(Owner 확인 전까지 확인했다고 쓰지 않는다).
- 도구는 `web`을 먼저 옮기고 `mcp`를 나중에 옮긴다. 두 번째가 실패하면 옮긴 별칭을 이전 버전으로 되돌리고 실패로 끝난다.

## 5. 이동 후 확인

- 실행 결과의 `deploy_state`가 `rolled_back` 또는 `already_at_target`인지 본다. 다른 값이면 성공이 아니다.
- 두 별칭을 읽어 모두 N이고, N의 `State`가 `Active`인지 확인한다.
- 그다음 6.3절의 쓰기 거부·읽기 허용 확인을 두 별칭 모두에서 한다.

공개 확인 주소가 없는 document-hub에서 `deploy_state=deployed_unverified`(실패 표시, exit 1)가 나오면 도구는 되돌리지 않은 상태다. 이 값은 `docs/dev-lambda-release.md`의 표와 12.3절에 따른 정상 결과일 수 있다. 다음 대조로 판단한다. 모든 조회 명령은 버전 번호와 해시·상태만 출력하게 한다(환경 값, 계정 번호, 비밀 출력 금지).

1. 별칭별 버전 번호를 각각 읽는다(출력은 버전 번호만). 예: `aws lambda get-alias --function-name <함수> --name web --query FunctionVersion --output text`, 같은 방식으로 `--name mcp`.
2. 두 별칭이 가리키는 버전의 `State`와 `CodeSha256`(base64)을 읽는다. 출력은 상태와 해시만. 예: `aws lambda get-function-configuration --function-name <함수> --qualifier <버전> --query '[State,CodeSha256]' --output text`
3. 배포한 ZIP의 해시를 도구와 같은 형식으로 계산한다. `CodeSha256`은 원시 SHA-256 다이제스트의 base64다(`scripts/dev-lambda-release/lib.sh`의 `hex_to_b64`). 예: `openssl dgst -sha256 -binary <zip> | openssl base64 -A` (macOS에서도 동작한다. `base64 -w0`은 쓰지 않는다)
4. 판단(이 절차의 정본, 6.2절 4단계도 같다):
   - 두 별칭이 같은 버전이고, 그 버전의 `State`가 `Active`이고, `CodeSha256`이 ZIP의 base64와 같으면 진행한다. 공개 확인 실패는 확인 주소가 없어서이므로 성공으로 쓰지 않고, 이 대조 결과를 Owner에게 보고한다.
   - 해시가 다르면 멈추고 보고한다. 되돌리기 목표는 Owner가 정한다. 목표는 릴리스 직전 버전이다. 릴리스 도구 로그의 `previous alias version recorded: <번호>` 값을 쓴다(`scripts/dev-lambda-release/release.sh`). 되돌리기는 `mode=rollback`, `rollback_version=<그 번호>`로 한다. 목표 버전의 설정이 살아 있는 버전과 다르면 `rollback.sh`가 멈추므로, 사람이 확인한 뒤에만 `rollback_confirm_config_diff=true`를 준다. 이때 4절 M1의 해시 일치 확인은 적용하지 않는다. 새 코드가 살아 있는 상태에서는 M1이 맞지 않기 때문이다.
   - 두 별칭의 버전이 서로 다르면 `rollback.sh`가 "aliases do not point at the same version"으로 거절한다(`scripts/dev-lambda-release/rollback.sh`). 이때는 `docs/dev-lambda-release.md` 8.2절 수동 복구를 따른다.
   - 하나라도 읽지 못하면 멈추고 보고한다. 별칭을 옮기지 않는다.

## 6. ZIP(함수 코드)도 바뀌는 경우 (M2)

### 6.1 최초 생성

- 함수가 아직 없다. `lambda_s3_bucket`, `lambda_s3_key`, `lambda_source_code_hash`(ZIP의 base64 SHA-256)와 환경 값을 같은 Terraform 적용에 넣는다. 이 적용은 함수를 처음 만든다.
- 새 ZIP과 이 값은 반드시 같은 적용에 들어가야 한다. 릴리스 도구는 `$LATEST`의 설정(Terraform 값)을 그대로 이어받는다. 필수 값이 없는 서버는 기동을 멈춘다.

### 6.2 함수가 이미 있는 경우

1. 환경 값만 Terraform으로 적용한다(3절, Owner 승인). 별칭은 그대로 둔다. 결과 버전 N은 옛 코드와 새 값의 조합이다.
2. N은 별칭으로 옮기지 않는다. 옛 코드에 새 값을 붙인 버전을 살아 있는 별칭에 연결하지 않는다.
3. 새 ZIP을 릴리스 도구로 배포한다: `mode=release`, `release_confirm_config_diff=true`(설정이 다르다는 사람의 확인). 릴리스 도구는 ZIP을 검사하고 `update-function-code`로 올린 뒤 새 버전 N+1을 게시하고 `web`, `mcp`를 차례로 옮긴다(3절 8~12단계).
4. 새 코드가 실제로 들어갔는지 5절의 대조(버전, State, CodeSha256 대 ZIP base64)로 확인한다. 두 별칭이 N+1을 가리키고 `Active`이고 해시가 같으면 진행한다. 해시가 다르면 멈추고 보고한다. 되돌리기 목표와 절차는 5절 4번과 같다(해시 불일치 때는 M1을 적용하지 않는다).
5. 5절과 6.3절 확인을 한다.
- `deploy_state=deployed_unverified`는 별칭이 새 버전을 가리키지만 공개 확인이 정의되지 않았거나 응답을 받지 못했다는 뜻이다. 도구는 되돌리지 않고 실패(exit 1)로 끝낸다. document-hub는 공개 확인 주소가 없어 이 값이 정상 결과일 수 있다(`docs/dev-lambda-release.md` 표·12.3절). 결과를 성공으로 보고하지 않고, 5절의 대조로 판단한다. 해시가 맞으면 진행하고 Owner에게 알린다. 해시가 다르면 멈추고 보고한다(되돌리기 목표는 Owner가 정하고 5절 4번 절차). 확인하지 못하면 멈춘다.
- ZIP이 바뀌지 않은 한도 변경은 6.2 대신 3·4절을 쓴다(M1 확인 뒤 별칭 이동).

### 6.3 쓰기 거부·읽기 허용 확인 (두 별칭 모두)

중단이 실제로 작동했다고 말하려면 두 별칭에서 모두 확인해야 한다. 한쪽만 확인하면 중단됨이라고 말하지 않는다.

| 별칭 | 호출 경로 | 쓰기 기대 | 읽기 기대 |
|---|---|---|---|
| `web` | API Gateway 경로 `/api/v1/document-hub`(플랫폼 루트 `document-hub-routes.tf`) | `503`, 본문 `{"error":"WRITES_PAUSED"}` | 정상 응답 |
| `mcp` | MCP 서버가 IAM으로 직접 호출 | 본문 `{"error":"WRITES_PAUSED","ok":false}` (HTTP 상태는 NOT_RUN) | 정상 응답 |

- 서버는 입력 형식, 인증, 횟수 제한을 `WRITES_PAUSED`보다 먼저 판정한다. 그래서 확인 요청은 형식이 맞고, 인증이 통과하고, 한도 안에 있어야 쓰기 거부가 나온다. 형식이 틀린 요청의 응답은 중단 확인이 아니다.
- DEV 테스트 계정을 쓰고, 실제 문서 내용을 쓰거나 지우지 않는다.
- 한쪽이라도 기대와 다르면 중단이 안 된 것이다. 보고하고 멈춘다.

## 7. 재개

1. `PLATFORM_DOCUMENT_HUB_WRITES`를 `enabled`로 바꾼다. 한도 값은 바꾸지 않는다(8절).
2. 3절(계획·Owner 승인 적용)과 4절(M1, 되돌리기 모드로 이동)을 같은 방식으로 한다.
3. 5절과 6.3절 확인을 두 별칭 모두에서 한다. 쓰기가 성공하고 읽기도 되는지 본다. 이 확인 전에는 재개됐다고 말하지 않는다.

## 8. 한도 값을 바꾸는 순서

- ZIP이 바뀌지 않으면 쓰기 중단과 같은 순서(3·4절)다.
- ZIP이 바뀌면 6.2절이다. 새 ZIP과 값은 같은 배포 흐름에 들어가야 한다.
- 한도를 낮출 때는 저장된 데이터가 새 한도를 넘는지 먼저 확인한다. 이 실행서로는 그 확인을 하지 않았다(UNKNOWN).

## 9. 배포 도구가 아직 켜지지 않은 동안 쓰기를 멈추는 방법

**이 절의 방식은 아직 승인되지 않았다.** Owner가 방식을 정하고 연습하기 전까지 실행하지 않는다.

- 릴리스 문서(`docs/dev-lambda-release.md`) 8.2절에는 이 상황의 절차가 없다. 릴리스 문서(`docs/dev-lambda-release.md`) 8.2절의 수동 `update-alias`는 별칭이 갈렸을 때 Owner 승인 아래 두 별칭을 맞추는 복구용이다. 정상 상태에서 사람이 쓰기 중단을 위해 별칭을 옮기는 절차는 문서에 없다.
- 따라서 이 절차는 승인되지 않았다. Owner가 방식을 정하기 전에는 실행하지 않는다.
- Owner에게 올릴 최소 조건(제안, 미승인): 3절 적용 승인, M1 확인 통과, 시작 버전과 두 RevisionId 기록, 한 별칭이 실패하면 먼저 옮긴 별칭을 원래 버전으로 되돌림, 두 별칭과 `State` 확인.
- 이 방법은 실행해 보지 않았다(NOT_RUN). 이용자에게 쓰기 중단을 열기 전에 한 번 연습해야 한다.

## 10. 실패 시 대응

- 계획 단계에서 거부되면 AWS는 바뀌지 않았다. 값을 고치고 3절부터 다시 한다.
- M1이 실패하면 별칭을 옮기지 않는다. 세 값과 읽은 결과를 보고한다.
- 별칭이 갈렸으면 릴리스 도구의 되돌리기가 거절하거나 멈춘다. 릴리스 문서(`docs/dev-lambda-release.md`) 8.2절 "별칭이 갈렸을 때 사람이 복구하는 순서"를 따른다(Owner 승인 아래).
- `deploy_state`가 `deployed_unverified`, `failed_manual_required`, `superseded`이면 성공으로 보지 않고 보고한다.
- 쓰기가 계속 열린 채 멈추면 그 상태를 그대로 보고한다. 긴급 차단이 필요하면 Owner 승인 아래 `reserved_concurrency = 0`을 쓸 수 있으나, 읽기도 함께 막힌다는 점을 알리고 쓴다.

## 11. 확인하지 않은 것 (NOT_RUN / UNKNOWN)

- AWS 계정에 대한 모든 명령(계획, 적용, 버전 조회, 별칭 이동, 실제 호출): NOT_RUN.
- 소요 시간: NOT_RUN(미측정).
- `mcp`의 HTTP 상태 코드, 응답 본문의 실제 모양, API Gateway 경로의 실제 동작: NOT_RUN.
- 9절 수동 방식의 실제 동작: NOT_RUN, 승인되지 않음.
- 한도를 낮출 때 기존 데이터와의 충돌 여부: UNKNOWN.
