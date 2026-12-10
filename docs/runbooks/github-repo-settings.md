# GitHub 저장소 설정 Terraform 관리 (RPL-393)

## 0. 필수 게이트: 시크릿 등록 전에 먼저 확인한다

경고: #38이 main에 병합된 뒤 `dev-github-settings` environment가 보호 없이 이미 생겼을 수 있다.
GitHub는 workflow가 처음 쓸 때 environment를 보호 없이 자동으로 만든다. 보호 없는 environment에는 승인 없이 비밀값이 전달된다.
그래서 아래 조건을 확인하기 전에는 App 비밀값과 AWS 변수를 등록하지 않는다.

확인 명령(읽기 전용). 저장소 관리자 권한은 필요 없다. 읽기 권한은 workflow의 `github.token`(GITHUB_TOKEN)으로 충분할 것으로 예상하며, 첫 실제 실행에서 검증한다(UNKNOWN). 읽기가 거부되면 검사가 실패해서 fail-closed된다.

```
gh api repos/ranikun-labs/platform-infra/environments/dev-github-settings --jq '{rules:[.protection_rules[] | {type, prevent_self_review}], dbp:.deployment_branch_policy, bypass:.can_admins_bypass}'
gh api repos/ranikun-labs/platform-infra/environments/dev-github-settings/deployment-branch-policies --jq '[.branch_policies[] | {name, type}]'
```

기대값:
- `rules`에 `type`이 `required_reviewers`인 규칙이 있고, 검토자(Owner)가 1명 이상이다. `prevent_self_review`는 `false`(꺼짐)가 기대값이다(아래 4번 참고).
- `dbp.custom_branch_policies`가 `true`이고, 배포 브랜치 정책은 `[{"name":"main","type":"branch"}]` 하나다(tag 타입의 `main`은 인정하지 않는다).
- `bypass`가 `false`다(관리자도 우회할 수 없다).

위 조건이 맞지 않으면 environment 설정을 먼저 고친다. 이 확인이 실패하면 workflow의 검사 step(`check_dev_github_settings_environment.sh`)도 실패해서 plan과 apply가 시작되지 않는다(fail-closed).
다만 검사는 API가 돌려준 설정만 본다. 검토자가 실제로 누구인지는 Owner가 확인해야 한다.
검사 스크립트는 검토자가 1명 이상인지, 배포 브랜치가 `main` 하나인지, 관리자 우회가 꺼져 있는지를 확인한다. `prevent_self_review`는 확인하지 않는다(RPL-402, 아래 4번).

이 검사는 main workflow만 보호한다. 실제 경계는 environment 설정(검토자 Owner, main 전용, 관리자 우회 금지)이며 검사가 그것을 대신하지 않는다.

## 1. 결론과 목적

GitHub 저장소 관리자 설정(기본 브랜치, dev 브랜치, environment, dev 보호 ruleset)을 Terraform 코드로 관리한다.
AI 세션은 이미 Owner 본인 GitHub 계정으로 동작한다(Claude GitHub App 경유). 관리자 API에서 보이는 403은 세션 프록시가 막은 것이지 GitHub 권한이 없어서가 아니다. 프록시는 안전 경계가 아니다.
그래서 이 설정은 코드를 PR로 고치고, Owner가 plan 결과를 보고 apply만 승인하는 흐름으로만 바꾼다. 이것은 운영 규칙이고 기술적으로 막힌 것이 아니다.

- 1단계(#38, 병합됨, 후속 PR로 보강): 현재 상태를 코드로 옮긴다. 기존 설정은 import만 하고 값은 바꾸지 않는다(기대 결과: 변경 0).
- 2단계(별도 PR): finance-harness-be, platform-services에 dev 브랜치를 만들고 기본 브랜치를 전환한다. carelog-be dev ruleset도 이때 켠다.

## 2. 코드 위치

- 루트: `environments/dev/github-repo-settings/` (state key `dev/github-repo-settings/terraform.tfstate`)
- 모듈: `modules/github-repo-settings/` (리소스 정의, 배선 테스트 `tests/wiring.tftest.hcl`)
- 워크플로: `.github/workflows/dev-github-settings-plan.yml`
  - PR: 형식·validate만 한다. 비밀값, 승인 environment, AWS를 쓰지 않는다.
  - 수동 실행(`workflow_dispatch`, main 전용): 승인 environment를 거쳐 읽기 전용 토큰과 읽기 역할로 plan만 한다.
- 워크플로: `.github/workflows/dev-github-settings-apply.yml`
  - 수동 실행(main 전용). plan job → 전체 plan을 Job Summary에 출력 → 승인 → apply job. 승인된 plan 파일만 적용한다(재계획 없음).
- 검사 스크립트: `.github/scripts/check_dev_github_settings_environment.sh`(environment 보호 확인, fail-closed)
- 파괴 게이트: `.github/scripts/plan_destroy_gate.sh`를 `DESTROY_POLICY=block`으로 실행한다. 삭제·교체가 있으면 실패한다.
- OIDC 역할: `environments/dev/github-terraform-apply/main.tf`의 `ranikun-dev-github-settings-state`(bootstrap root에 정의)

## 3. push 트리거는 꺼져 있다 (F1)

- 현재 plan workflow에는 push 트리거가 없다. main에 푸시할 때마다 environment를 쓰는 실행이 생기는 것을 막기 위해서다.
- 다시 켜는 절차(Owner 설정을 마친 뒤에만):
  1. 0번 게이트의 확인 명령이 기대값과 맞는지 확인한다.
  2. 승인 environment에 검토자가 있는지 확인한다(Owner 확인).
  3. `dev-github-settings-plan.yml`의 `on:`에 `push: branches: [main]`(paths 필터 포함)을 되돌리는 PR을 연다.
  4. 병합 후 첫 push plan 결과를 Owner가 확인한다.

## 4. 비밀값과 권한 (F2: AWS 인증은 정의됐지만 Owner 결정 전까지 배포되지 않음)

- 전용 environment `dev-github-settings`에만 App 비밀값을 둔다. 다른 workflow가 이 값을 읽지 못하는 것은 environment 보호가 전제다(검토자 Owner, main 전용 배포 브랜치, 관리자 우회 금지). 보호가 없으면 environment 이름을 지정한 어떤 브랜치의 workflow든 비밀값을 받을 수 있다.
  - 저장소 secret으로 두면 같은 저장소 PR이 새 workflow를 추가하는 것만으로 App 개인키를 읽을 수 있다. 그래서 쓰지 않는다.
- environment 설정(solo-owner 계약, RPL-402):
  - Environment secrets: `GH_SETTINGS_APP_ID`, `GH_SETTINGS_APP_PRIVATE_KEY`(App 개인키 PEM 전체)
  - Environment variables: `GH_SETTINGS_AWS_ROLE_ARN`(값: bootstrap root가 만든 `ranikun-dev-github-settings-state` 역할 ARN)
  - Required reviewers: Owner(1명)
  - Prevent self-review: OFF
  - Administrators can bypass (admin bypass): OFF
  - Deployment branches: `main` 하나만

### 왜 self-review를 끄나

- 이 저장소의 사람은 Owner 한 명이다. 검토자가 Owner뿐이면 self-review를 켜 두면 승인이 불가능하다.
- 그래서 "자기 실행을 자기가 승인하지 못하게 하는 것"은 이 environment에서 지키지 못한다. 대신 경계는 "누가 승인할 수 있나"다.
  - 승인은 environment 승인 권한이 있는 사람 계정만 할 수 있어야 한다.
  - AI 쪽 자격 증명은 배포를 승인할 수 없어야 한다. 대상은 두 가지다.
    - workflow가 쓰는 GitHub App 설치 토큰
    - AI 세션의 사용자 토큰
  - AI 세션은 이미 Owner 사용자로서 Claude App을 통해 동작한다. 그러므로 AI 세션에 classic 또는 fine-grained PAT를 추가로 주지 않는다. PAT를 주면 승인 권한을 가진 토큰이 AI 세션에 하나 더 생긴다.
- AI 자격 증명은 승인할 수 없다: **미확인(UNKNOWN)**. 아래 (b)를 Owner가 확인하기 전까지 검증된 사실로 쓰지 않는다.
  - 승인 기록의 승인자 표시로는 구분할 수 없다. AI가 Owner 계정으로 승인하면 승인자도 Owner로 보인다.
- (b) Owner 확인 항목(미실행이면 UNKNOWN 유지):
  - 위치: github.com/organizations/ranikun-labs/settings/installations → Claude → Configure에서 Repository access와 Permissions를 본다. platform-infra에 실제로 적용되는 것은 조직 설치다. 개인 Settings → Applications 화면만 보는 것으로는 부족하다.
  - platform-infra에 `Deployments: write`(대기 중인 배포 승인 권한)와 `Administration: write`가 없어야 한다.
  - 둘 중 하나라도 있으면: platform-infra를 Claude App 설치에서 제거하거나, Owner가 위험을 명시적으로 수락하고 그 결정을 기록한다.
- 잔여 위험: 승인자가 Owner 한 명이므로, Owner 계정이 침해되면 승인 경계도 함께 무너진다. self-review를 끄는 것은 이 위험을 줄이지 않는다(검토자가 1명이면 어차피 같은 사람이다).
- 단기 토큰: 각 job이 `actions/create-github-app-token`으로 설치 토큰을 새로 만든다. 장기 개인키는 plan 파일과 state에 들어가지 않는다.
  - 토큰은 `repositories`로 13개 저장소에만 범위를 좁힌다(RPL-499 전에는 5개). plan job은 읽기, apply job은 쓰기 권한을 받는다.
  - `github_token` 변수는 `ephemeral = true`다. 저장된 plan을 apply할 때 새 토큰을 넣어도 충돌하지 않는다(Terraform 1.10+).
- AWS 인증(F2): S3 state를 읽고 쓰려면 AWS 역할이 필요하다. 이 PR은 전용 OIDC 역할을 코드로 추가했다(Owner 결정 2026-12-08).
  - 역할: `ranikun-dev-github-settings-state`. 신뢰는 `dev-github-settings` environment의 sub 하나뿐이다(immutable ID 형식, 기존 CI 역할과 같은 패턴).
  - 권한: state 키 `dev/github-repo-settings/terraform.tfstate`와 `.tflock`에만 GetObject, PutObject, DeleteObject. ListBucket은 그 prefix 조건으로만.
  - 권한 경계(boundary): 없음. 기존 CI 역할과 같다.
  - KMS: UNKNOWN. 버킷 암호화 키를 이 세션에서 읽을 수 없다. kms 권한은 주지 않았다. CMK를 쓰면 그 키 하나의 Encrypt, Decrypt를 따로 추가한다.
  - 이 역할이 실제로 생기려면 bootstrap root를 Owner가 apply해야 한다. 그 apply는 별도 승인이다. 이 PR은 apply하지 않았다.
- 현재 상태: 이 PR이 병합되고 Owner가 역할을 만들고 환경 변수를 등록하기 전까지 plan과 apply는 AWS init에서 실패한다.
  Owner 결정(2026-12-08): 전용 OIDC 역할 추가. 이 PR이 구현했다. 역할 생성(bootstrap apply)과 환경 변수 등록 전에는 동작하지 않는다.

## 5. Owner가 할 일 (순서대로)

1. 0번 게이트: environment `dev-github-settings`의 보호를 확인하고, 없으면 만든다(검토자 Owner, self-review 끔, 관리자 우회 끔, 배포 브랜치 `main` only).
1-1. (필수) Claude App 권한 확인: 위 4번의 (b) 항목. platform-infra에 `Deployments: write`와 `Administration: write`가 없는지 조직 설치 화면에서 확인한다. 확인 전에는 apply를 승인하지 않는다.
2. GitHub App 생성(ranikun-labs 소유)
   - 권한(Repository permissions): Administration RW, Contents R, Metadata R, Actions R. 이 넷만 둔다(Contents 쓰기는 주지 않는다. dev 브랜치는 Terraform 밖에서 만들고 import만 한다)(Environments, Variables, Deployments는 주지 않는다).
     - environment와 배포 브랜치 정책 endpoint는 Administration 권한이 필요하다. Environments 권한은 environment secret·variable용이라 필요 없다.
     - Actions 읽기는 provider가 environment와 배포 브랜치 정책을 읽을 때 쓴다(7번).
   - 설치 대상: finance-harness-be, platform-services, carelog-be, carelog-fe, finance-harness-fe 5개 저장소. RPL-499부터는 15번의 신규 7개(문서 5곳, react-product-foundation, design-system)를 더하고 oh-my-ai를 더한 13개
   - Variables 권한은 필요 없다(이 코드는 Actions 변수를 관리하지 않는다).
   - 확인(RPL-402): App이 `platform-infra`에 설치되어 있지 않은지 확인한다. 설치 목록에 `platform-infra`가 없어야 한다.
     - 이유: App 권한(Administration RW 등)은 App 단위다. 이 저장소 범위를 막는 것은 설치 범위뿐이다. 설치되어 있으면 CI가 이 environment의 보호 규칙을 스스로 바꿀 수 있다.
     - 참고: 보호 검사 스크립트는 `github.token`으로 읽으므로 이 App 설치 여부와 무관하다. 이 항목은 쓰기 경계를 위한 것이다.
     - 확인 위치: GitHub 설정 → Installed GitHub Apps → 해당 App → Repository access(13개 저장소만 선택, RPL-499 전에는 5개).
3. 시크릿과 변수 등록: 위 environment에 `GH_SETTINGS_APP_ID`, `GH_SETTINGS_APP_PRIVATE_KEY`를 secret으로, `GH_SETTINGS_AWS_ROLE_ARN`을 variable로 둔다.
4. 저장소 secret 정리(아래 6번)
5. bootstrap root(`environments/dev/github-terraform-apply`)를 Owner가 plan과 apply한다. 이 apply는 IAM 변경이므로 별도 승인이다. 생성된 역할 ARN을 3번 변수에 넣는다.
6. `actions/create-github-app-token` SHA 고정(아래 7번)
7. 승인 흐름 확인: 한 번의 apply에 승인이 두 번 필요하다(plan job, apply job). 승인은 plan job의 Job Summary에서 전체 변경을 본 뒤에 한다.

## 6. 체크리스트: 저장소 secret 정리 (MINOR-A)

1. 저장소 secret과 variable에 `GH_SETTINGS_*`가 남아 있으면 삭제한다. environment 쪽만 남긴다.
   - 확인(이름만 나온다, 값은 나오지 않음):
     - `gh secret list --repo ranikun-labs/platform-infra`
     - `gh variable list --repo ranikun-labs/platform-infra`
   - 기대 결과: `GH_SETTINGS_` 이름이 없다.
2. environment 쪽 이름을 확인한다.
   - `gh api repos/ranikun-labs/platform-infra/environments/dev-github-settings/secrets --jq '.secrets[].name'`
   - `gh api repos/ranikun-labs/platform-infra/environments/dev-github-settings/variables --jq '.variables[].name'`
   - 기대 결과: secrets는 `GH_SETTINGS_APP_ID`, `GH_SETTINGS_APP_PRIVATE_KEY`. variables는 `GH_SETTINGS_AWS_ROLE_ARN`.
3. 저장소 secret이 남은 상태로 승인하지 않는다. 남아 있으면 같은 저장소 PR이 읽을 수 있다.

## 7. 토큰 발급 action 고정과 권한 공백

- 두 workflow의 `actions/create-github-app-token`은 `v3.4.0`(SHA `f418cff399f7aef4c2f0ad47e25ca7a6abbdd6fc`)에 고정했다.
  - 태그를 `git ls-remote`로 확인했고, `action.yml`에서 `permission-administration`, `permission-contents` 입력을 확인했다. `permission-environments`는 쓰지 않는다(environment 설정 endpoint에 필요 없음).
  - 권한: plan은 actions read·administration read·contents read, apply는 actions read·administration write·contents read.
- 알려진 공백(known gap): Actions 변수(`DB_APPLIED_SHA_CORE`, `DB_APPLIED_SHA_FINANCE`)는 이 코드가 관리하지 않는다.
  - 값은 Owner 작업 세션에서 한 번 설정했고, 마이그레이션 증거(적용한 커밋)가 있을 때만 바꾼다.
  - v3.4.0 토큰 action에는 Variables 권한 입력이 없어서 이 토큰으로 변수를 읽거나 쓸 수 없다.
  - 후속: 변수 권한 입력이 있는 action 버전이 확인되면 별도 PR로 관리 대상에 넣는다(import 블록 포함).
- 교체 뒤 확인 명령: `gh api repos/actions/create-github-app-token/git/ref/tags/<tag> --jq '.object.type+" "+.object.sha'`
- 교체 전에는 이 step이 실패해서 아무 것도 실행되지 않는다(fail-closed). 교체 PR을 병합한 뒤에만 apply를 승인한다.
- 검사 step(`check_dev_github_settings_environment.sh`)은 토큰 발급 전에 `GITHUB_TOKEN`으로 실행한다. App은 platform-infra에 설치되지 않기 때문이다.
  - job에 `actions: read`를 준다. REST 문서상 environment 조회와 배포 브랜치 정책 목록 조회는 Actions: read로 충분하다고 기대한다.
  - 확인되지 않았다(UNKNOWN). 첫 실제 실행에서 확인하고, 읽기가 막히면 fail-closed로 멈춘다.

## 8. 첫 apply 전 확인 절차

0. 전제 확인(plan 실행 전): finance-harness-be와 platform-services에 `dev` 브랜치가 있고, 기본 브랜치가 `dev`인지 본다. 아니면 plan을 실행하지 않는다(2단계 작업 세션이 먼저 끝나야 한다).
   - `gh api repos/ranikun-labs/finance-harness-be --jq .default_branch` → `dev`
   - `gh api repos/ranikun-labs/finance-harness-be/branches/dev --jq .name` → `dev`
   - platform-services도 같은 두 명령으로 확인한다.
   - 이 전제는 코드 목표값(`variables.tf`)과 맞춘 것이다. 맞지 않으면 plan에 `~ branch`가 나온다.
0-1. import ID 채우기(PR로, 추정 금지): Owner 작업 세션 보고서에서 ID를 받아 넣는다.
   - `deployment_policy_ids`: 키 `저장소/environment/브랜치`, 값은 정책 숫자 ID(없으면 빈 맵).
   - `dev_ruleset_ids`: 키 `저장소`, 값은 `dev-protection` ruleset 숫자 ID(없으면 빈 맵).
   - ID가 없으면 해당 리소스의 첫 plan은 "will be created"로 나온다. 그 상태로 승인하지 않는다.
0-2. (b) Claude App 권한 확인(5번 1-1)이 끝났는지 본다. 끝나지 않았으면 apply를 승인하지 않는다.
1. 0~0-2번 완료 후 `dev-github-settings-apply`를 main에서 수동 실행한다. plan job의 Job Summary를 연다.
2. 변경 목록을 본다. 기대 결과는 "import만 있거나 변경 0"이다(기존 리소스를 가져오는 것만 있음).
   - 승인 금지: 아래 중 하나라도 나오면 승인하지 않는다.
     - `~ branch` 또는 `~ branch_pattern`(기본 브랜치나 배포 브랜치 정책이 목표값과 다름)
     - `+ create`(import가 빠졌거나 리소스가 새로 생김)
     - update 또는 delete
   - `will be created`가 기존 리소스(기본 브랜치, dev 브랜치, environment, 배포 브랜치 정책)에 나오면 import가 빠진 것이다. 승인하지 않는다.
   - `github_repository_ruleset`이 나오면 1단계에서는 잘못된 것이다(`dev_ruleset_ids`가 비어 있으면 나오지 않아야 한다). 승인하지 않는다.
   - 파괴 게이트가 실패하면 승인하지 않는다(삭제·교체 있음).
3. 2번 조건을 만족하고(import만 또는 변경 0), 0~0-2번 확인이 끝났으면 apply를 승인한다. 확인 전에는 승인하지 않는다. 적용 뒤 다시 plan해서 `No changes`를 확인한다.

## 9. 승인 대기가 길어질 때

- plan job은 `dev-github-settings-plan` concurrency group을, apply job은 `dev-github-settings-apply` group을 쓴다.
- 승인 대기가 길어지면 대기 중인 plan run을 취소하고 다시 실행한다. 취소해도 GitHub 설정은 바뀌지 않는다(plan만 실행).
- 수동 apply run이 승인 대기 중이면 그 run을 취소한다. 승인된 plan이 오래되면 apply가 "stale plan"으로 실패하며, 그 경우 새로 plan한다.

## 10. carelog-be dev ruleset (1단계 제외, 2단계에서 켬)

- 1단계는 ruleset 리소스를 만들지 않는다(`dev_ruleset_ids`가 비어 있으면 생성되지 않는다). carelog-be의 `dev_ruleset_enabled`는 `false`다.
- 2단계에서 켜기 전에 확인할 것:
  - 기존 ruleset과 branch protection을 조회한다: `gh api repos/ranikun-labs/carelog-be/rulesets`, `gh api repos/ranikun-labs/carelog-be/branches/dev/protection`
  - 필수 상태 체크 이름을 확인한다(후보: PR CI job `test`).
  - bypass 대상을 확인한다(현재 코드는 bypass를 두지 않는다).
  - 확인이 끝나면 `dev_ruleset_enabled = true`로 바꾸는 PR을 연다.

## 11. 운영 규칙

- 이 13개 저장소의 기본 브랜치, dev 브랜치, environment, dev ruleset을 GitHub 화면에서 직접 바꾸지 않는다.
  바꿔야 하면 이 코드를 PR로 고친 뒤 apply한다. 화면에서 바꾸면 다음 plan에서 드리프트로 보인다.
- environment의 `environments` 목록에서 항목을 빼지 않는다. 환경 삭제는 그 환경의 secrets·variables까지 지운다. `prevent_destroy`로 막혀 있다.
- apply는 main에서만 실행한다.

## 12. 값의 출처와 미관리 항목

| 항목 | 현재 값 | 출처 | 상태 |
|---|---|---|---|
| 기본 브랜치 | 관찰: finance-harness-be·platform-services `main`, carelog-be `dev`, carelog-fe `main`, finance-harness-fe `master`. 코드 목표: finance-harness-be·platform-services `dev` | 관찰은 저장소 API 읽기, 목표는 2단계 | 관찰값(import)과 목표값(2단계). 2단계 전환 전 plan에 `~ branch`가 나오면 승인하지 않는다 |
| dev 브랜치 존재 | 관찰: carelog-be, carelog-fe, finance-harness-fe. 코드 목표: finance-harness-be·platform-services도 `dev_branch_exists = true` | 관찰은 저장소 API 읽기, 목표는 2단계 | carelog-be·carelog-fe·finance-harness-fe는 import. finance-harness-be·platform-services는 작업 세션이 만든 뒤 import |
| dev 브랜치 생성 | finance-harness-be, platform-services | RPL-499 전: Terraform 밖(수동 생성). RPL-499부터도 Terraform 밖에서 main HEAD로 만들고 import만 한다(`create_dev_branch = false`). 신규 7개는 cicd 세션이 2026-12-10에 만들었고, finance-harness-be는 Owner가 만든다(15번) | 2단계 작업 세션. 생성 전에는 plan을 실행하지 않는다(0번 전제) |
| environment 이름 | carelog-be 2개, finance-harness-be 3개, platform-services 4개 | 호출하는 `dev-ecs-release.yml`의 `dev-<service>-publish/deploy`, `dev-finance-auto-release` | 워크플로에서 확인 |
| environment 보호 설정(reviewer, 배포 브랜치, 우회, 자가 검토, 대기 시간) | 관리하지 않음(`ignore_changes`) | 현재 값 읽기 불가(403) | 2단계 이후 현재 값 확인 뒤 결정 |
| dev ruleset | 코드 목표: finance-harness-be·platform-services `dev_ruleset_enabled = true`, carelog-be·carelog-fe·finance-harness-fe `false` | 목표는 코드, 관찰은 아래 dev-protection 행 | ID(`dev_ruleset_ids`)가 없으면 ruleset 리소스는 생기지 않는다. carelog-be 켜기는 2단계(10번) |
| 필수 상태 체크 | carelog-be·finance-harness-be 후보 `test` | PR CI 워크플로의 job id `test` | 2단계에서 확인 |
| 필수 상태 체크 | platform-services, carelog-fe, finance-harness-fe 빈 목록 | platform-services는 매트릭스 job 이름이라 미확정 | TODO(2단계) |
| 배포 브랜치 정책 | finance `dev-finance-publish·deploy` main·dev, `dev-finance-auto-release` dev / platform `dev-gateway-*`, `dev-core-*` main·dev | Owner 수동 작업 세션 관찰값 | 코드 반영, ID는 Owner 보고서에서 import |
| 배포 브랜치 정책 (carelog-be) | dev만 (Owner 작업 세션 관찰, 2026-12-09) | Owner 작업 세션 관찰값 | ID로 import: 67525311(publish), 67525314(deploy) |
| Actions 변수(알려진 공백) | platform `DB_APPLIED_SHA_CORE`, finance `DB_APPLIED_SHA_FINANCE` | 마이그레이션 증거 값(Owner 작업 세션) | 코드에서 관리하지 않음. 변경은 근거 있는 리뷰 PR로만. 후속 PR에서 관리 편입 |
| dev-protection ruleset | 아직 생성하지 않음. 코드 목표는 finance·platform on, 나머지 off | 코드 목표 | Terraform은 ruleset ID를 `dev_ruleset_ids`에 넣은 뒤에만 관리한다. 그 전까지 ruleset 리소스는 없다 |
| state 버킷 KMS 키 | UNKNOWN | 이 세션에서 읽을 수 없음 | Owner 확인 |

## 13. 알려진 한계

- `prevent_destroy`와 `ignore_changes`는 1단계 리소스 범위를 제한한다. 기본값이 실제 설정과 다르면 첫 plan에 나온다. 승인하지 않는다.
- PR 단계에서는 plan을 실행하지 않는다. 실제 변경은 수동 실행의 Job Summary에서 본다.
- apply 승인이 두 번 필요하다(plan job, apply job).
- plan 파일은 artifact(보존 1일)로 넘긴다. 공개 저장소라 로그인한 누구나 내려받을 수 있다. 파일에는 비밀값이 없다(App 개인키와 토큰은 `ephemeral`로 빠진다). state 값은 plan에 포함될 수 있으므로 공개 범위를 Owner가 확인한다.
- S3 backend의 ListBucket 조건(prefix)이 `terraform init`에 충분한지는 AWS에 접근하지 못해 확인하지 못했다(NOT_RUN). 첫 실행에서 AccessDenied가 나면 그 권한을 추가하는 PR로 고친다.

## 14. 롤백

- 설정 롤백: 이전 커밋을 되돌리는 PR을 병합하고 apply를 실행한다.
- `dev-protection` ruleset을 제거하면 dev 보호가 풀린다. 롤백 전에 Owner 확인을 받는다.
- 기본 브랜치, dev 브랜치, environment 리소스는 `prevent_destroy`로 막혀 있다. 삭제가 필요하면 가드를 Owner 승인 PR로 먼저 제거한다.

## 15. 남은 main 전용 저장소의 dev 흐름 전환 (RPL-499)

- 대상: finance-harness-be(dev 브랜치를 Terraform이 새로 만든다), 문서·아키텍처 6개(harness-foundation-docs, finance-harness-docs, finance-harness-architecture, carelog-architecture, shared-ai-architecture, react-product-foundation).
- 신규 7개의 dev 브랜치는 Terraform 밖에서 만들었고 import만 한다(`dev_branch_exists = true`, `create_dev_branch = false`).
- 기본 브랜치: react-product-foundation만 dev로 바꾼다. 문서 5곳과 design-system은 main을 유지한다.
- dev-protection ruleset: 문서 5곳과 react-product-foundation에 새로 만든다(`dev_ruleset_create`, 기존 ID 없음). 내용은 PR 필수, 승인 0건(`var.dev_required_approvals` 기본값 0), 필수 체크 없음, 우회 없음이다. design-system은 비공개 저장소라 무료 플랜에서 ruleset API가 403이므로 만들지 않는다.
- apply 전 확인: 문서 6곳(문서 5곳과 react-product-foundation)에 이름이 `dev-protection`인 ruleset이 이미 있으면 create가 충돌한다. 2026-12-10 조회 결과 기존 ruleset은 `knowledge-check required`뿐이었다(이름이 달라 충돌 없음). apply 직전에 다시 확인한다.
- 제외: platform-infra. 이 저장소는 main push가 DEV 인프라 apply와 이 설정 apply의 기준이고, 배포 environment가 main 전용이며, App 설치 대상에서 제외하는 것이 쓰기 경계다(4번, 5번 2번 항목). 제외 제안은 PR 본문에 있다.
- 앱 설치 범위: 토큰 발급 대상 저장소 목록이 13개로 늘었다(oh-my-ai 포함). Owner가 App 설치 범위에 신규 7개를 추가하기 전에는 plan·apply의 토큰 발급이 실패한다(fail-closed).
- 권한 이력: 2026-12-09에 apply 토큰의 contents를 write로 올렸다가(Terraform이 브랜치를 만들 계획), 2026-12-10에 브랜치를 Terraform 밖에서 만들기로 바꾸면서 read로 되돌렸다. 현재 App에 Contents 쓰기 권한은 필요 없다.
- apply 전 확인: finance-harness-be의 `FINANCE_DEV_AUTO_RELEASE_ENABLED` 등 자동 배포 변수가 false 또는 미설정인지 본다. dev 브랜치가 생기는 push가 `dev-release.yml`을 트리거할 수 있다(게이트가 fail-closed지만 값은 미확인).
- 범위 정합화(2026-12-10, Owner "진행"):
  - cicd 세션이 dev 브랜치를 main HEAD에서 직접 만들었다(git push). 대상: harness-foundation-docs, finance-harness-docs, finance-harness-architecture, carelog-architecture, shared-ai-architecture, react-product-foundation, design-system. Terraform은 이 브랜치를 import만 한다(`dev_branch_exists = true`, `create_dev_branch = false`).
  - finance-harness-be: 기존 dev ruleset 29070602의 필수 체크 "test"가 dev ref 생성 자체를 막는다(GH013, bypass 없음). Owner가 apply 전에 ruleset을 잠시 끄거나(enforcement disabled) 우회를 넣고 main HEAD에서 dev를 만든 뒤 원래대로 되돌린다. 그 전에는 plan을 실행하지 않는다(기본 브랜치 dev 전환이 실패한다).
  - design-system을 추가했다(기본 브랜치 main 유지, ruleset 끔). 비공개 저장소라 무료 플랜에서 ruleset API가 403이다.
  - 권한 축소: 브랜치를 Terraform이 만들지 않으므로 apply 토큰의 contents를 다시 읽기로 돌렸다. App에 Contents 쓰기는 필요 없다. 토큰 대상 저장소는 13개다(oh-my-ai 포함).

## 16. oh-my-ai 브랜치 보호 (RPL-499, RPL-393 comment 11415)

- 목적: oh-my-ai의 master·main·dev 보호가, 기본 브랜치를 dev로 바꾸는 날 빠지거나 다른 브랜치 규칙이 붙는 사고를 막는다.
- 결론: `protect-master`는 Terraform에서 뺀다. provider 6.13.0은 `require_extra_approval_for_unattributed_changes`(현재 `true`) 필드를 지원하지 않는다. Terraform이 이 ruleset을 가져오거나 PUT하면 그 값이 사라질 수 있다.
- 그래서 master 보호는 Owner 승인 아래 GitHub REST로 수동 관리한다. Terraform은 main·dev 보호만 관리한다.
- 현재 상태(2026-12-10 관찰, 읽기 전용): 기본 브랜치 master, dev 브랜치 존재, main 없음(404), ruleset `protect-master`(ID 28459557) 1개, 대상 `~DEFAULT_BRANCH`.

### 관리 경계

| ruleset | 대상 ref | 관리 주체 | 내용 |
| --- | --- | --- | --- |
| protect-master | `refs/heads/master` | 수동 (GitHub REST, Owner 승인) | Terraform 코드에 없다. 가져오기·PUT을 Terraform으로 하지 않는다. |
| protect-main | `refs/heads/main` | Terraform | 새로 만든다. 병합 방식 merge, 필수 체크 2개. |
| protect-dev | `refs/heads/dev` | Terraform | 새로 만든다. 병합 방식 rebase, 필수 체크 2개. |

- Terraform은 코드에 없는 ruleset을 건드리지 않는다. 그래서 protect-master 변경은 plan에 나타나지 않는다. 감시는 아래 드리프트 점검으로만 한다.
- provider가 이 필드를 지원하게 되면: import 후 plan이 `No changes`인지 확인하고, 맞으면 Terraform으로 옮기고 이 절을 고친다.

### 먼저 할 일: protect-master의 대상 ref를 master로 고정

- 문제: 현재 protect-master는 `~DEFAULT_BRANCH`를 대상으로 한다. 기본 브랜치를 dev로 바꾸면 master 보호가 빠지고, dev가 master의 규칙(rebase 병합, 필수 체크, 승인 설정)을 받는다.
- 해결: 기본 브랜치를 바꾸기 전에 대상을 `refs/heads/master`로 고정한다. 대상 필드만 바꾼다. 나머지 규칙·필드·`require_extra_approval_for_unattributed_changes`는 그대로 둔다.
- 임시 파일은 저장소 밖에 둔다. 아래 `S`는 `S="$(mktemp -d)"`로 만든 디렉터리이고, 끝나면 지운다. 저장소에 커밋하지 않는다.

(a) 현재 값을 저장한다.

```
gh api repos/ranikun-labs/oh-my-ai/rulesets/28459557 > "$S/before.json"
```

(b) PUT 본문을 만든다. 읽기 전용 키만 빼고, include만 바꾼다.

```
jq -S 'del(.id,.node_id,.source,.source_type,.created_at,.updated_at,.current_user_can_bypass,._links)
  | .conditions.ref_name.include = ["refs/heads/master"]' "$S/before.json" > "$S/put-master.json"
```

(c) PUT한 뒤 GET해서 이전 값과 비교한다. 차이는 include 한 줄뿐이어야 한다. 다르면 롤백한다.

```
gh api -X PUT repos/ranikun-labs/oh-my-ai/rulesets/28459557 --input "$S/put-master.json"
gh api repos/ranikun-labs/oh-my-ai/rulesets/28459557 > "$S/after.json"
N='del(.id,.node_id,.source,.source_type,.created_at,.updated_at,.current_user_can_bypass,._links)'
diff <(jq -S "$N" "$S/before.json") <(jq -S "$N" "$S/after.json")
```

- 롤백: `before.json`에서 같은 `del(...)`만 적용한 본문(include 변경 없음, 즉 `~DEFAULT_BRANCH` 유지)을 같은 PUT으로 보낸다. 그 뒤 GET과 diff로 이전 값과 같은지 확인한다.
- 주의: (a)와 (c) 사이에 다른 사람이 ruleset을 바꾸면 diff에 그 변경도 나온다. 그 경우 PUT을 멈추고 Owner에게 확인한다.

### 드리프트 점검 (읽기 전용, 각 단계 전후에 실행)

- 점검 1, protect-master 기대값(대상 `refs/heads/master`, 활성, 추가 승인 설정 `true`):

```
gh api repos/ranikun-labs/oh-my-ai/rulesets/28459557 | jq -e '
  .target == "branch" and .enforcement == "active"
  and .conditions.ref_name.include == ["refs/heads/master"]
  and ([.. | objects | .require_extra_approval_for_unattributed_changes? | select(. != null)] | index(true) != null)' >/dev/null \
  && echo "protect-master: 기대값 일치" || echo "protect-master: DRIFT"
```

- 점검 2, 저장소의 ruleset 목록과 활성 여부:

```
gh api repos/ranikun-labs/oh-my-ai/rulesets --jq '.[] | "\(.name) \(.enforcement)"'
```

- 1단계 전에는 점검 1이 `DRIFT`를 낸다(현재 대상이 `~DEFAULT_BRANCH`). 정상이다. 1단계 뒤에는 `일치`여야 한다.
- 점검 1은 `update` 규칙 여부를 보지 않는다. master 쓰기 차단(아래 "나중 단계")을 켜면 점검에 `update` 확인을 추가한다.

### 적용 순서 (Owner, 보호 공백 없이)

0. 전제: GitHub App 설치 범위에 `oh-my-ai`를 추가한다(아래 차단 항목 1).
1. protect-master 대상을 master로 고정한다(위 (a)~(c)). 점검 1이 `일치`인지 본다.
2. dev 재정렬과 main 생성. 별도 Owner 승인이 필요하다. protect-dev가 없는 이 시점에만 한다.
   - (a) 승인 기록에 이전 dev SHA(`<previous>`)와 목표 SHA(`<target>`)를 정확히 적는다. 목표 SHA는 이 런북에 고정하지 않는다. Owner 승인에서 받는다.
   - (b) 실행 전 확인. 하나라도 다르면 중단하고 Owner에게 다시 확인한다.
     - 백업 ref가 이전 dev SHA를 가리키는지 본다: `git ls-remote origin claude/affectionate-darwin-cmqwsu-dev-backup-20261210 chore/archive-dev-20261202`
     - 현재 dev가 이전 dev SHA인지 본다: `git ls-remote origin refs/heads/dev`
     - 목표 SHA의 필수 체크가 success인지 본다. 같은 이름의 실행이 여러 개면 가장 최근 실행만 본다. 필수 이름은 `All scripts/test-* on Node 22`, `validate-source`다.
       - 명령: `gh api "repos/ranikun-labs/oh-my-ai/commits/<target>/check-runs?per_page=100" --jq '.check_runs | group_by(.name) | map(max_by(.started_at) | {name, status, conclusion})'`
       - `validate-source`는 pull_request 이벤트에서만 실행된다. 그래서 목표 커밋을 만든 PR에서 확인한다. 그 PR에 기록이 없으면 `UNKNOWN`으로 적고 Owner에게 알린다.
   - (c) 이 재정렬은 dev에만 있는 커밋 38개를 dev에서 뺀다. 이 커밋들은 백업 ref에만 남는다. Owner는 승인 전에 이 38개를 옮길지(RPL-499 하위 작업) 버릴지 결정한다.
     - 근거(2026-12-10, GitHub compare API): merge base `2ac322a6d7f009bce65032a72658485c3bbfa844`, dev는 master보다 38 커밋 앞서고 616 커밋 뒤처진 `diverged` 상태다.
     - 재확인: `gh api repos/ranikun-labs/oh-my-ai/compare/master...dev --jq '{status,ahead_by,behind_by}'`
     - 주의: 로컬 shallow clone에서 `git merge-base`를 돌리면 잘못된 결과(빈 값)가 나온다. 공통 조상 판단은 GitHub API로 한다.
     - 이 절차는 dev를 master에 병합하지 않는다. `--allow-unrelated-histories`도 쓰지 않는다.
   - (d) 먼저 `git fetch origin <target>`로 목표 객체를 로컬에 가져온다. SHA로 push하려면 객체가 로컬에 있어야 한다. 그다음 lease로 이전 SHA를 확인하며 dev를 옮긴다: `git push --force-with-lease=dev:<previous> origin <target>:refs/heads/dev`. protect-dev(3단계)를 만들기 전에 해야 한다. 만든 뒤에는 ruleset이 force push를 막는다.
   - (e) `git fetch origin <target>` 후 main을 새 ref로 만든다(force 없음): `git push origin <target>:refs/heads/main`
   - (f) 검증: `git ls-remote origin refs/heads/dev refs/heads/main`에서 두 ref가 모두 목표 SHA인지 본다.
     - 롤백(dev): `git fetch origin refs/heads/<백업 ref>`로 이전 SHA 객체를 가져온 뒤 `git push --force-with-lease=dev:<target> origin <previous>:refs/heads/dev`. 이전 SHA는 백업 ref에서 확인한다. 3단계 전에만 된다. 3단계 뒤에는 protect-dev가 막으므로 ruleset 일시 중지를 별도 승인해야 한다.
     - 롤백(main): main은 새로 만든 ref라 삭제가 필요하다. 별도 Owner 승인으로 한다.
   - 기본 브랜치는 아직 master다. 이 단계에서 바꾸지 않는다.
   - 백업 ref `claude/affectionate-darwin-cmqwsu-dev-backup-20261210`과 `chore/archive-dev-20261202`는 38개 커밋 결정이 끝날 때까지 삭제하거나 옮기지 않는다. 이 둘이 롤백과 38개 복구의 유일한 출처다.
3. Terraform apply로 protect-main·protect-dev를 만든다. import는 없다.
   - plan에 생성 2개 외의 변경(특히 `oh-my-ai/protect-master`)이 있으면 중단한다.
   - protect-main·dev가 생기면 dev는 force push와 삭제가 막힌다. 정렬(2단계)은 이미 끝난 뒤다.
4. 검증: 점검 1·2가 모두 정상이고 세 ruleset(master·main·dev)이 `active`인지 본다. main·dev PR이 필수 체크(`All scripts/test-* on Node 22`, `validate-source`)를 요구하는지 확인한다(차단 항목 4).
5. 마지막: 기본 브랜치를 dev로 바꾼다. 1~4가 모두 끝난 뒤에만 한다. 기본 브랜치 변경은 `default_branch = "dev"` PR로 하고 apply한다. 이 시점에도 protect-master는 `refs/heads/master`를 그대로 가리킨다.

### 나중 단계 (별도 Owner 승인): master 읽기 전용화

- `update` 규칙을 master에 넣으면 master로의 모든 push가 막힌다(Owner 포함).
- 전제: oh-my-ai의 워크플로와 릴리스 스크립트가 master로 push하거나 master에서 실행되는지 확인한다. 현재 확인하지 않았다(UNKNOWN). 확인 전에는 하지 않는다.
- 방법: 위 (a)~(c)와 같다. 본문 `rules` 배열에 `{"type":"update"}`를 더한 뒤 PUT하고 GET과 diff로 확인한다. 롤백은 `before.json` 본문 PUT이다.

### apply 전 차단 항목

1. GitHub App 설치 범위에 `oh-my-ai`가 없으면 토큰 발급이 실패한다(fail-closed). 설치 범위를 먼저 넓힌다(13번째 저장소).
2. 해결됨: provider 필드 문제는 protect-master를 Terraform 밖으로 빼서 피했다. 대신 수동 PUT에서 필드가 사라지는 일은 (c)의 diff로 막는다.
3. `update` 규칙(나중 단계)은 master로의 push를 막는다. 자동화가 master로 push하는지 확인하지 않았다(UNKNOWN).
4. 필수 체크 이름 `All scripts/test-* on Node 22`, `validate-source`가 main·dev PR에서 실행되는지 확인하지 않았다(UNKNOWN). 실행되지 않으면 main·dev PR이 영원히 대기한다.

### 제한

- Terraform의 protect-main·protect-dev 본문은 mock 테스트(`extra_rulesets.tftest.hcl`)로만 확인했다. 실제 GitHub plan은 이 PR에서 확인하지 않았다.
- Terraform 밖의 protect-master는 plan이 감시하지 않는다. 변경 감지는 드리프트 점검에만 의존한다(숨은 비용).
- `prevent_destroy`가 있어 코드에서 항목을 빼도 ruleset은 지워지지 않는다. 삭제는 별도 PR로 한다.
