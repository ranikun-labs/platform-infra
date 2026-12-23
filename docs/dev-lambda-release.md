# 제품 Lambda DEV 릴리스 절차 (RPL-647, 기본 꺼짐)

목표: Finance·Carelog Lambda ZIP을 **검증된 파일로만** DEV에 올리고, 문제가 생기면 **이전 게시 버전으로 바로 되돌리는** 재사용 절차를 준비한다. 이번 변경은 절차와 시험까지다. 실제 배포·AWS 조회·설정 변경·비밀 변경은 하지 않았다.

현재 상태: 코드와 가짜 `aws` 시험만 있다. 기본값은 꺼짐이며, 켜기 전 "7. 켜기 전 필요한 것"이 모두 끝나야 한다. 어떤 제품 저장소도 아직 이 워크플로를 호출하지 않는다.

관련 문서: 모듈 구조와 경로 규칙은 `docs/product-lambda.md`(다른 작업 중이므로 이 문서에서는 링크만 한다). 기존 ECS 절차는 `docs/dev-release-pipeline.md`, 변경하지 않았다.

## 1. 구성 파일

| 경로 | 역할 |
|---|---|
| `.github/workflows/dev-lambda-release.yml` | 재사용 워크플로(`workflow_call`만). 게이트 → 제품 환경 승인 → OIDC → 릴리스 또는 되돌리기 |
| `scripts/dev-lambda-release/gate.sh` | 허용 목록·저장소·SHA·모드·스위치 검사. AWS 호출 0회 |
| `scripts/dev-lambda-release/lib.sh` | 공통 함수. 제품 허용 목록, ZIP 검사, alias 읽기·되돌리기 |
| `scripts/dev-lambda-release/release.sh` | 릴리스 본체 |
| `scripts/dev-lambda-release/rollback.sh` | 되돌리기 전용(지정한 게시 버전으로 alias만 전환) |
| `scripts/tests/test_dev_lambda_release.py` | 가짜 `aws`로 시험. 기존 CI의 platform 행렬이 `scripts/tests`를 자동 실행하므로 CI 워크플로는 고치지 않았다 |

허용 목록(고정, `lib.sh`):

| 제품 | 함수 이름 | 호출 저장소 |
|---|---|---|
| finance | `ranikun-finance-dev-lambda` | `ranikun-labs/finance-harness-be` |
| carelog | `ranikun-carelog-dev-lambda` | `ranikun-labs/carelog-be` |

## 2. 꺼짐 기본값

- 호출 저장소의 변수 `DEV_LAMBDA_RELEASE_ENABLED`가 정확히 `true`가 아니면 `gate` 작업이 `OFF`로 끝난다. 릴리스·되돌리기 작업은 실행되지 않고, OIDC 토큰도 요청하지 않는다.
- `release.sh`와 `rollback.sh`도 같은 값을 다시 확인한다. 꺼짐이면 `aws`를 한 번도 호출하지 않고 0으로 끝낸다(시험으로 확인).

## 3. 릴리스 순서

호출자는 같은 실행(run) 안에서 ZIP을 아티팩트로 올린 뒤 이 워크플로를 호출한다. 입력은 `product`, `mode=release`, `test_sha`(호출자 커밋 전체 SHA), `artifact_name`, `artifact_sha256`(ZIP의 SHA-256 소문자 hex 64자)다.

1. 게이트: 스위치, 모드, 제품 허용 목록, 호출 저장소, `test_sha == github.sha`를 확인한다. 실패하면 OIDC 전에 멈춘다.
2. 환경 승인: 작업이 `dev-lambda-<제품>` environment에 묶인다. 필수 검토자는 environment 설정에서 정한다.
3. OIDC: 릴리스 역할을 맡는다(허용 계정 한정).
4. 아티팩트 수신: 같은 실행의 아티팩트 한 개(파일 한 개, `.zip`)만 받는다.
5. ZIP 검사: SHA-256이 입력과 같은지, ZIP 구조가 맞는지, 압축 해제 크기 합계가 250 MiB 이하인지 본다. 하나라도 틀리면 S3에 올리지 않는다.
6. S3: `dev-lambda/<제품>/<커밋 SHA>/<SHA-256>.zip` 불변 키에 보관한다. 같은 키가 이미 있으면 해시 메타데이터가 같을 때만 재사용하고, 다르면 덮어쓰지 않고 실패한다. 버킷 버저닝이 꺼져 있으면 실패한다(고정 객체 버전이 필요하다). 업로드에는 S3 체크섬(SHA-256)을 함께 보낸다.
7. 이전 버전 기록: 현재 alias `live`의 버전(예: 5)을 되돌리기 목표로 기록한다. 숫자 게시 버전이 아니면(예: `$LATEST`) 여기서 멈춘다.
8. 코드 갱신: 함수의 `RevisionId`를 조건으로 `update-function-code`를 고정 S3 객체 버전으로 실행한다. 상태가 `Successful`이 될 때까지 기다린다.
9. 해시 확인: `CodeSha256`이 ZIP의 SHA-256(base64)과 같아야 한다. 다르면 게시하지 않는다.
10. 게시: `publish-version`에 `--code-sha256`과 `RevisionId`를 함께 넘긴다. 새 버전의 해시를 다시 확인한다.
11. alias 전환: alias 현재 `RevisionId`를 조건으로 `update-alias`로 새 버전(예: 6)을 가리킨다.
12. 상태 확인: alias가 새 버전을 가리키고, 그 코드 해시가 맞고, 상태가 `Active`인지 본다.
13. 실패 시 되돌리기: 12단계가 실패하면 기록해 둔 이전 버전(5)으로 alias를 되돌린다. 되돌린 뒤 같은 확인을 한다. 결과는 **실패**로 보고한다(exit 1).
14. 되돌리기도 실패하면 exit 2와 `ROLLBACK FAILED` 문구를 출력한다. 현재 alias가 어느 버전인지 적고 사람이 확인해야 한다.

결과를 모르는 쓰기 단계(S3 업로드, `update-function-code`, `publish-version`, `update-alias`)는 자동으로 다시 실행하지 않는다. alias는 다시 읽어서 상태만 판단한다. 충돌 메시지(PreconditionFailed)로 거절되면 alias는 건드리지 않고 실패로 끝낸다.

## 4. 되돌리기 전용 실행

- `mode=rollback`과 `rollback_version`(게시된 숫자 버전)을 넣는다.
- `$LATEST`, 숫자가 아닌 값은 AWS 호출 전에 거절한다.
- 대상 버전이 존재하고 `Active`일 때만 alias `live`만 바꾼다. 코드는 바꾸지 않는다.
- 이미 그 버전이면 아무 것도 하지 않고 성공으로 끝낸다.
- 전환 뒤에는 alias 버전과 상태를 다시 확인한다.

## 5. 권한과 자원(켜기 전에 사람이 만든다. 이번 변경은 만들지 않았다)

### 5.1 릴리스 IAM 역할 (`DEV_LAMBDA_RELEASER_ROLE_ARN`)

자원은 정확한 ARN으로 한정한다. 와일드카드 자원은 쓰지 않는다.

| 작업 | 권한 | 자원 |
|---|---|---|
| 함수 상태 읽기 | `lambda:GetFunction`, `lambda:GetFunctionConfiguration` | 제품 함수 ARN (버전·alias 한정자 포함) |
| 코드 갱신 | `lambda:UpdateFunctionCode` | 제품 함수 ARN |
| 게시 | `lambda:PublishVersion` | 제품 함수 ARN |
| alias 읽기·전환 | `lambda:GetAlias`, `lambda:UpdateAlias` | 제품 함수 ARN의 alias `live` |
| 아티팩트 쓰기 | `s3:PutObject` | `arn:aws:s3:::<버킷>/dev-lambda/<제품>/*` |
| 아티팩트 읽기(해시·버전 확인, 코드 갱신이 읽음) | `s3:GetObject`, `s3:GetObjectVersion` | 같은 접두사 |

- 삭제 권한(`s3:DeleteObject`, `lambda:DeleteFunction` 등)은 주지 않는다.
- 권한 경계(`dev-boundary`)가 위 작업을 막지 않는지 확인한다.
- 신뢰 정책: OIDC `sub`이 `repo:<호출 저장소>:environment:dev-lambda-<제품>`인 경우만 허용한다. 재사용 워크플로이므로 `job_workflow_ref`(platform-infra의 `dev-lambda-release.yml`)도 함께 확인할 조건으로 넣는다. 실제 토큰 클레임은 아직 확인하지 않았다(NOT_RUN).

### 5.2 S3 버킷 (`DEV_LAMBDA_ARTIFACT_BUCKET`)

- 버저닝 켜기(필수). 버저닝이 꺼져 있으면 릴리스가 실패한다.
- 퍼블릭 접근 차단, 기본 암호화 켜기.
- 수명 규칙(이전 객체 보관 기간)은 Owner가 정한다. 되돌리기는 게시된 Lambda 버전을 쓰므로 S3 객체를 지우면 안 된다.

### 5.3 호출 저장소 변수와 environment

| 이름 | 종류 | 값 |
|---|---|---|
| `DEV_LAMBDA_RELEASE_ENABLED` | 변수 | 꺼짐 상태에서는 설정하지 않는다. 켤 때만 `true` |
| `DEV_LAMBDA_RELEASER_ROLE_ARN` | 변수 | 5.1의 역할 ARN |
| `DEV_LAMBDA_ARTIFACT_BUCKET` | 변수 | 5.2의 버킷 이름 |
| `DEV_AWS_ACCOUNT_ID`, `AWS_REGION` | 변수 | 기존 값 재사용 |
| `platform_infra_read_token` | secret(호출자가 넘김) | `ranikun-labs/platform-infra` 읽기 전용 토큰. 스크립트 체크아웃에만 쓴다. 비밀값이므로 Owner 확인 대상 |
| `dev-lambda-finance`, `dev-lambda-carelog` | environment | 필수 검토자 설정. GitHub 환경 설정은 운영 세션 한 곳만 바꾼다(RPL-400) |

## 6. 되돌리기 요약

- 자동: 12단계 실패 시 같은 실행이 이전 버전으로 되돌린다. 되돌림 성공 = 실패 보고(exit 1).
- 수동: `mode=rollback`으로 원하는 게시 버전을 지정한다.
- 되돌리기 실패: exit 2와 `ROLLBACK FAILED`. 사람이 alias 상태를 확인하고 되돌림을 한다.

## 7. 켜기 전 필요한 것

1. Owner 승인(켜기는 Owner 확인 대상). 실제 AWS 실행 전 별도 승인이 필요하다.
2. 소유권 결정(아래 8절)을 반영하는 Terraform 변경을 먼저 머지한다. 이 변경이 없으면 다음 `terraform plan`이 릴리스 결과를 되돌린다.
3. 5.1 역할, 5.2 버킷, 5.3 변수·environment·secret을 만든다.
4. 제품 저장소에 호출 워크플로를 붙인다. ZIP을 만들고 아티팩트로 올린 뒤 이 워크플로를 호출한다. 이 호출 워크플로는 아직 없다.
5. 첫 실행은 DEV에서 Owner가 지켜본 상태로 한다. 이전 alias 버전이 있는지 먼저 확인한다.

## 8. 소유권 충돌과 추천 (모듈은 수정하지 않았다)

현재 `modules/product-lambda` 코드:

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

후속으로 정리할 것: `alias_version` 변수는 최초 생성 때만 쓰인다는 설명으로 바꾸거나 제거한다. `published_version` 출력은 최신 값을 보장하지 않는다는 설명을 붙인다. `modules/product-lambda` 시험에 `ignore_changes` 검사를 추가한다.

숨은 비용: Terraform이 코드 드리프트를 더 이상 잡지 못한다. 현재 배포 상태의 근거는 S3 키, Lambda 버전 기록, 워크플로 로그로 옮겨간다. 감사 추적은 이 세 곳에서 확인해야 한다.

## 9. 시험 (이번 변경)

| 명령 | 목적 |
|---|---|
| `python3 -m unittest discover -s scripts/tests -p 'test_dev_lambda_release.py' -v` | 가짜 `aws`로 27개 시험(꺼짐 0회 호출, 해시 불일치 시 전환 없음, 확인 실패 시 되돌림, 되돌림 실패 표시, 허용 안 된 제품·저장소 거절, RevisionId 충돌 거절, 응답 본문 미출력 등) |
| `bash -n scripts/dev-lambda-release/*.sh` | 문법 |
| `python3 -c "import yaml; yaml.safe_load(open('.github/workflows/dev-lambda-release.yml'))"` | YAML 문법 |
| `python3 -m unittest discover -s .github/scripts -p 'test_plan_destroy_gate.py' -v` | 역할을 맡는 워크플로 목록 계약에 새 워크플로를 추가(아래 10절) |

## 10. 보호 대상과 남은 주의점

- `.github/scripts/test_plan_destroy_gate.py`의 `role-to-assume:` 목록에 `.github/workflows/dev-lambda-release.yml`을 추가했다. 이는 OIDC 역할을 맡는 워크플로 목록을 넓히는 **보호 규칙 변경**이다. `.github/workflows/**`와 함께 Owner 확인 대상이다.
- 재사용 워크플로는 `.github/workflows/**`(신뢰 루트)에 속하므로 병합은 Owner 확인을 거친다.
- 워크플로는 `actions/download-artifact`를 쓰지 않는다. 저장소에서 검증된 고정 SHA를 찾지 못했기 때문이다. 대신 `gh run download`(같은 실행 안에서, `actions: read` 권한)로 받는다.

## 11. 아직 안 되는 일 (NOT_RUN 포함)

- 실제 AWS 조회·적용·배포: 하지 않았다(NOT_RUN, 금지 범위).
- 실제 GitHub Actions 실행: 이 변경을 push한 뒤 CI가 `scripts/tests`와 platform 행렬을 돌린다. 재사용 워크플로를 호출하는 실행은 아직 없다(NOT_RUN).
- `actionlint`·`shellcheck`: 이 환경에 설치되어 있지 않아 실행하지 않았다(NOT_RUN).
- 상태 확인은 alias 버전, 코드 해시, `Active` 상태만 본다. HTTP 호출로 API 응답을 확인하지는 않는다.
- Terraform 소유권 변경(8절), 제품 호출 워크플로, 역할·버킷·environment·secret 생성: 이번 변경에 없다.
- 비밀 값 전달 방식(`secret_delivery_ready`)은 여전히 Owner 게이트다. 이 절차는 비밀 값을 다루지 않는다.
- 동시 실행: 같은 제품은 워크플로 동시성 그룹으로 한 번에 한 실행만 한다. 다른 제품 저장소가 같은 함수를 바꾸는 경우는 막지 못한다(RevisionId가 충돌을 거절하는 것이 마지막 방어선이다).
