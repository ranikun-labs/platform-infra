# GitHub 저장소 설정 Terraform 관리 (RPL-393, 1단계)

## 결론과 목적

GitHub 저장소 관리자 설정(기본 브랜치, dev 브랜치, environment, dev 보호 ruleset)을 Terraform 코드로 관리한다.
AI 세션은 이 설정을 직접 바꿀 수 없다(관리자 API 403). 그래서 코드를 PR로 고치고, Owner는 plan 결과를 보고 적용만 승인한다.

- 1단계(이 PR): 현재 상태를 코드로 옮긴다. 기존 설정은 import만 하고 값은 바꾸지 않는다(기대 결과: 변경 0).
- 2단계(별도 PR): finance-harness-be, platform-services에 dev 브랜치를 만들고 기본 브랜치를 전환한다. carelog-be dev ruleset도 이때 켠다.

## 코드 위치

- 루트: `environments/dev/github-repo-settings/` (state key `dev/github-repo-settings/terraform.tfstate`)
- 모듈: `modules/github-repo-settings/` (리소스 정의, 배선 테스트 `tests/wiring.tftest.hcl`)
- 워크플로: `.github/workflows/dev-github-settings-plan.yml`
  - PR: 형식·validate만 한다. 비밀값과 승인 environment를 쓰지 않는다.
  - main 푸시: 승인 environment를 거쳐 읽기 전용 토큰으로 plan만 하고 전체 결과를 Job Summary에 남긴다.
- 워크플로: `.github/workflows/dev-github-settings-apply.yml`
  - 수동 실행(main 전용). plan job(읽기 토큰, 승인) → 전체 plan 출력 → apply job(쓰기 토큰, 승인). 승인된 plan 파일만 적용한다(재계획 없음).

## 비밀값과 승인 environment

- 전용 environment `dev-github-settings`에만 App 비밀값을 둔다. 다른 workflow는 이 값을 읽을 수 없다.
  - 저장소 secret으로 두면 같은 저장소 PR이 새 workflow를 추가하는 것만으로 App 개인키를 읽을 수 있다. 그래서 쓰지 않는다.
- environment 설정:
  - Environment secrets: `GH_SETTINGS_APP_ID`, `GH_SETTINGS_APP_PRIVATE_KEY`(App 개인키 PEM 전체)
  - Required reviewers: Owner
  - Deployment branches: `main` 하나만
- 장기 개인키는 어디에도 저장되지 않는다. 각 job이 `actions/create-github-app-token`으로 단기 설치 토큰을 새로 만든다.
  - 토큰은 `repositories`로 5개 저장소에만 범위를 좁힌다.
  - plan job은 읽기 권한만, apply job은 쓰기 권한을 받는다(`permission-*`).
  - Terraform 변수 `github_token`은 `ephemeral = true`다. 값이 plan 파일과 state에 남지 않는다(Terraform 1.10+).
    저장된 plan을 apply할 때 새 토큰을 넣어도 "Can't change variable when applying a saved plan" 오류가 나지 않는다.

## Owner가 한 번 해야 할 일

1. GitHub App 생성(ranikun-labs 소유)
   - 권한(Repository permissions): Administration RW, Environments RW, Contents RW, Metadata R
   - 설치 대상: finance-harness-be, platform-services, carelog-be, carelog-fe, finance-harness-fe 5개 저장소
   - Variables 권한은 필요 없다(이 코드는 Actions 변수를 관리하지 않는다).
2. platform-infra에 environment `dev-github-settings` 생성
   - Required reviewer: Owner
   - Deployment branches: `main` only
   - Environment secrets: `GH_SETTINGS_APP_ID`, `GH_SETTINGS_APP_PRIVATE_KEY`
3. 저장소 secret 정리(아래 체크리스트 1번)
4. 승인 흐름 확인
   - 한 번의 apply 실행에 승인이 두 번 필요하다(plan job, apply job). main 푸시 plan도 승인을 기다린다.
   - 승인은 plan job의 Job Summary에서 전체 변경을 본 뒤에 한다.
5. `actions/create-github-app-token` SHA 고정(아래 TODO)

## 체크리스트: 저장소 secret 정리 (MINOR-A)

1. 저장소 secret과 variable에 `GH_SETTINGS_*`가 남아 있으면 삭제한다. environment secret만 남긴다.
   - 확인(이름만 조회, 값은 나오지 않음):
     - `gh secret list --repo ranikun-labs/platform-infra`
     - `gh variable list --repo ranikun-labs/platform-infra`
   - 기대 결과: `GH_SETTINGS_` 이름이 없다.
2. environment 쪽 secret이 있는지 확인한다.
   - `gh api repos/ranikun-labs/platform-infra/environments/dev-github-settings/secrets --jq '.secrets[].name'`
   - 기대 결과: `GH_SETTINGS_APP_ID`, `GH_SETTINGS_APP_PRIVATE_KEY`
3. 저장소 secret이 남아 있는 상태로 승인하지 않는다. 남아 있으면 같은 저장소 PR이 읽을 수 있다.

## TODO: 토큰 발급 action SHA 고정 (Owner가 승인 전에 교체)

- 현재 두 workflow의 `uses: actions/create-github-app-token@TODO-VERIFY-SHA`는 실제 SHA가 아니다.
- 이 세션은 action 저장소에 접근할 수 없어(403) 태그와 SHA를 확인하지 못했다. 추정 SHA는 넣지 않았다.
- 확인 명령(태그 객체면 `git/tags/<sha>`까지 따라간다):
  - `gh api repos/actions/create-github-app-token/releases/latest --jq .tag_name`
  - `gh api repos/actions/create-github-app-token/git/ref/tags/<tag> --jq '.object.type+" "+.object.sha'`
- 같은 action README에서 `permission-*` 입력 이름도 확인한다(코드에 TODO(verify)로 표시했다).
- 교체 전에는 이 step이 실패해서 아무 것도 실행되지 않는다(fail-closed). 교체 PR을 병합한 뒤에만 승인한다.

## 첫 apply 전 확인 절차

1. `dev-github-settings-apply`를 main에서 수동 실행한다. plan job의 Job Summary를 연다.
2. 변경 목록을 본다. 기대한 결과는 "변경 0"이다(import된 기존 리소스만 있음).
   - `will be created`가 기존 리소스(기본 브랜치, dev 브랜치, environment)에 나오면 import가 빠진 것이다. 승인하지 않는다.
   - `github_repository_ruleset`이 나오면 1단계에서는 잘못된 것이다(기본값 off). 승인하지 않는다.
   - 그 밖의 변경은 1단계가 관리하지 않는 값이거나 잘못된 설정이다. 승인하지 않는다.
3. 변경이 0이면 apply를 승인한다. 적용 뒤 다시 plan해서 `No changes`를 확인한다.

## 승인 대기가 길어질 때

- plan job은 `dev-github-settings-plan` concurrency group을, apply job은 `dev-github-settings-apply` group을 쓴다. 승인 대기 중인 push plan이 수동 apply를 막지 않는다.
- 승인 대기가 길어지면 push로 시작된 plan run을 취소하고 필요할 때 다시 실행한다. 취소해도 GitHub 설정은 바뀌지 않는다(plan만 실행).
- 수동 apply run이 승인 대기 중이면 그 run을 취소한다. 승인된 plan이 오래되면 apply가 "stale plan"으로 실패하며, 그 경우 새로 plan한다.

## carelog-be dev ruleset (1단계 제외, 2단계에서 켬)

- 1단계는 ruleset 생성을 끈다(`dev_ruleset_enabled = false`). 기존 보호 규칙과 충돌하지 않게 하기 위해서다.
- 2단계에서 켜기 전에 확인할 것:
  - 기존 ruleset과 branch protection을 조회한다. 조회 명령: `gh api repos/ranikun-labs/carelog-be/rulesets`, `gh api repos/ranikun-labs/carelog-be/branches/dev/protection`
  - 필수 상태 체크 이름을 확인한다(후보: PR CI job `test`).
  - bypass 대상을 확인한다(현재 코드는 bypass를 두지 않는다).
  - 확인이 끝나면 `dev_ruleset_enabled = true`로 바꾸는 PR을 연다.

## 운영 규칙

- 이 5개 저장소의 기본 브랜치, dev 브랜치, environment, dev ruleset을 GitHub 화면에서 직접 바꾸지 않는다.
  바꿔야 하면 이 코드를 PR로 고친 뒤 apply한다. 화면에서 바꾸면 다음 plan에서 드리프트로 보인다.
- environment의 `environments` 목록에서 항목을 빼지 않는다. 환경 삭제는 그 환경의 secrets·variables까지 지운다.
  `prevent_destroy`로 막혀 plan이 실패한다.
- apply는 main에서만 실행한다. PR 코드는 App 비밀값을 읽을 수 없다.

## 값의 출처와 미관리 항목

| 항목 | 현재 값 | 출처 | 상태 |
|---|---|---|---|
| 기본 브랜치 | finance-harness-be·platform-services `main`, carelog-be `dev`, carelog-fe `main`, finance-harness-fe `master` | 저장소 API 읽기 | 관찰값(import) |
| dev 브랜치 존재 | carelog-be, carelog-fe, finance-harness-fe | 저장소 API 읽기 | 관찰값(import) |
| dev 브랜치 생성 | finance-harness-be, platform-services | `create_dev_branch = false` | 2단계에서 true |
| environment 이름 | carelog-be 2개, finance-harness-be 3개, platform-services 4개 | 호출하는 `dev-ecs-release.yml`의 `dev-<service>-publish/deploy`, `dev-finance-auto-release` | 워크플로에서 확인 |
| environment reviewer, 배포 브랜치 | 관리하지 않음(`ignore_changes`) | 현재 값 읽기 불가(403) | 2단계 이후 현재 값 확인 뒤 결정 |
| dev ruleset | 모든 저장소 off | carelog-fe, finance-harness-fe는 403(Pro 또는 공개 저장소 필요), 나머지는 기존 규칙·체크 이름 확인 전 | 2단계 |
| 필수 상태 체크 | carelog-be·finance-harness-be 후보 `test` | PR CI 워크플로의 job id `test` | 2단계에서 확인 |
| 필수 상태 체크 | platform-services, carelog-fe, finance-harness-fe 빈 목록 | platform-services는 매트릭스 job 이름이라 미확정 | TODO(2단계) |

## 알려진 한계

- `prevent_destroy`와 `ignore_changes`는 1단계 리소스 범위를 제한한다. 기본값(`wait_timer`, `prevent_self_review` 등)이 실제 설정과 다르면 첫 plan에 나온다. 승인하지 않는다.
- PR 단계에서는 plan을 실행하지 않는다. 실제 변경 내용은 main 푸시 또는 수동 실행의 Job Summary에서 본다.
- apply 승인이 두 번 필요하다(plan job, apply job). 운영 부담이 되면 Owner가 승인 구조를 조정하는 별도 결정을 한다.
- plan 파일은 artifact(보존 1일)로 넘긴다. 저장소 쓰기 권한이 있는 사용자는 이 artifact를 내려받을 수 있다. 파일에는 App 개인키나 토큰이 들어가지 않는다(`github_token`은 ephemeral). 필요하면 S3 state 버킷 방식으로 바꾼다. 그 경우 이 environment에 AWS OIDC 권한을 추가해야 하므로 Owner 결정이 필요하다.

## 롤백

- 설정 롤백: 이전 커밋을 되돌리는 PR을 병합하고 apply를 실행한다.
- `dev-protection` ruleset을 제거하면 dev 보호가 풀린다. 롤백 전에 Owner 확인을 받는다.
- 기본 브랜치, dev 브랜치, environment 리소스는 `prevent_destroy`로 막혀 있다. 삭제가 필요하면 가드를 Owner 승인 PR로 먼저 제거한다.
