# GitHub 저장소 설정 Terraform 관리 (RPL-393, 1단계)

## 결론과 목적

GitHub 저장소 관리자 설정(기본 브랜치, dev 브랜치, environment, dev 보호 ruleset)을 Terraform 코드로 관리한다.
AI 세션은 이 설정을 직접 바꿀 수 없다(관리자 API 403). 그래서 코드를 PR로 고치고, Owner는 plan 결과를 보고 적용만 승인한다.

- 1단계(이 PR): 현재 상태를 그대로 코드로 표현한다. 기본 브랜치는 바꾸지 않는다.
- 2단계(별도 PR): finance-harness-be, platform-services에 dev 브랜치를 만들고 기본 브랜치를 전환한다.

## 코드 위치

- 루트: `environments/dev/github-repo-settings/` (state key `dev/github-repo-settings/terraform.tfstate`)
- 모듈: `modules/github-repo-settings/` (리소스 정의, 배선 테스트 `tests/wiring.tftest.hcl`)
- 워크플로: `.github/workflows/dev-github-settings-plan.yml` (PR 검증, main 푸시 plan 보고)
- 워크플로: `.github/workflows/dev-github-settings-apply.yml` (수동 실행, plan 후 승인된 plan만 적용)

## Owner가 한 번 해야 할 일

1. GitHub App 생성 (ranikun-labs 소유)
   - 권한: Repository permissions
     - Administration: Read and write
     - Environments: Read and write
     - Variables: Read and write
     - Contents: Read and write
     - Metadata: Read-only
   - 설치 대상: finance-harness-be, platform-services, carelog-be, carelog-fe, finance-harness-fe 5개 저장소
2. 저장소 secrets·variables 등록 (platform-infra)
   - secret `GH_SETTINGS_APP_ID`: App ID
   - secret `GH_SETTINGS_APP_PRIVATE_KEY`: App 개인키(PEM 전체)
   - variable `GH_SETTINGS_APP_INSTALLATION_ID`: 설치 ID (비밀 아님)
3. 승인 environment 확인
   - apply는 기존 `dev-infra-apply`를 재사용한다. Required reviewer가 Owner인지 확인한다.
4. 값 확정 (TODO 목록, 아래 참고)

## 첫 plan을 0 변경으로 맞추는 절차

1. `dev-github-settings-apply` 워크플로를 main에서 수동 실행한다(workflow_dispatch). plan job 로그가 나온다.
2. 변경 목록(`#` 줄)을 본다. 다음 중 하나면 import나 값을 고친 뒤 다시 plan한다.
   - `will be created`가 기존 리소스(기본 브랜치, dev 브랜치, environment)에 나오면 import 누락이다. 적용하지 않는다.
   - environment의 reviewer·배포 브랜치 변경은 현재 값을 맞춘 뒤에만 승인한다(아래 TODO).
3. 변경이 기대한 것뿐이면 apply job을 승인한다. 기대한 변경은 다음 둘뿐이다.
   - `github_repository_ruleset.dev["carelog-be"]` 생성(새 보호 규칙, 의도된 변경).
   - 그 밖의 변경이 있으면 승인하지 않는다.
4. 적용 뒤 같은 워크플로를 다시 plan하여 `No changes`를 확인한다.

## 운영 규칙

- 이 5개 저장소의 기본 브랜치, dev 브랜치, environment, dev ruleset을 GitHub 화면에서 직접 바꾸지 않는다.
  바꿔야 하면 이 코드를 PR로 고친 뒤 apply한다. 화면에서 바꾸면 다음 plan에서 드리프트로 보이고, 적용 시 되돌려진다.
- environment의 `environments` 목록에서 항목을 빼지 않는다. 환경 삭제는 그 환경의 secrets·variables까지 지운다.
  `prevent_destroy`로 막혀 plan이 실패한다. 빼야 하면 Owner 승인 후 별도 절차로 한다.
- apply는 `main` 브랜치에서만 실행한다. PR 코드는 App 비밀값을 읽지 못한다(PR에서는 검증만 한다).

## 값의 출처와 TODO (추정하지 않고 변수로 둔 값)

| 항목 | 현재 값 | 출처 | 상태 |
|---|---|---|---|
| 기본 브랜치 | finance-harness-be·platform-services `main`, carelog-be `dev`, carelog-fe `main`, finance-harness-fe `master` | 저장소 API 읽기 | 관찰값 |
| dev 브랜치 존재 | carelog-be, carelog-fe, finance-harness-fe | 저장소 API 읽기 | 관찰값(import) |
| dev 브랜치 생성 | finance-harness-be, platform-services | `create_dev_branch = false` | 2단계에서 true |
| environment 이름 | carelog-be 2개, finance-harness-be 3개, platform-services 4개 | 호출하는 `dev-ecs-release.yml`의 `dev-<service>-publish/deploy`, `dev-finance-auto-release` | 워크플로에서 확인 |
| environment reviewer | 빈 목록 | 현재 값 읽기 불가(403) | TODO: Owner user ID 입력 |
| environment 배포 브랜치 | null(정책 미관리) | 현재 값 읽기 불가(403) | TODO: 첫 plan으로 맞춘 뒤 결정 |
| dev ruleset 승인 수 | 0 | 1인 운영 가정 | TODO: Owner 결정 |
| dev ruleset 대상 | carelog-be만 켬 | carelog-fe, finance-harness-fe는 403(Pro 또는 공개 저장소 필요), finance-harness-be·platform-services는 dev 없음 | 확인됨 |
| 필수 상태 체크 | carelog-be·finance-harness-be `test` | PR CI 워크플로의 job id `test` | 체크 이름 첫 PR에서 확인 |
| 필수 상태 체크 | platform-services, carelog-fe, finance-harness-fe 빈 목록 | platform-services는 매트릭스 job 이름이라 미확정 | TODO |

## 알려진 한계

- Owner의 GitHub App 생성과 secrets 등록 전에는 plan과 apply가 실패한다. 실패 메시지는 누락된 이름을 알려준다.
- PR에서는 plan을 실행하지 않는다. 같은 저장소 PR은 secrets를 읽을 수 있어, PR 코드가 App 개인키를 빼 갈 수 있기 때문이다.
  PR 단계는 형식·validate만 검사한다. 실제 plan은 main 반영 후 보고된다.
- GitHub App 인증은 provider의 `app_auth`로 한다. 토큰 발급 action은 쓰지 않는다(action SHA를 이 세션에서 확인할 수 없었다).
- 현재 environment 설정, 기존 ruleset 전체 목록은 이 세션에서 읽을 수 없다(403). 첫 plan이 실제 차이를 보여 준다.

## 롤백

- 설정 롤백: 이전 커밋을 되돌리는 PR을 병합하고 apply를 다시 실행한다.
- `dev-protection` ruleset을 제거하면 dev 보호가 풀린다. 롤백 전에 Owner 확인을 받는다.
- 기본 브랜치나 dev 브랜치 리소스는 `prevent_destroy`로 막혀 있다. 삭제가 필요하면 그 가드를 Owner 승인 PR로 먼저 제거한다.
