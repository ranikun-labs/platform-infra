# DEV 문서 허브 쓰기 중단·재개 실행서 (RPL-633)

목적: DEV 문서 허브의 쓰기(저장·수정·삭제, 웹과 AI 쪽 생성)를 멈추고 다시 여는 순서를 정한다. 읽기는 계속 된다.
대상 코드: `environments/dev/document-hub`(환경 값·한도), `scripts/dev-lambda-release`(별칭 이동).

상태: 이 실행서는 문서다. 이 변경에서 AWS를 호출하거나 적용하지 않았다. 아래 AWS·릴리스 명령은 실행하지 않았다(NOT_RUN). 소요 시간은 미측정(NOT_RUN)이다.

## 0. 먼저 알아 둘 것

- 쓰기 스위치는 환경 값 `PLATFORM_DOCUMENT_HUB_WRITES`다. `paused`면 서버가 모든 쓰기를 DynamoDB에 닿기 전에 거부하고 `503`(오류 코드 `WRITES_PAUSED`)을 준다. 읽기는 된다(서버 `PausedWritesStore`, `DocumentHubController`, 서버 커밋 7dcc99e5f3ccc558ab19f912b2ba76ecc07b592c 기준).
- 값은 저장소에 없다. 운영자가 gitignore된 로컬 `terraform.tfvars` 또는 `TF_VAR_environment`로 `environment` 맵을 넘긴다. 맵에는 `PLATFORM_DOCUMENT_HUB_` 필수 10개(한도 9개 + `PLATFORM_DOCUMENT_HUB_WRITES`)가 있어야 한다. 빠지거나 틀리면 plan 단계에서 거부된다(`variables.tf`, `tests/limits_env.tftest.hcl`).
- 값을 바꾸면 Terraform이 함수 환경을 바꾸고 새 게시 버전 하나를 만든다. 별칭(`web`, `mcp`)은 움직이지 않는다(`main.tf` 주석). 별칭을 옮기는 일은 릴리스 도구만 한다.
- 장애 시 빠른 차단으로 `reserved_concurrency = 0`을 쓸 수 있다. 이 방법은 읽기까지 막는다. 쓰기만 멈추려면 이 실행서의 절차를 쓴다.
- 새 ZIP(함수 코드)과 이 환경 변수는 반드시 같은 적용에 들어가야 한다. 이유: 릴리스 도구는 `$LATEST`의 설정(Terraform이 관리하는 환경 값)을 그대로 이어받아 새 버전을 게시한다. 서버는 필수 값이 없으면 기동을 멈춘다. 그러므로 값이 없는 상태로 새 ZIP만 올리면 새 버전이 기동하지 못한다.
- 되돌릴 때도 같다. 옛 버전으로 되돌리면 그 버전의 ZIP과 환경 값이 함께 돌아간다. `rollback.sh`는 대상 버전의 설정이 현재 살아 있는 버전과 다르면 사람이 `rollback_confirm_config_diff=true`로 확인하기 전까지 멈춘다.

## 1. 쓰기 중단

1. 로컬 `terraform.tfvars`(또는 `TF_VAR_environment`)의 `PLATFORM_DOCUMENT_HUB_WRITES`를 `paused`로 바꾼다. 다른 9개 값은 그대로 둔다. 값을 채팅·티켓·로그에 옮겨 적지 않는다.
2. 계획을 만든다(Owner 승인 전이라도 계획까지는 할 수 있다. 적용은 하지 않는다).

```bash
scripts/dev-terraform plan document-hub /private/path/document-hub.tfplan
```

## 2. 저장된 계획 확인

계획 파일을 대상 루트 하나로만 보고, 아래 조건을 모두 만족할 때만 다음 단계로 간다. 하나라도 어긋나면 적용하지 않고 멈춘다.

- 변경은 `aws_lambda_function.document_hub[0]`의 `environment`뿐이다(함수 버전 1개가 새로 생긴다).
- 삭제(delete)·교체(replace)가 0건이다.
- 표(`aws_dynamodb_table.document_hub`), 역할, 정책, 로그 그룹, 경보, 별칭(`aws_lambda_alias.document_hub`)에 변경이 없다.
- 계획에 변수 값이 찍혀 나오면 공유 로그에 붙이지 않는다.

확인 명령은 운영 문서의 방식을 따른다(`docs/dev-terraform-operator.md`). 임시 데이터 디렉터리에 `init -backend=false -lockfile=readonly` 후 `show`를 실행하고 임시 디렉터리를 지운다.

## 3. 적용 (별도 Owner 승인 필수)

- 적용은 Owner가 계획 파일과 표시된 SHA-256을 명시 승인한 뒤에만 한다. 승인 없이는 적용하지 않는다.
- 적용 명령:

```bash
scripts/dev-terraform apply document-hub /private/path/document-hub.tfplan REVIEWED_64_CHARACTER_SHA256
```

- 계획 파일이 오래되어 Terraform이 거부하면 우회하지 않고 새 계획을 만들어 2단계부터 다시 한다.

## 4. 새 버전 확인

- 함수 `dev-platform-document-hub`에 새 게시 버전이 1개 생겼는지 본다. 이전 버전 번호보다 큰 숫자 버전이어야 한다.
- 확인 명령은 릴리스 문서(`docs/dev-lambda-release.md`의 별칭 확인 절)에 있는 읽기 명령을 쓴다. 이 실행서 작성 중에는 실행하지 않았다(NOT_RUN).
- 별칭 `web`과 `mcp`는 아직 옛 버전을 가리킨다. 이 단계에서 중단됐다고 말하지 않는다.

## 5. 별칭을 새 버전으로 옮김 (릴리스 도구 되돌리기 모드)

- 워크플로: `.github/workflows/dev-lambda-release.yml`을 호출하는 저장소(`ranikun-labs/platform-services`)에서 `product=document-hub`, `mode=rollback`, `rollback_version=<새 버전 번호>`, `rollback_confirm_config_diff=true`로 실행한다. `rollback_confirm_config_diff=true`는 환경 값이 바뀌었다는 사실을 사람이 확인했다는 표시다.
- 환경 승인: `dev-lambda-document-hub` environment의 필수 검토자가 승인해야 실행된다. 배포 브랜치는 `dev`다.
- 도구는 두 별칭이 같은 버전에서 시작하는지 먼저 본다. 시작 버전이 다르면 아무것도 바꾸지 않고 멈춘다. `web`을 옮긴 뒤 `mcp`가 실패하면 옮긴 별칭을 이전 버전으로 되돌린다.
- 문서 허브에는 DB가 없으므로 DB 게이트는 적용되지 않는다. 따라서 되돌리기는 자동으로 멈추지 않는다. 옛 버전이 현재 저장 형식과 맞는지는 승인자가 확인한다.

## 6. 쓰기 거부·읽기 허용 확인 (두 별칭 모두)

중단이 실제로 작동했다고 말하려면 두 별칭에서 모두 확인해야 한다. 한쪽만 확인하면 중단됨이 아니다.

| 별칭 | 호출 경로 | 쓰기 기대 | 읽기 기대 |
|---|---|---|---|
| `web` | API Gateway 경로 `/api/v1/document-hub`(플랫폼 루트 `document-hub-routes.tf`) | 503, 오류 코드 `WRITES_PAUSED` | 정상 응답 |
| `mcp` | MCP 서버가 IAM으로 직접 호출 | 503, 오류 코드 `WRITES_PAUSED` | 정상 응답 |

- 503과 `WRITES_PAUSED`는 서버 코드에서 확인한 값이다. 응답 본문의 정확한 모양과 실제 호출은 이 실행서 작성 중 확인하지 않았다(NOT_RUN).
- 확인에는 DEV 테스트 계정을 쓰고, 실제 문서 내용을 쓰거나 지우지 않는다. 쓰기 확인은 거부되는지만 본다.
- 한쪽이라도 503이 아니면 중단이 안 된 것이다. 보고하고 멈춘다.

## 7. 재개

1. `PLATFORM_DOCUMENT_HUB_WRITES`를 `enabled`로 바꾼다. 한도 값은 바꾸지 않는다(한도를 바꾸는 경우는 8절).
2. 1~4단계를 같은 방식으로 한다(계획 확인, Owner 승인 적용, 새 버전 확인).
3. 5단계로 두 별칭을 새 버전으로 옮긴다.
4. 6단계와 같은 방식으로 두 별칭을 확인한다. 쓰기가 성공하고 읽기도 되는지 본다. 이 확인 전에는 재개됐다고 말하지 않는다.

## 8. 한도 값을 바꾸는 순서

- 한도 9개 중 하나를 바꾸면 쓰기 중단과 같은 순서를 따른다(1 → 4 → 5 → 6).
- 한도를 낮출 때는 이미 저장된 데이터가 새 한도를 넘는지 먼저 확인한다. 이 실행서로는 그 확인을 하지 않았다(UNKNOWN).
- 새 ZIP이 필요한 한도 변경이면 ZIP과 값을 같은 적용에 넣는다(0절).

## 9. 실패 시 대응

- 계획 단계에서 거부되면 AWS는 바뀌지 않았다. 값을 고치고 1단계부터 다시 한다.
- 적용 뒤 별칭이 갈렸거나 두 번째 별칭이 실패하면 자동 되돌리기가 멈출 수 있다. 실행 로그의 `alias web is at N`, `alias mcp is at N` 줄을 확인하고 Owner가 목표 버전을 정해 되돌리기 모드를 한 번 실행한다. 임의로 여러 번 다시 실행하지 않는다.
- 이전 버전으로 되돌릴 때는 그 버전의 ZIP과 환경 값이 맞는지 먼저 확인한다(0절).
- 쓰기가 계속 열린 채 멈추면 그 상태를 그대로 보고한다. 긴급 차단이 필요하면 Owner 승인 아래 `reserved_concurrency = 0`을 쓸 수 있으나, 읽기도 함께 막힌다는 점을 알리고 쓴다.

## 10. 확인하지 않은 것 (NOT_RUN / UNKNOWN)

- AWS 계정에 대한 모든 명령(계획, 적용, 버전 조회, 별칭 이동, 실제 호출): NOT_RUN.
- 소요 시간: NOT_RUN(미측정).
- 응답 본문 형식과 API Gateway 경로의 실제 동작: NOT_RUN.
- 한도를 낮출 때 기존 데이터와의 충돌 여부: UNKNOWN.
