# 0002. dev/main 브랜치 모델: dev는 통합 브랜치, main은 안정 브랜치이자 유일한 Apply 기준

- 상태: 제안 (Owner 승인 대기). 이 PR은 문서와 가드 테스트만 바꾼다. ruleset, 기본 브랜치, environment, 워크플로, Terraform은 바꾸지 않는다.
- 관련: RPL-499, ADR 0001 (PR 경로 AWS 금지, 잔여 위험 #2)
- 열린 PR (base `main`, dev로 옮길지 Owner가 개별 결정): #66, #73, #74. 오래된 draft: #7, #11–#14.

## 결론

- 기능·수정 PR은 `dev`로 올리고 rebase merge 한다.
- `dev`를 기본 브랜치로 둔다. AI 작업과 통합의 기준 브랜치다.
- `dev` → `main`은 Owner 승인 후 merge commit으로만 올린다.
- AWS 반영(Apply)은 `main` push에서만 일어난다.
- `dev` 병합은 AWS를 바꾸지 않는다.

## 배경

- 지금은 기본 브랜치가 `main`이고 모든 PR의 base가 `main`이다.
- `main`에 바로 들어간 코드가 곧 DEV 계정 변경이다. 통합 전 검증 단계가 따로 없다.
- `dev`를 통합 지점으로 두면 AWS에 닿지 않고 변경을 모을 수 있다. `main`은 검증된 상태만 남긴다.

## 바뀌지 않는 것 (코드에서 확인한 사실)

- AWS 자격을 받는 job은 `refs/heads/main` 게이트가 있다.
  - `dev-platform-plan.yml`: plan, apply
  - `dev-shared-plan.yml`: diagnostics, plan, apply
  - `dev-terraform-apply.yml`: apply
  - `dev-github-settings-plan.yml`: plan (`workflow_dispatch` + main만)
  - `dev-github-settings-apply.yml`: plan, apply
- 예외 (정정): `dev-ecs-release.yml`의 `publish`, `deploy` job은 `id-token: write`가 있고 main 게이트가 없다. 이 저장소 안에 호출자가 없어 게이트를 확인할 수 없다. 호출자가 다른 저장소에 있는지는 확인하지 못했다. 가드 테스트의 예외 목록에 이유와 함께 올렸다.
- PR 경로에는 AWS가 없다 (ADR 0001). `terraform-validate.yml`은 `pull_request`와 `push`에서 돌지만 AWS를 호출하지 않는다.
- `dev-platform-plan.yml`, `dev-shared-plan.yml`의 push 트리거는 `branches: [main]`이다. dev push에서 이 둘은 시작되지 않는다. 저장소에 `schedule:`도 없다.
- OIDC 신뢰: `sub`는 environment에 묶여 있다 (`dev-plan`, `dev-infra-apply`, `dev-github-settings`, `repo:…:environment:dev-<workload>-<op>`). 브랜치 조건과 `job_workflow_ref` 조건은 없다. 그래서 신뢰 정책은 바꿀 필요가 없다.
  - 의미: 신뢰는 브랜치를 막지 않는다. 브랜치를 막는 것은 job 게이트와 environment의 deployment branch 정책이다 (단계 a).
- Settings Plan/Apply는 main 전용을 유지한다.
- GitHub Settings Manager App의 설치 범위에 `platform-infra`가 없다 (자기 보호 경계). 따라서 ruleset과 기본 브랜치는 Terraform 밖에 있고 Owner가 UI 또는 `gh api`로 바꾼다.

## 위험 (먼저 처리)

- 기본 브랜치를 `dev`로 바꾸기 전에 `protect-main`(28547545)의 include를 `refs/heads/main`으로 먼저 고친다.
  - 이유: `protect-main`의 include는 `~DEFAULT_BRANCH`다. 기본 브랜치를 먼저 바꾸면 보호가 `dev`로 옮겨가고 `main`은 보호가 풀린다.
  - 순서: 단계 b를 끝낸 뒤 단계 f를 한다.
- 잔여 위험 (ADR 0001 #2, 이 모델에서 더 커진다)
  - `protect-main`의 필수 승인 수가 0이다. 쓰기 권한자는 `dev` → `main` PR을 승인 없이 병합할 수 있다.
  - 병합된 `main` 코드가 `dev-plan`에서 관리자 자격으로 실행된다. 승인 단계가 없다.
  - 추천 (Owner 결정): `dev-plan` environment에 required reviewer를 건다.
    - 이유: 승인 주체가 사람 한 명으로 고정되고, 병합 권한과 AWS 실행 승인이 분리된다.
    - 버리는 것: main push마다 승인 클릭 1회가 추가된다.
  - 대안은 `protect-main` 승인 수 1 이상이다. 1인 운영에서는 Owner가 자기 PR을 병합할 수 없게 되므로 bypass 대상이 필요하다. 그러면 우회 경로가 생긴다. 추천하지 않는다.
- environment의 deployment branch 정책은 확인하지 못했다 (UNKNOWN). 이 환경에서 API가 403을 반환했다. 단계 a에서 확인한다.
- `dev-ecs-release.yml`의 호출자 (UNKNOWN, 다른 저장소일 수 있음). 호출자 저장소의 게이트는 이 PR에서 확인하지 못했다.

## Owner 단계 (순서대로, 각 단계마다 확인과 되돌리기)

`REPO=ranikun-labs/platform-infra`로 본다. 읽기 명령은 확인용이고, 쓰기 명령은 Owner가 승인한 뒤에만 실행한다.

### a. environment의 deployment branch가 main 전용인지 확인

- 실행: Settings → Environments에서 `dev-plan`, `dev-infra-apply`, `dev-github-settings`의 Deployment branches를 "Selected branches"로 두고 `main`만 넣는다.
- 확인 (읽기):
  - `gh api repos/$REPO/environments/dev-plan --jq .deployment_branch_policy` → `{"protected_branches":false,"custom_branch_policies":true}`
  - `gh api repos/$REPO/environments/dev-plan/deployment-branch-policies --jq '.branch_policies[].name'` → `main`만
  - 나머지 두 environment도 같은 방식으로 본다.
- 되돌리기: 변경 전 두 API 출력을 파일로 저장해 두고, UI에서 이전 값으로 복원한다.

### b. protect-main의 대상을 `refs/heads/main`으로 고정

- 백업 (읽기): `gh api repos/$REPO/rulesets/28547545 > <백업경로>/28547545.json`
- 변경 (쓰기, 승인 후):
  ```
  jq '{name, target, enforcement, conditions: (.conditions | .ref_name.include = ["refs/heads/main"]), rules, bypass_actors}' <백업경로>/28547545.json > <백업경로>/28547545-main.json
  gh api -X PUT repos/$REPO/rulesets/28547545 --input <백업경로>/28547545-main.json
  ```
- 확인 (읽기):
  - `gh api repos/$REPO/rulesets/28547545 --jq .conditions.ref_name.include` → `["refs/heads/main"]`
  - `gh api repos/$REPO/rules/branches/main --jq '[.[].type]'` → `deletion`, `non_fast_forward`, `pull_request` 포함
- 되돌리기: 백업 파일로 같은 PUT을 한다. include를 `~DEFAULT_BRANCH`로 되돌린다.

### c. dev 브랜치를 main HEAD에서 만든다

- 값 읽기: `MAIN_SHA=$(gh api repos/$REPO/git/ref/heads/main --jq .object.sha)`
- 생성 (쓰기, 승인 후): `gh api -X POST repos/$REPO/git/refs -f ref=refs/heads/dev -f sha=<main SHA>`
  - `<main SHA>`에는 위에서 읽은 값을 넣는다. 읽은 뒤 main이 움직였다면 dev는 뒤처진 상태이므로 fast-forward로 맞춘다.
- 확인 (읽기): `gh api repos/$REPO/git/ref/heads/dev --jq .object.sha` 가 `<main SHA>`와 같다.
- 되돌리기: dev에 PR과 커밋이 없을 때만 `gh api -X DELETE repos/$REPO/git/refs/heads/dev`. 파괴적 호출이므로 Owner 별도 승인이 필요하다.

### d. dev 보호 ruleset

- 기존 `protect-develop`(28547607)을 재사용하는 것을 추천한다.
  - 현재 값: `deletion`, `non_fast_forward`, PR 승인 0, `allowed_merge_methods: ["rebase"]`. 이미 필요한 규칙이 있다.
  - 빠진 것: `required_status_checks`뿐이다.
  - 방법: include를 `refs/heads/dev`로 바꾸고, 이름을 `protect-dev`로 바꾸고, status check를 추가한다.
  - 이유: 같은 ref에 ruleset을 하나 더 두면 규칙이 겹쳐 감사가 어려워진다.
  - 버리는 것: 이름 `protect-develop`의 이력. 삭제는 하지 않는다.
- 필수 check (terraform-validate 매트릭스 job 이름, 12개):
  - `Validate DEV shared`, `Validate DEV platform`, `Validate DEV carelog`, `Validate DEV finance`, `Validate DEV finance-bootstrap`, `Validate DEV github-terraform-apply`, `Validate DEV ecs-wake`, `Validate DEV github-repo-settings`, `Validate DEV release/platform`, `Validate DEV release/carelog`, `Validate DEV release/finance`, `Validate DEV release-boundaries`
  - `strict_required_status_checks_policy: true`를 추천한다. 병합 전 dev 최신 기준으로 check를 다시 돌린다. 비용은 PR마다 rebase가 한 번 더 필요하다는 것이다.
- 변경 (쓰기, 승인 후): 백업 후 include, name, `rules`에 `required_status_checks`를 넣어 PUT 한다.
- 확인 (읽기):
  - `gh api repos/$REPO/rulesets/28547607 --jq '{include: .conditions.ref_name.include, rules: [.rules[].type]}'` → `refs/heads/dev`, `required_status_checks`, `deletion`, `non_fast_forward`, `pull_request` 포함
- 되돌리기: 백업 파일로 같은 PUT을 한다 (`refs/heads/develop`, 이름 `protect-develop`, status check 없음).

### e. 테스트 PR로 CI 확인

- 실행 (Owner 승인 후): `dev`에서 나온 문서 전용 테스트 브랜치로 PR을 base `dev`에 연다.
- 확인 (읽기):
  - `gh pr checks <PR번호>` → 12개 `Validate DEV …` 모두 통과
  - `gh run list --workflow dev-platform-plan.yml --limit 3`, `dev-shared-plan.yml`, `dev-terraform-apply.yml` → 이 PR 기준 실행이 없다
- 병합 후 확인 (dev push): `gh run list --branch dev --limit 10` → `terraform-validate`만 있고 AWS 워크플로는 없다. 이것이 "dev 병합은 AWS를 바꾸지 않는다"의 실제 증거다.
- 되돌리기: 테스트 PR을 닫고 테스트 브랜치를 지운다 (Owner 승인).

### f. 기본 브랜치를 dev로 변경

- 실행 (승인 후): `gh api -X PATCH repos/$REPO -f default_branch=dev` 또는 Settings → General.
- 확인 (읽기):
  - `gh api repos/$REPO --jq .default_branch` → `dev`
  - `gh api repos/$REPO/rules/branches/main --jq '[.[].type]'` → 보호가 그대로 남아 있다
- 되돌리기: `gh api -X PATCH repos/$REPO -f default_branch=main`.
- 비용: 새 PR의 기본 base와 기본 브랜치 UI 실행이 `dev`로 옮겨간다.

### g. 열린 PR을 dev로 옮기기 (건별, Owner 결정)

- 대상: #66, #73, #74, 그리고 draft #7, #11–#14. 건별로 기능·수정인지, `dev → main` 병합인지 본다.
- 실행: `gh pr edit <번호> --base dev`
- 확인: `gh pr view <번호> --json baseRefName` → `dev`. stacked PR이면 선행 PR 순서를 먼저 정한다.
- 되돌리기: `gh pr edit <번호> --base main`.

## 확인하지 않은 것 (NOT_RUN / UNKNOWN)

- environment deployment branch 정책 (API 403). 단계 a에서 확인한다.
- `dev-ecs-release.yml` 호출자 (다른 저장소 포함). 확인하지 않았다.
- CloudTrail에 `sub`가 그대로 남는지 (ADR 0001 미확인 항목과 같다).
- 이 PR에서는 어떤 GitHub 쓰기 API도 호출하지 않았다. 위 값은 읽기 결과와 코드 기준이다.

## 트레이드오프

- 두 브랜치를 쓰면 `main`에 직접 넣는 hotfix가 `dev`와 어긋난다. hotfix는 PR로 `main`에 넣고, 같은 변경을 `dev`로 되돌려 넣는다 (비용: 역병합 작업).
- 1인 운영이면 승인 수 요구는 병합을 막는다. 승인 위치를 `dev-plan`으로 두는 것이 이 문제를 피한다.
- 기본 브랜치를 바꾸는 것은 코드 변경이 아니지만 UI에서 한 번 바뀌는 설정이다. Terraform 밖이므로 이 저장소의 PR로는 되돌아오지 않는다. 되돌리기 명령은 단계 f에 적었다.

## 재검토 조건

- 쓰기 권한자가 Owner 외에 추가될 때 (승인 주체 구조 변경)
- `dev-plan`의 required reviewer 또는 `protect-main` 승인 수가 위 추천과 다르게 확인될 때
- `dev-ecs-release.yml` 호출자가 확인되어 게이트를 검증해야 할 때
