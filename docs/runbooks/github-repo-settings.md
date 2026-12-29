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
  - 수동 실행(main 전용). plan job → 변경 요약(주소·행위·개수·보호 리소스 속성 이름)을 Job Summary에 출력 → 상세와 digest를 비공개 S3 prefix(`plans/github-settings/`)에 저장 → 승인 → apply job. 승인된 plan 파일만 적용한다(재계획 없음).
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
  - 토큰은 `repositories`로 13개 저장소에만 범위를 좁힌다(RPL-499 전에는 5개, 신규 7개와 oh-my-ai 1개 추가 뒤 13개). plan job은 읽기, apply job은 쓰기 권한을 받는다.
  - `github_token` 변수는 `ephemeral = true`다. 저장된 plan을 apply할 때 새 토큰을 넣어도 충돌하지 않는다(Terraform 1.10+).
- AWS 인증(F2): S3 state를 읽고 쓰려면 AWS 역할이 필요하다. 이 PR은 전용 OIDC 역할을 코드로 추가했다(Owner 결정 2026-12-08).
  - 역할: `ranikun-dev-github-settings-state`. 신뢰는 `dev-github-settings` environment의 sub 하나뿐이다(immutable ID 형식, 기존 CI 역할과 같은 패턴).
  - 권한: state 키 `dev/github-repo-settings/terraform.tfstate`와 `.tflock`에만 GetObject, PutObject, DeleteObject. ListBucket은 그 prefix 조건으로만.
  - 권한 경계(boundary): 없음. 기존 CI 역할과 같다.
  - KMS: UNKNOWN. 버킷 암호화 키를 이 세션에서 읽을 수 없다. kms 권한은 주지 않았다. CMK를 쓰면 그 키 하나의 Encrypt, Decrypt를 따로 추가한다.
  - 역할 확인(2026-12-11, AWS get-role): 역할이 존재한다. 생성일은 2026-12-09다. trust sub는 platform-infra environment `dev-github-settings`와 일치한다. 이 PR은 apply하지 않았다.
- 현재 상태: 역할은 생성돼 있다(위 확인). 환경 변수 `GH_SETTINGS_AWS_ROLE_ARN`의 등록 여부는 이 확인 범위 밖이라 UNKNOWN이다. 등록 전까지 plan과 apply는 AWS init에서 실패한다.
  Owner 결정(2026-12-08): 전용 OIDC 역할 추가. 이 PR이 구현했다. 환경 변수 등록 전에는 동작하지 않는다.

## 5. Owner가 할 일 (순서대로)

1. 0번 게이트: environment `dev-github-settings`의 보호를 확인하고, 없으면 만든다(검토자 Owner, self-review 끔, 관리자 우회 끔, 배포 브랜치 `main` only).
1-1. (필수) Claude App 권한 확인: 위 4번의 (b) 항목. platform-infra에 `Deployments: write`와 `Administration: write`가 없는지 조직 설치 화면에서 확인한다. 확인 전에는 apply를 승인하지 않는다.
2. GitHub App 생성(ranikun-labs 소유)
   - 권한(Repository permissions): Administration RW, Contents R, Metadata R, Actions R. 이 넷만 둔다(Contents 쓰기는 주지 않는다. dev 브랜치는 Terraform 밖에서 만들고 import만 한다)(Environments, Variables, Deployments는 주지 않는다).
     - environment와 배포 브랜치 정책 endpoint는 Administration 권한이 필요하다. Environments 권한은 environment secret·variable용이라 필요 없다.
     - Actions 읽기는 provider가 environment와 배포 브랜치 정책을 읽을 때 쓴다(7번).
   - 설치 대상: finance-harness-be, platform-services, carelog-be, carelog-fe, finance-harness-fe 5개 저장소. RPL-499부터는 15번의 신규 7개(문서 5곳, react-product-foundation, design-system)를 더한 12개, 여기에 oh-my-ai를 더한 13개
   - Variables 권한은 필요 없다(이 코드는 Actions 변수를 관리하지 않는다).
   - 확인(RPL-402): App이 `platform-infra`에 설치되어 있지 않은지 확인한다. 설치 목록에 `platform-infra`가 없어야 한다.
     - 이유: App 권한(Administration RW 등)은 App 단위다. 이 저장소 범위를 막는 것은 설치 범위뿐이다. 설치되어 있으면 CI가 이 environment의 보호 규칙을 스스로 바꿀 수 있다.
     - 참고: 보호 검사 스크립트는 `github.token`으로 읽으므로 이 App 설치 여부와 무관하다. 이 항목은 쓰기 경계를 위한 것이다.
     - 확인 위치: GitHub 설정 → Installed GitHub Apps → 해당 App → Repository access(13개 저장소만 선택, RPL-499 전에는 5개).
3. 시크릿과 변수 등록: 위 environment에 `GH_SETTINGS_APP_ID`, `GH_SETTINGS_APP_PRIVATE_KEY`를 secret으로, `GH_SETTINGS_AWS_ROLE_ARN`을 variable로 둔다.
4. 저장소 secret 정리(아래 6번)
5. (확인됨, 2026-12-11) 역할 `ranikun-dev-github-settings-state`은 2026-12-09에 생성돼 있다. bootstrap root(`environments/dev/github-terraform-apply`) 적용은 IAM 변경이라 별도 승인이 필요했다. 생성된 역할 ARN은 3번 변수에 넣는다(3번 등록 여부는 UNKNOWN).
6. `actions/create-github-app-token` SHA 고정(아래 7번)
7. 승인 흐름 확인: 한 번의 apply에 승인이 두 번 필요하다(plan job, apply job). 승인은 plan job의 Job Summary(변경 요약)와 비공개 S3 상세(`.txt`, digest 확인)를 본 뒤에 한다. 확인 방법은 Job Summary의 '비공개 보관' 절을 따른다.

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
  - Carelog DEV는 적용 SHA를 SSM 파라미터 `/ranikun/dev/carelog/db-applied-sha`에서 읽는다(RPL-387). `DB_APPLIED_SHA_CARELOG` 변수는 검증된 SSM 경로 배포 뒤에만 지운다. 시드와 절차는 `environments/dev/release/README.md`를 따른다.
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
1. 0~0-2번 완료 후 `dev-github-settings-apply`를 main에서 수동 실행한다. plan job의 Job Summary를 열고 보호 리소스 변경(ruleset·branch protection·environment)을 확인한다.
2. 변경 목록을 본다. 기대 결과는 "import만 있거나 변경 0"이다(기존 리소스를 가져오는 것만 있음).
   - 승인 금지: 아래 중 하나라도 나오면 승인하지 않는다.
     - `~ branch` 또는 `~ branch_pattern`(기본 브랜치나 배포 브랜치 정책이 목표값과 다름)
     - `+ create`(import가 빠졌거나 리소스가 새로 생김). 단 RPL-541 기대 계획의 create 1건(`oh-my-ai/ai-review`의 dev 배포 정책)은 예외다. 18번 절의 기대 목록과 정확히 같을 때만 허용한다.
     - update 또는 delete. 단 RPL-541 기대 계획의 update 1건(`github_repository_environment.managed["oh-my-ai/ai-review"]`)은 예외다. 18번 절과 같을 때만 허용한다.
   - `will be created`가 기존 리소스(기본 브랜치, dev 브랜치, environment, 배포 브랜치 정책)에 나오면 import가 빠진 것이다. 승인하지 않는다. 단 18번 절의 `oh-my-ai/ai-review` dev 배포 정책 create 1건은 예외다.
   - RPL-647 예외: `platform-services/dev-lambda-document-hub` 환경 create 1건과 그 `dev` 배포 정책 create 1건만 허용한다. 적용 직전에 이 환경이 GitHub에 없음을 화면에서 확인한 경우에만 해당한다. 다른 create·update·delete가 있으면 승인하지 않는다.
   - RPL-647 C안 `dev-lambda`(platform-services, oh-my-ai): 저장소별 DEV 공용 배포 environment다. 배포 브랜치 `dev`만, 관리자 우회 금지, 승인자 0명(Owner 결정, `allow_no_reviewers`는 `dev-lambda`에서만 허용), 삭제 방지(`prevent_destroy`)다. Finance·Carelog 환경은 이 목록에 없다.
     - `dev-lambda` 관련 허용 create는 4건이다: `platform-services/dev-lambda`와 `oh-my-ai/dev-lambda`의 environment 2건, 그 `dev` 배포 정책 2건. 위 `dev-lambda-document-hub` 예외 1건과는 별개다. 그 밖의 create·update·delete가 있으면 승인하지 않는다.
     - 같은 이름의 environment가 GitHub에 이미 있으면 적용하지 않는다. 가져오지 않고 적용하면 기존 승인자와 보호를 덮어쓴다. 가져오기(import)는 별도로 검토한 뒤 정한다.
     - 적용 전 존재 여부는 UNKNOWN(GitHub 읽기 403)이다. 화면에서 확인한다.
     - 이 environment에는 실행 비밀값을 넣지 않는다. 함수 실행 설정은 SSM이다.
     - `DEV_AWS_ACCOUNT_ID`는 코드가 만들지 않는다. 저장소 또는 environment variable로 수동 설정한다(`environments/dev/release/README.md`). `dev-lambda`에 이 값이 있는지는 UNKNOWN(GitHub 읽기 403).
   - `github_repository_ruleset`이 나오면 1단계에서는 잘못된 것이다(`dev_ruleset_ids`가 비어 있으면 나오지 않아야 한다). 승인하지 않는다.
   - 파괴 게이트가 실패하면 승인하지 않는다(삭제·교체 있음).
3. 2번 조건을 만족하고(import만 또는 변경 0), 0~0-2번 확인이 끝났고, 내려받은 `.txt`·`.json`의 SHA-256이 plan job Job Summary의 `SHA-256(상세 .txt)`·`SHA-256(plan .json)` 값과 같을 때만 apply를 승인한다(S3에 저장된 digest와 비교하지 않는다). 확인 전에는 승인하지 않는다. 적용 뒤 다시 plan해서 `No changes`를 확인한다.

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
| Actions 변수(carelog 전환 중) | carelog-be `DB_APPLIED_SHA_CARELOG` | SSM `/ranikun/dev/carelog/db-applied-sha`(Terraform 생성, 값은 Terraform 미관리)가 단일 소스 | SSM 경로 배포 검증 뒤에만 변수 삭제. 시드는 Owner 승인 후 수동 `put-parameter` (`environments/dev/release/README.md`) |
| dev-protection ruleset | 아직 생성하지 않음. 코드 목표는 finance·platform on, 나머지 off | 코드 목표 | Terraform은 ruleset ID를 `dev_ruleset_ids`에 넣은 뒤에만 관리한다. 그 전까지 ruleset 리소스는 없다 |
| state 버킷 KMS 키 | UNKNOWN | 이 세션에서 읽을 수 없음 | Owner 확인 |

## 13. 알려진 한계

- `prevent_destroy`와 `ignore_changes`는 1단계 리소스 범위를 제한한다. 기본값이 실제 설정과 다르면 첫 plan에 나온다. 승인하지 않는다.
- PR 단계에서는 plan을 실행하지 않는다. 실제 변경은 수동 실행의 Job Summary에서 본다.
- apply 승인이 두 번 필요하다(plan job, apply job).
- plan 파일과 상세는 Artifact로 넘기지 않는다(공개 저장소). apply workflow의 plan job이 state 버킷의 `plans/github-settings/<run>-<attempt>.(tfplan|txt|json)`에 둔다.
- 로그 저장: apply workflow의 plan job은 `init-log.txt`, `plan-log.txt`를, apply job은 `apply-init-log.txt`, `apply-log.txt`를 같은 prefix에 저장한다(실패해도 저장한다). 보고 전용 plan workflow(`dev-github-settings-plan.yml`)는 로그를 저장하지 않는다. 그 실패 로그는 러너에서 폐기된다(한계).
- 공개 로그에는 고정 문구와 종료 코드만 남는다. 원문과 오류 제목은 공개하지 않는다.
- 상세 확인(AWS 접근 권한이 있는 Owner): plan job Job Summary의 `SHA-256(상세 .txt)`와 `SHA-256(plan .json)`을 적어 두고, `aws s3 cp "s3://$STATE_BUCKET/plans/github-settings/<run>-<attempt>.txt" plan.txt`로 받은 파일의 digest가 같은지 `sha256sum plan.txt`로 확인한다. `STATE_BUCKET`은 state 버킷 이름을 담은 변수다.
- 무결성: S3의 `.txt`·`.json`은 tfplan과 같은 쓰기 경계에 있어 함께 바뀔 수 있다. 그래서 S3에 저장된 어떤 digest 파일도 신뢰 근거가 아니며, plan job은 digest 목록 파일을 S3에 올리지 않는다. 신뢰 근거는 plan job의 Job Summary와 job output의 digest다. apply job은 `.txt`·`.json`을 내려받아 이 digest와 대조하고, 어긋나면 apply 전에 멈춘다(필수 선행 조건).
- 파일에는 비밀값이 없다(App 개인키와 토큰은 `ephemeral`로 빠진다). state 값은 plan 상세에 포함될 수 있으므로 버킷 접근 범위를 Owner가 확인한다.
- prefix 권한(`plans/github-settings/*`)은 IAM root 변경을 Owner가 apply한 뒤에만 작동한다(선행 apply 필요).
- lifecycle 만료(설정 시 7일) 안에 검토한다. 만료된 객체는 apply 단계에서 실패로 멈춘다(fail-closed).
- S3 backend의 ListBucket 조건(prefix)이 `terraform init`에 충분한지는 AWS에 접근하지 못해 확인하지 못했다(NOT_RUN). 첫 실행에서 AccessDenied가 나면 그 권한을 추가하는 PR로 고친다.

## 14. 롤백

- 설정 롤백: 이전 커밋을 되돌리는 PR을 병합하고 apply를 실행한다.
- `dev-protection` ruleset을 제거하면 dev 보호가 풀린다. 롤백 전에 Owner 확인을 받는다.
- 기본 브랜치, dev 브랜치, environment 리소스는 `prevent_destroy`로 막혀 있다. 삭제가 필요하면 가드를 Owner 승인 PR로 먼저 제거한다.

## 15. 남은 main 전용 저장소의 dev 흐름 전환 (RPL-499)

- 대상: finance-harness-be(dev 브랜치는 Terraform이 아니라 Owner가 만들고 Terraform은 import만 한다, 아래 범위 정합화 참고), 문서·아키텍처 6개(harness-foundation-docs, finance-harness-docs, finance-harness-architecture, carelog-architecture, shared-ai-architecture, react-product-foundation).
- 신규 7개의 dev 브랜치는 Terraform 밖에서 만들었고 import만 한다(`dev_branch_exists = true`, `create_dev_branch = false`).
- 기본 브랜치: main 유지(Owner 결정: 문서·아키텍처 저장소와 react-product-foundation은 main 전용). react-product-foundation은 dev로 바꾸지 않는다. 이미 만든 dev 브랜치는 유지한다. design-system도 main을 유지한다.
- dev-protection ruleset: 만들지 않는다(Owner 결정: 문서·아키텍처 저장소와 react-product-foundation은 main 전용). design-system도 비공개 저장소라 무료 플랜에서 ruleset API가 403이므로 만들지 않는다.
- apply 전 확인: ruleset을 새로 만들지 않으므로 `dev-protection` 충돌 확인은 필요 없다. 2026-12-10 조회 결과 기존 ruleset은 `knowledge-check required`뿐이었다(참고).
- 제외: platform-infra. 이 저장소는 main push가 DEV 인프라 apply와 이 설정 apply의 기준이고, 배포 environment가 main 전용이며, App 설치 대상에서 제외하는 것이 쓰기 경계다(4번, 5번 2번 항목). 제외 제안은 PR 본문에 있다.
- 앱 설치 범위: 토큰 발급 대상 저장소 목록이 13개로 늘었다(신규 7개 + oh-my-ai). Owner가 App 설치 범위에 oh-my-ai를 추가하기 전에는 plan·apply의 토큰 발급이 실패하고, 발급 실패는 모든 제품 저장소의 plan·apply를 함께 막는다(fail-closed).
- 권한 이력: 2026-12-09에 apply 토큰의 contents를 write로 올렸다가(Terraform이 브랜치를 만들 계획), 2026-12-10에 브랜치를 Terraform 밖에서 만들기로 바꾸면서 read로 되돌렸다. 현재 App에 Contents 쓰기 권한은 필요 없다.
- apply 전 확인: finance-harness-be의 `FINANCE_DEV_AUTO_RELEASE_ENABLED` 등 자동 배포 변수가 false 또는 미설정인지 본다. dev 브랜치가 생기는 push가 `dev-release.yml`을 트리거할 수 있다(게이트가 fail-closed지만 값은 미확인).
- 범위 정합화(2026-12-10, Owner "진행"):
  - cicd 세션이 dev 브랜치를 main HEAD에서 직접 만들었다(git push). 대상: harness-foundation-docs, finance-harness-docs, finance-harness-architecture, carelog-architecture, shared-ai-architecture, react-product-foundation, design-system. Terraform은 이 브랜치를 import만 한다(`dev_branch_exists = true`, `create_dev_branch = false`).
  - finance-harness-be: 기존 dev ruleset 29070602의 필수 체크 "test"가 dev ref 생성 자체를 막는다(GH013, bypass 없음). Owner가 apply 전에 ruleset을 잠시 끄거나(enforcement disabled) 우회를 넣고 main HEAD에서 dev를 만든 뒤 원래대로 되돌린다. 그 전에는 plan을 실행하지 않는다(기본 브랜치 dev 전환이 실패한다).
  - design-system을 추가했다(기본 브랜치 main 유지, ruleset 끔). 비공개 저장소라 무료 플랜에서 ruleset API가 403이다.
  - 권한 축소: 브랜치를 Terraform이 만들지 않으므로 apply 토큰의 contents를 다시 읽기로 돌렸다. App에 Contents 쓰기는 필요 없다. 토큰 대상 저장소는 13개다(RPL-499 oh-my-ai 추가 뒤).

## 16. oh-my-ai 브랜치 보호 (RPL-499)

목표: oh-my-ai의 기본 브랜치(master) 보호를 Terraform 소유로 옮긴다. 단계마다 별도 Owner Apply 게이트다.

### 16-1. 1단계: import만 (이 커밋, 변경 0 목표)

- `repositories`에 `oh-my-ai`를 추가했다. 기본 브랜치 `master`, dev 브랜치 존재(`dev_branch_exists = true`).
- 기존 ruleset `protect-master`(ID 28459557)를 `extra_rulesets`의 `ruleset_id`로 import한다(루트 `imports.tf`의 기존 generic 경로). 새 import 블록은 없다.
- 본문은 live 조회값과 같다: `~DEFAULT_BRANCH`, deletion, non_fast_forward, PR 승인 0, 병합 `rebase`만, 필수 체크 `All scripts/test-* on Node 22`·`validate-source`, strict false, bypass 0, update 없음.
- 알려진 provider 공백(6.13.0): `require_extra_approval_for_unattributed_changes = true`는 모델링하지 못한다. plan은 이 속성을 보지 못하므로 0 변경이 나온다.
  - 위험: 이 ruleset이 나중에 PUT으로 다시 쓰이면 이 속성이 빠질 수 있다(미승인 변경 추가 승인 요구가 꺼진다).
  - 대응: 28459557을 건드리는 apply는 Owner가 GitHub 화면에서 값을 재확인한 뒤에만 한다. 이 ruleset의 본문 변경은 1단계 범위 밖이다.
- 토큰 대상 저장소 13개: plan·apply `repositories`에 `oh-my-ai`를 추가했다(`platform-infra`는 넣지 않는다).
- 순서 게이트(필수): App 설치 범위에 oh-my-ai를 추가하기 전에는 이 커밋을 병합하지 않는다. 병합 뒤 토큰 발급이 실패하면 모든 제품 저장소의 plan·apply가 막힌다.
- Owner 실행 절차는 아래 16-4 번들을 따른다.

### 16-2. 2단계: 명시 대상 ruleset 정의 (별도 커밋, Owner Apply 게이트)

- 정의만 추가한다: `protect-master-ref`(refs/heads/master), `protect-dev`(refs/heads/dev), `protect-main`(refs/heads/main). 본문은 protect-master와 같다(deletion, non_fast_forward, PR 승인 0, 필수 체크 2개, bypass 0).
- 병합 방식 계약: `protect-master-ref`와 `protect-dev`는 rebase만, `protect-main`은 merge만 허용한다(dev -> main 승격). 값은 `environments/dev/github-repo-settings/variables.tf`의 `oh-my-ai` 블록이 기준이다. 회귀 검사: `.github/scripts/test_oh_my_ai_branch_contract.py`.
- 각 항목은 `enabled = false`라 리소스가 0개다. plan은 바뀌지 않는다(1단계 plan과 같다).
- 켜는 변경(`enabled = true`)은 별도 커밋과 별도 Owner Apply 게이트다. 켜기 전 확인: dev·main에 대한 PR 체크가 이 두 이름으로 보고되는지(baseline-all-tests 워크플로가 dev·main PR에서 실행된다), 직접 push를 쓰는 자동화가 없는지.
- 28459557(`~DEFAULT_BRANCH`)은 이 단계에서 바꾸지 않아 보호 공백이 없다. 중복 적용(master 두 겹)은 허용한다.
- 숨은 비용: dev·main이 PR 전용이 되면 직접 push 흐름이 막힌다.
- 되돌리기 한계: 모듈의 extra ruleset은 `prevent_destroy = true`다. `enabled = false`로 바꾸면 삭제 대신 plan이 오류로 멈춘다(삭제되지 않는다). 실제로 지우려면 별도 PR에서 lifecycle을 풀고 삭제 plan을 Owner가 승인해야 한다. 임시 해제용 수동 절차는 쓰지 않는다.

### 16-3. 3단계: 기본 브랜치 전환 (dev로, 나중, Owner Apply 게이트)

상태(2026-12-15): 사전조건 1~3 완료(API 검증: ruleset 29543776·29543779·29543771 active, protect-master-ref의 `require_extra_approval_for_unattributed_changes = true` 확인, dev 대상 PR 필수 체크 2개 success). 4단계(`default_branch = "dev"`)는 PR로 준비됐고 병합과 Settings Apply는 Owner 2단계 승인 대기다. 기대 plan은 `default_branch` update 1건, 그 외 0이다(기대값, 측정 전).

브랜치 계약(Owner 확정, RPL-499):
- `dev`: 기본 브랜치 목표이자 AI 통합 브랜치. `dev`로 들어가는 PR은 Rebase merge만 쓴다(`protect-dev` = `rebase`, 승인 0).
- `main`: 안정 릴리스 브랜치. `dev` -> `main` PR은 Merge commit만 쓴다(`protect-main` = `merge`).
  - 알려둘 점: `protect-main`의 필수 승인은 0명이다. dev -> main 승인은 ruleset이 아니라 거버넌스(Owner 승인)로 강제한다.
- `master`: 레거시. 보호가 빠지면 안 된다(`protect-master-ref`가 `refs/heads/master`를 막는다).

사전 조건 순서(앞 단계가 끝나기 전에는 다음 단계를 하지 않는다):
1. 명시 ruleset `protect-master-ref`(`refs/heads/master`), `protect-dev`(`refs/heads/dev`), `protect-main`(`refs/heads/main`)을 `enabled = true`로 바꿔 plan·apply하고 적용을 확인한다.
2. 보호 속성 보존 점검(아래)을 통과하거나, 막힌 속성에 대해 Owner가 결정을 내린다.
3. 필수 CI 확인: `dev` 대상 PR에서 `All scripts/test-* on Node 22`, `validate-source` 체크가 실제로 보고되는지 확인한다.
4. 1~3이 끝난 뒤에만 `default_branch`를 `dev`로 바꾸고 plan·apply한다.

순서를 지키는 이유(순서가 틀리면 master 보호가 빈다):
- `28459557`(`~DEFAULT_BRANCH`)은 기본 브랜치를 따라간다. 기본 브랜치가 `dev`로 바뀌면 이 ruleset은 `dev`를 대상으로 옮겨 간다.
- 그 전에 `protect-master-ref`가 켜져 있지 않으면 `master`는 어떤 ruleset도 막지 않는다.
- 되돌리기는 기본 브랜치를 `master`로 되돌리는 것이다. 이때도 `protect-master-ref`는 남는다.

#### 보호 속성 보존 점검 (전환 전 필수)

기준값: `gh api repos/ranikun-labs/oh-my-ai/rulesets/28459557`를 2026-12-14에 읽은 값(read-only). 이 점검은 Owner 또는 Owner가 허가한 세션이 전환 직전에 다시 실행한다.

| 속성 | 28459557 live 값 | protect-master-ref (모듈이 표현하는 값) | 판정 |
| --- | --- | --- | --- |
| enforcement | active | enabled = true 후 active | 기대 일치 |
| include | `~DEFAULT_BRANCH` | `refs/heads/master` | 의도된 차이(목적) |
| exclude | 없음 | `[]` | 일치 |
| deletion | 있음 | `deletion = true` | 일치 |
| non_fast_forward | 있음 | `non_fast_forward = true` | 일치 |
| update 규칙 | 없음 | `update = false` | 일치 |
| required_approving_review_count | 0 | 0 | 일치 |
| allowed_merge_methods | `rebase` | `rebase` | 일치 |
| **require_extra_approval_for_unattributed_changes** | **`true`** | **표현 불가(provider 6.13.0)** | **보존 불가 (막힘)** |
| dismiss_stale_reviews_on_push, require_code_owner_review, require_last_push_approval, required_review_thread_resolution, dismissal_restriction, required_reviewers | 기본값(false/없음/[]) | 모듈이 설정하지 않음(기본값) | 기본값 일치(기대값) |
| required_status_checks | 2개 context, strict false | 같은 2개, strict 기본 false | 기대 일치 |
| bypass_actors | `[]` | 모듈이 설정하지 않음(기대값 `[]`) | 기대 일치 |

- 결론: `require_extra_approval_for_unattributed_changes`는 Terraform으로 보존할 수 없다. 전환은 막힌다. 이 항목은 Owner 결정이 필요하다.
- 상태 구분: 위 표의 "기대 일치"는 점검 결과가 아니라 기대값이다. 실제 측정은 apply 뒤 API 검증(아래)으로만 한다. Settings Plan은 #74에서 아직 실행하지 않았다. 따라서 "plan 0 변경"은 측정 PASS가 아니라 기대값이다.

#### Owner 결정: 막힌 속성 처리

- (a) 추천: `protect-master-ref`를 `enabled = true`로 apply한 뒤 Owner가 GitHub 화면에서 해당 flag를 켜고, API로 다시 확인한 뒤 전환한다.
  - 이유: 비용은 apply마다 하는 수동 단계 한 번이다. 버리는 것은 수동 단계가 빠질 때 생기는 master 보호 공백 위험이다(수용하지 않는다).
  - 숨은 비용: 이후 Terraform이 `protect-master-ref`를 다시 쓰면 flag가 빠질 수 있다. 그 apply마다 검증을 반복해야 한다.
- (b) 수용: flag 없이 전환한다. master에서 "미승인 변경 추가 승인" 요구가 꺼진다. 이 결정은 Owner가 서면으로 남긴다(PR 또는 Jira).
- 불일치 또는 결정 없음: 전환하지 않는다. 16-4 이후 단계도 멈춘다.

#### 전환 후 검증 (Owner, API)

1. `gh api repos/ranikun-labs/oh-my-ai/rulesets/<protect-master-ref ID>`: include `refs/heads/master`, enforcement active, `allowed_merge_methods` `rebase`, bypass 0, flag 값(a 선택 시 `true`)을 확인한다. ID는 apply 뒤 목록에서 확인하며 추정하지 않는다.
2. `gh api repos/ranikun-labs/oh-my-ai/rulesets/28459557`: 위 표의 값과 같은지 확인한다.
3. 불일치가 하나라도 있으면: 이후 단계를 모두 멈춘다(`default_branch` 변경, 다른 Terraform apply 포함). 아래 복구 절차를 따른다.

#### 불일치 복구 (별도 Owner 승인 절차)

1. 중단(Owner): 추가 apply와 `default_branch` 변경을 하지 않는다. 검증 결과 JSON은 저장하되 비밀값은 기록하지 않는다.
2. 상태 확인(Owner): 기본 브랜치가 이미 `dev`인지 `GET repos/ranikun-labs/oh-my-ai`로 확인한다.
3. flag 설정(Owner, GitHub 화면): `ranikun-labs/oh-my-ai` → Settings → Rules → Rulesets → `protect-master-ref` → 미승인 변경 추가 승인 요구 항목(화면 라벨은 확인 필요, UNKNOWN) 켜기 → Save.
4. 재검증(Owner): 전환 후 검증 1·2를 다시 실행한다. 모두 맞으면 재개한다.
5. 기본 브랜치가 `dev`로 이미 바뀌었는데 `master` 보호가 맞지 않으면: Owner가 `default_branch`를 `master`로 되돌릴지 별도 승인으로 결정한다. 되돌리기 전까지 `protect-master-ref`를 임시로 끄지 않는다.
6. 화면에서 flag를 켤 수 없으면: 결정 (b)를 Owner가 서면으로 남기고 재개한다.

#### 충돌 평가: 전환 뒤 28459557의 flag가 dev에 적용되면

- flag의 정확한 동작: UNKNOWN. 이름으로 보면 "승인된 리뷰 뒤에 추가로 붙는 변경(작성자와 연결되지 않은 변경)에 추가 승인을 요구한다"는 뜻으로 읽힌다. GitHub 공식 문서를 이번 작업에서 확인하지 않았다.
- 계약과의 충돌 가능성: UNKNOWN. dev는 승인 0, rebase, AI 병합이다. AI 병합 경로가 "연결되지 않은 변경"으로 분류되면 dev 병합이 막힐 수 있다. 실제 동작은 Owner가 테스트 브랜치로 확인해야 한다.
- 추천: 전환 전에 `28459557`의 include를 `refs/heads/master`로 바꾼다(master 보호 대상을 유지하고 dev에는 flag가 붙지 않는다). 이 변경은 Terraform 밖의 live 변경이므로 plan 차이가 생긴다. 그 차이는 Terraform의 include를 맞추는 3단계 PR에서 없앤다. 숨은 비용: 두 ruleset이 같은 대상을 보는 짧은 구간이 생기므로 한 번에 처리한다.
- 대안: Owner가 flag를 dev에도 적용하는 것을 받아들이고 AI 병합 시험을 통과시킨다. 이 경우 Owner 결정으로 기록한다.

#### 기록 사항(알려진 한계)

- Settings Plan: #74에서 아직 실행하지 않았다. 모든 "0 변경"은 기대값이며 측정값이 아니다.
- 테스트 CI: `test_oh_my_ai_branch_contract.py`와 `test_github_settings_repo_list.py`는 아직 CI에 없다(MINOR-74-01). `unittest discover` CI 단계를 추가하는 다른 PR이 병합되면 닫힌다.
- `main`의 승인 0: 위 계약 항목 참고. 승인 강제는 거버넌스다.

`main` 브랜치 생성은 Terraform이 하지 않는다. App의 Contents 권한은 read이고, 생성은 Owner가 16-4 번들에서 한다. 생성 SHA는 계약에 맞는지(안정 릴리스 기준) 먼저 확인한다.

### 16-4. Owner 작업 번들

1. App 설치 범위 추가(GitHub 화면): `github.com/organizations/ranikun-labs/settings/installations` → 설정 App(`<settings App>`, runbook에 이름이 없어 확인하지 못했다) → Configure → Repository access → `ranikun-labs/oh-my-ai`만 추가. Permissions는 바꾸지 않는다.
   - 확인: 선택된 저장소 수가 13이고, 권한 값이 이전과 같다.
2. `main` 브랜치 생성(2단계 전 필요, Owner 실행): `gh api -X POST repos/ranikun-labs/oh-my-ai/git/refs -f ref=refs/heads/main -f sha=c67497c3d62ead5169c8e636b25030f9e6074ba8`
   - 주의: 이 SHA는 안정 릴리스 기준이다. 실행 전 계약 문서에서 확인한다(확인 전 실행 금지).

## 17. oh-my-ai-fe 기본 브랜치 dev 전환 (RPL-499)

목표: oh-my-ai-fe의 dev 브랜치를 main HEAD에서 만들고, 기본 브랜치를 dev로 바꾼다. 저장소 보호(ruleset·branch protection)는 만들지 않는다.

A안(Owner 결정, RPL-499): dev 브랜치는 Owner가 GitHub UI에서 직접 만든다. Terraform은 dev를 만들지 않고, `imports.tf`의 기존 import 블록으로 가져온다.
- 이유: 저장소 Apply 토큰의 Contents 권한이 읽기뿐이라 CreateRef(브랜치 생성)가 불가능하다. App 권한은 늘리지 않는다.
- 순서(필수): 1) Owner가 dev를 만든다 -> 2) Terraform plan을 확인한다 -> 3) Owner가 apply 게이트를 승인한다.
- Owner 절차 1단계: 저장소 Branches 화면 -> New branch -> 이름 `dev`, source `main`. 기본 브랜치는 이 단계에서 건드리지 않는다(기본 브랜치 변경은 Terraform이 한다).
- 기본 브랜치 변경(main -> dev)이 기존 App 권한으로 실패하면 권한을 넓히지 않고 중단해 Owner에게 보고한다. 이 경우 다음 단계로 넘어가지 않는다.

- 코드: `environments/dev/github-repo-settings/variables.tf`의 `oh-my-ai-fe` 블록. `rulesets_enabled = false`로 ruleset 리소스를 0개로 고정한다. 저장소 단위 옵션은 `repositories`의 `rulesets_enabled`(기본 `true`)다. 값이 false면 `dev_ruleset_enabled`·`dev_ruleset_create`·`extra_rulesets`를 쓸 수 없다(검증 실패).
- 기대 Settings plan: oh-my-ai-fe에 import 2(`github_branch.dev`, `github_branch_default.this`), 변경 1(기본 브랜치 main -> dev, import한 default 리소스의 변경), 생성 0, 삭제 0, 다른 13개 저장소 변경 0.
  - 근거 1: 2026-12-15 state 조회(Main, 읽기 전용)에서 oh-my-ai-fe 주소 0건. 13개 저장소는 두 리소스가 모두 state에 있다.
  - 근거 2: 모듈 코드 기준 oh-my-ai-fe가 만드는 리소스는 이 두 개뿐이다. environments가 비어 있고, rulesets_enabled = false라 dev ruleset·extra ruleset이 0개이며, 배포 브랜치 정책도 없다.
  - 실제 plan 결과는 NOT_RUN이다(Writer는 plan을 실행하지 않는다).
- 2026-12-15 live 조회: dev 브랜치 없음(404), 기본 브랜치 `main`, 저장소 private 무료 플랜이라 rulesets API가 403("Upgrade to GitHub Pro or make this repository public").
- 다른 저장소: 토큰 대상 저장소 목록(plan·apply 워크플로)에 `oh-my-ai-fe`를 추가해 14개가 됐다. 나머지 13개 저장소의 값과 리소스 수는 바뀌지 않는다(`rulesets_enabled` 기본값 `true`는 기존 동작과 같다).
- 순서 게이트(필수): App 설치 범위에 `ranikun-labs/oh-my-ai-fe`를 추가하기 전에는 병합하지 않는다. 추가 전 병합하면 토큰 발급이 실패해 모든 저장소의 plan·apply가 막힌다(fail-closed). App 권한(permissions)은 바꾸지 않는다.
- 되돌리기: `default_branch`를 `"main"`으로 바꾼다. 만들어진 dev 브랜치는 삭제하지 않는다(`prevent_destroy`, 삭제는 별도 Owner 결정).

### 한계 (MAJOR 위험)

- GitHub 서버 측 보호 규칙 없음: 직접 push·main 병합을 기술적으로 막지 못한다. dev·main에 PR 필수, rebase·merge 방식 강제, 필수 체크가 서버에서 강제되지 않는다.
- 완화(절차로 유지, 결정 기록 0002 RPL-519): Cloudflare Production branch는 main을 유지한다. 배포는 versions upload 방식이다. main 병합 시 빌드와 Worker 버전 등록만 하고, 운영 반영은 Owner 승인 후 지정 Version ID 승격으로만 한다. Preview Builds와 Version URL은 OFF, Web Analytics는 개인정보 고지 정비 전까지 OFF다.
- 이 한계는 PR 본문과 병합 판단에 그대로 기록한다. 무료 플랜에서 ruleset을 쓰려면 저장소를 공개하거나 플랜을 올려야 하며, 둘 다 Owner 결정 사항이다.

## 18. RPL-541: 기존 ai-review environment 가져오기

결론: GitHub에 이미 있는 environment `oh-my-ai/ai-review`를 삭제·재생성하지 않고 Terraform state에 편입한다. 값은 코드 값(승인자 Owner 1명, 관리자 우회 끔, dev 브랜치만 배포 허용)으로 맞춘다.

전제 정정: 이전 코드의 "적용 전에 environment가 없음을 확인한다"는 틀렸다. 화면상 `oh-my-ai/ai-review`는 이미 있다(승인자 없음, 관리자 우회 허용, 브랜치 제한 없음, 변수·비밀 없음). 그래서 create로 계획하면 기존 설정을 덮어쓰는 것이다. 실행 52242005714의 계획은 쓰지 않는다.

- 가져오기 대상: `imports.tf`의 `local.existing_managed_environment_imports` 명시 목록(키 `oh-my-ai/ai-review`, ID `oh-my-ai:ai-review`). 모든 managed를 무조건 가져오지 않는다. 없는 environment를 가져오면 실패한다.
- 대상을 늘리려면 GitHub에 그 environment가 있는지 먼저 확인하고, 목록에 한 줄씩 PR로 추가한다.

### 18-1. 기대 계획 (apply 전 이 표와 대조한다)

| 주소 | 행위 | 변경 속성 | 요약 표 행 |
|---|---|---|---|
| `module.repo_settings.github_repository_environment.managed["oh-my-ai/ai-review"]` | 가져오기 + 제자리 변경 1 | reviewers(없음→Owner 1명), can_admins_bypass(true→false), deployment_branch_policy(제한 없음→custom 켬) | import+update 1 |
| `module.repo_settings.github_repository_environment_deployment_policy.this["oh-my-ai/ai-review/dev"]` | 생성 1 | 배포 허용 브랜치 `dev` | create 1 |
| 그 밖 전부 | 0 | — | 0 |

- 삭제·교체 0, 다른 저장소 0, secret·variable 0(이 모듈은 둘 다 관리하지 않는다).
- 허용되는 속성 차이: prevent_self_review가 비어 있음→false로 표시되는 것은 허용한다(값 의미는 같다).
- 중단 조건: wait_timer 변경이 보이면 apply를 승인하지 않고 중단해 Owner가 확인한다. 이 PR은 wait_timer를 코드로 관리하지 않으므로 변경이 보이면 이상 신호다.
- 근거(Owner 화면 확인, 2026-12-28): finance-harness-be의 `dev-finance-deploy` 허용 브랜치는 `dev`만이다. 이전 코드는 `main`도 허용하고, 정책 ID 67525321을 가져오기 목록에 두었다. 이 PR은 `main` 허용 항목과 그 ID 입력을 뺐다. dev 정책(70129395)과 publish 값은 그대로다.
- 확인할 점: 화면에서 `main`이 이미 없다면 이 변경은 맞다. 화면에 `main`이 아직 있다면 Owner가 먼저 그 정책을 GitHub에서 지운 뒤 승인한다. 코드만 바꿔서는 live 정책이 지워지지 않는다.
- 중단 조건(finance 정책): 옛 `main` 정책이 state에 들어 있으면(이전 apply로 가져온 경우) 코드에서 주소가 사라져 plan이 `prevent_destroy`로 실패한다. dev 정책 ID가 바뀌었거나 publish 값이 다르면 create나 import가 실패로 나온다. 어느 경우든 승인하지 않고 멈춘다.
- 기대 계획은 그대로다: import+update 1(`ai-review`), create 1(`ai-review` dev 정책), 삭제·교체 0, 다른 저장소 0.
- 근거(코드): `variables.tf`의 `oh-my-ai.managed_environment_protection["ai-review"]`(reviewer 133094660, prevent_self_review false, can_admins_bypass false), `environment_branches["ai-review"] = ["dev"]`. 모듈 `managed_deployment_policies`는 관리 대상 environment의 정책을 ID 없이 만든다.
- 요약 표 변경(RPL-541): 가져오기 행은 이전에 import만 셌고 제자리 변경이 가려졌다. 이제 `import+update`로 따로 센다(`.github/scripts/settings_plan_summary.sh`, 시험 `test_settings_plan_summary_import.py`).
- 자동 검사의 한계: `plan_destroy_gate.sh`는 삭제·교체만 막는다. 위 기대 개수(create 1, import+update 1)를 자동으로 맞추는 검사는 없다. 승인자가 이 표와 요약 행을 직접 대조한다(NOT_RUN: 실제 plan 없음).

### 18-2. 실행 조건과 순서

- plan(`dev-github-settings-plan.yml`의 workflow_dispatch)과 apply(`dev-github-settings-apply.yml`)는 둘 다 `refs/heads/main`에서만 실행된다. PR은 fmt·validate만 한다. 그래서 PR을 main에 병합한 뒤 Owner가 수동 plan을 실행하고, 18-1 표와 맞을 때만 apply를 승인한다.
- 승인 전 확인: `dev-github-settings` environment 보호(0번 절)와 App 권한(5번 절)이 끝났는지.
- 실행 52242005714(이전 계획, create로 계산됨)는 재실행하지 않고 승인하지 않는다. 항상 새 main HEAD에서 새 실행을 한다.
- main에 올리는 경로: 이 변경을 dev에 병합한 뒤, 같은 변경만 main 기준 브랜치로 옮긴 별도 PR을 merge commit으로 병합한다. 이 PR은 main-source 체크가 빨간색이 되는 정책 예외다. 그래서 Owner의 명시 승인과 새 HEAD 재검수가 필요하다. 체크는 끄지 않는다.

### 18-3. 확인되지 않은 것 (UNKNOWN)

- `oh-my-ai/ai-review`에 dev 배포 정책이 이미 있는지: UNKNOWN. environment API가 403이라 읽지 못했다. 화면의 "브랜치 제한 없음"은 custom_branch_policies가 꺼져 있다는 뜻이라 정책은 보통 없다. 추정이며 확인하지 않았다.
  - 같은 이름 정책이 이미 있으면 GitHub 문서상 생성 요청이 303 응답이다. provider가 이를 실패로 처리할지, 기존 정책을 가져올지는 UNKNOWN이다(provider 처리 방식을 이 PR에서 확인하지 못했다).
  - 더 큰 위험: 기존 정책이 있다면 꺼져 있던 다른 정책(예: `*`)이 다시 효력을 가질 수 있다. 이 정책은 Terraform state 밖이라 plan에 보이지 않는다.
  - 필수 단계(적용 직후): Owner가 GitHub 화면에서 `ai-review`의 배포 브랜치 정책 목록이 정확히 `dev` 1개인지 확인한다. 다르면 배포를 막고 중단한다. 이 확인 없이는 적용을 완료로 보지 않는다.
  - 기존 정책이 확인되면 apply를 멈추고 정책 ID를 `deployment_policy_ids`에 넣는 별도 PR을 연다(ID 추정 금지, ID 없이 import하지 않는다).
- 기존 environment의 변수·비밀 개수: UNKNOWN(읽기 403). apply 전에 Owner가 `ai-review`의 secrets·variables 개수를 기록하고, apply 후 같은 값인지 본다.
  - 이 모듈은 secret·variable 리소스가 없다. plan에도 나오지 않아야 한다. provider가 update 때 이를 지우는지는 실제 apply로 확인하지 못했다(UNKNOWN).

### 18-4. 중간 실패 시 남는 것

- 순서: 제자리 변경(environment 갱신) → 배포 정책 생성. 정책 생성이 실패하면 environment 설정 변경분(승인자·우회 끔·custom 정책 켬)은 남고, 정책은 0개다.
  - 결과: `ai-review`로의 배포가 전부 거부된다(fail-closed). 보안 경계가 약해지지는 않는다. 차단만 된다.
  - 조치: 원인(18-3)을 고친 뒤 main에서 plan·apply를 새로 실행한다. 이전 plan 파일은 적용하지 않는다.
- 가져오기는 apply 성공 때 state에 반영된다. 중간에 실패하면 state에는 성공한 주소만 남는다. 다음 plan에서 남은 항목을 다시 보여 준다.
- environment 삭제는 `prevent_destroy`로 막혀 있다. environment와 그 secret·variable은 지워지지 않는다.

### 18-5. 되돌리기 (삭제가 아니라 state 처리)

- 사실: 적용 뒤 import 목록(`existing_managed_environment_imports`)만 빼면 plan 변경은 0이다. "will be created"가 아니다. 코드가 managed_environment_protection을 그대로 두는 한 managed 주소는 state에 남아 있다.
- 사실: `state rm`만 하고 코드를 두면 다음 plan에서 다시 import·create가 나온다. 되돌리기가 아니다.
- 사실: `managed_environment_protection`을 먼저 빼면 managed 주소가 설정에서 사라져 `prevent_destroy`로 plan이 실패하고, 다른 저장소 설정 plan까지 막힌다.
- removed 블록은 쓰지 않는다. 요약 스크립트가 `forget` 행동을 거부하므로 대안이 아니다.
- 되돌리기 순서(고정):
  1. 실행 중지: 진행 중인 plan·apply가 있으면 취소하고 새 실행을 시작하지 않는다.
  2. 코드 되돌리기 PR 병합: 가져오기 목록(`existing_managed_environment_imports`)과 `ai-review`의 `managed_environment_protection` 항목을 함께 뺀다. 이 PR을 병합하면 managed 주소가 설정에서 사라지므로, 병합 뒤 4단계 전까지 plan은 `prevent_destroy`로 실패한다. 그래서 2단계와 4단계는 같은 Owner 작업 창에서 연속으로 한다. 실패한 plan이 다른 저장소 설정까지 막는 것도 이 기간이다.
  3. State 백업: 현재 state 파일을 비공개 위치에 복사해 둔다. 백업 없이 4단계를 하지 않는다.
  4. Owner 승인 후 두 주소를 함께 `state rm`한다: `module.repo_settings.github_repository_environment.managed["oh-my-ai/ai-review"]`와 `module.repo_settings.github_repository_environment_deployment_policy.this["oh-my-ai/ai-review/dev"]`. 둘 중 하나만 빼면 다음 plan에서 나머지가 create나 실패로 나온다.
  5. 새 plan에서 삭제·생성 0을 확인한다. 2~4단계 사이 plan은 실패할 수 있으며, 이는 예상 동작이다(실패는 `prevent_destroy`가 막은 것이다). 4단계 뒤에도 실패하면 apply하지 말고 state 백업으로 되돌린다.
- 실행 주체: Owner가 state 백업과 `state rm`을 직접 한다. AI나 Writer는 state에 접근하지 않는다. 코드 되돌리기 PR은 일반 PR 절차(검수, 병합)로 진행한다.
- GitHub 설정 값 되돌리기(승인자 없음, 우회 허용, 제한 없음): Terraform으로는 할 수 없다. reviewer 최소 1명 검증과 `prevent_destroy`가 막는다. Owner가 UI 또는 API로 수동 되돌리고, 그 사실을 Jira에 남긴다.

### 18-6. 알려진 한계

- dev 배포 정책 ID는 없다. 이 PR은 ID를 넣지 않는다(추정 금지). 18-3 참고.
- `terraform plan`은 이 PR에서 실행하지 않았다(GitHub 읽기 권한과 state 접근이 필요하다). 검증은 fmt, validate, 모듈 mock 시험, 정적 계약 시험, 요약 스크립트 시험까지다.
- 새 정적 시험 `test_github_settings_managed_import.py`와 `test_settings_plan_summary_import.py`는 `.github/workflows/terraform-validate.yml`의 destroy gate 시험 단계 바로 뒤에 연결했다(matrix root `shared`). 이 워크플로 줄 추가는 신뢰 루트 변경이므로 Owner 검수 대상이다. CI 실행 결과는 PR 체크로 확인한다.
