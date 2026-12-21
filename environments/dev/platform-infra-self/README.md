# platform-infra 자기 보호 규칙 root (`dev/platform-infra-self`)

이 root는 `ranikun-labs/platform-infra` 저장소 **자신의 보호 규칙(ruleset)과 기본 브랜치**만 관리한다.
다른 저장소, environment, secret, GitHub App, 워크플로 토큰 범위는 건드리지 않는다.

## 1. 실행 주체와 운영 규칙

- **Owner가 로컬에서 1명이 실행한다.** CI(GitHub Actions)는 이 root를 plan·apply하지 않는다.
  - `dev-plan`, `dev-infra-apply`, `dev-github-settings-*` 워크플로의 `paths`와 대상 목록에 이 root가 없다(PR 작성 시 확인).
  - 검증 워크플로 `terraform-validate.yml`에는 추가했다. 이 job은 자격 증명이 없고 `fmt`·`init -backend=false`·`validate`·`test`만 한다.
- 실행 자격:
  - AWS: Owner의 `ranikun-admin` 프로필(state 버킷 접근용).
  - GitHub: Owner 본인 자격(저장소 admin). 실행 시 `GITHUB_TOKEN=$(gh auth token)`으로 넣는다. 코드·tfvars에는 토큰을 두지 않는다.
- 새 GitHub App, PAT, 장기 키는 만들지 않는다.

## 2. 권한 경계 (사실대로)

| 주체 | 이 state 키(`dev/platform-infra-self/terraform.tfstate`) | 근거 |
| --- | --- | --- |
| CI 관리자 역할 `ranikun-dev-terraform-ci` | **IAM상 읽기·쓰기 가능** (AdministratorAccess) | `environments/dev/github-terraform-apply/README.md`, `docs/decisions/0001-dev-ci-single-admin-role.md`. |
| settings-state 역할 (`dev-github-settings` environment 전용) | **접근 불가** | `environments/dev/github-terraform-apply/main.tf`의 `github_settings_state` 정책은 `dev/github-repo-settings`와 `plans/github-settings/*`만 허용한다. ListBucket 접두사도 같은 두 값뿐이다. |
| Owner 로컬 (`ranikun-admin`) | 읽기·쓰기 | 이 root의 운용 주체. |

- 격리는 **운영 규칙**(워크플로에 편입하지 않음)이지 IAM 경계가 아니다. `github-terraform-apply`와 같은 표현이다.
- 숨은 위험: CI 관리자 역할은 이 state를 IAM상 쓸 수 있다. 워크플로가 이 키를 쓰지 않는다는 것은 규칙으로만 보장된다.

## 3. 기본 설정

- state: `dev/platform-infra-self/terraform.tfstate`, lock은 S3 native lockfile(`use_lockfile`)로 같은 키의 `.tflock` 객체를 쓴다.
- 버킷·리전은 코드에 없다. 실행 때 넣는다.

```sh
cd environments/dev/platform-infra-self
export GITHUB_TOKEN="$(gh auth token)"
export AWS_PROFILE=ranikun-admin
terraform init \
  -backend-config="bucket=<DEV state 버킷 이름>" \
  -backend-config="region=<버킷 리전>" \
  -input=false
terraform plan -var="stage=<단계>" -var="dev_source_sha=<Owner가 확인한 main HEAD SHA>" -input=false -no-color
```

- `dev_source_sha`는 stage 2 이상에서 필수다. stage 1에서는 넣지 않아도 된다.

- `<DEV state 버킷 이름>`, `<버킷 리전>`은 `environments/dev/github-repo-settings`의 CI init 값을 Owner가 확인해 넣는다. 이 문서와 커밋에는 계정 ID를 쓰지 않는다.
- `stage`는 1~4다. 한 번에 한 단계만 올리고 단계 사이에 실제 GitHub 상태를 읽어 확인한다.

## 4. 단계 (stage)

| stage | 변경 | 선행 조건 | 기대 plan | 확인할 것 |
| --- | --- | --- | --- | --- |
| 1 | protect-main(28547545) import, include `~DEFAULT_BRANCH` → `refs/heads/main`, 기본 브랜치 import(main) | 이 PR 병합, 실측 JSON 보존(§5 1단계) | **import 2 / change 1 / create 0 / destroy 0** | change는 include 하나만. 나머지 규칙·파라미터는 그대로. |
| 2 | protect-dev 신규 생성(대상 `refs/heads/dev`, 삭제·force push 금지, PR 필수, 병합 rebase) + dev 브랜치 생성(`source_branch = main`, `source_sha = dev_source_sha` = 실제 main HEAD) | 1단계 apply 후 protect-main 실측 확인, #101 병합, main HEAD 확인(§7) | **create 2 / change 0 / destroy 0** | 생성 직후 §6 효력 확인. dev 브랜치는 protect-dev 뒤에 만들어진다(depends_on). |
| 3 | 기본 브랜치를 dev로 변경(`github_branch_default`, `default_branch = dev`) | RPL-499 Owner 승인(2026-12-21). stage 2 완료, dev 브랜치와 protect-dev가 state·GitHub에 있어야 한다. precondition이 없으면 막는다 | 변경 1(default_branch main → dev) | 적용 후 `gh api repos/ranikun-labs/platform-infra --jq .default_branch`가 dev인지 확인한다. 되돌리기: stage 2로 낮춰 main을 다시 기본으로 한다. |
| 4 (현재 실행 불가) | protect-develop(28547607) import만 | 별도 Owner 승인 + 별도 PR. `stage` validation이 4를 거부한다 | - | 리소스 정의(주소)는 유지한다. |
| 4b(별도 PR) | protect-develop 삭제 | 4단계 import 후 Owner 별도 승인 | destroy 1 | 이 PR에는 없다. `removed` 블록으로 따로 한다. |

- 원래 계획의 "4차 import 1 + destroy 1"은 한 plan에서 나올 수 없다(같은 주소를 import하면서 destroy할 수 없다). 그래서 삭제를 4b로 분리했다.

### 3단계 선행 조건 (참고용. 3단계는 별도 Owner 승인 후 별도 PR에서만 연다)

1. protect-main(28547545)이 active이고 include가 `refs/heads/main`인지 읽기 확인.
2. protect-dev가 active이고 include가 `refs/heads/dev`인지 읽기 확인.
3. `dev` 브랜치가 존재하는지 확인. 기본 브랜치를 없는 브랜치로 바꾸면 GitHub가 거부하거나 저장소가 불안정해진다.
4. 이 3가지를 읽기 명령으로 확인하고 결과를 PR 또는 Jira에 남긴다.

```sh
gh api repos/ranikun-labs/platform-infra/rulesets --jq '.[] | [.id,.name,.target,.enforcement] | @tsv'
gh api repos/ranikun-labs/platform-infra/rulesets/28547545 --jq '{enforcement, include: .conditions.ref_name.include}'
gh api repos/ranikun-labs/platform-infra/branches/dev --jq .name
```

### 3차 전 확인: dev 병합이 운영 Apply를 일으키지 않음

3단계(기본 브랜치를 dev로 전환)를 하기 전에, dev에 대한 push·병합이 운영 Apply를 일으키지 않는다는 것을 확인한다. 근거는 `origin/main` 94d7e60 기준 정적 확인이다(2026-12-16).

| 워크플로 | 트리거 | 운영 AWS 자격 | dev push·병합 시 실행 |
| --- | --- | --- | --- |
| dev-platform-plan.yml | push, `branches: [main]` | plan·apply job의 `if`에 `refs/heads/main` | 아니오 |
| dev-shared-plan.yml | push, `branches: [main]`, workflow_dispatch | plan·apply job의 `if`에 `refs/heads/main` | 아니오 |
| dev-terraform-apply.yml | workflow_call 전용 | job `if`가 push && `refs/heads/main` | 아니오 |
| dev-github-settings-plan.yml | pull_request(paths 필터), workflow_dispatch | plan job `if`가 workflow_dispatch && `refs/heads/main` | pull_request는 validate만 실행(자격 없음). plan은 건너뜀 |
| dev-github-settings-apply.yml | workflow_dispatch 전용 | 두 job `if`가 `refs/heads/main` | 아니오 |
| terraform-validate.yml | pull_request, push(모든 브랜치) | 없음(fmt·validate·test만) | **예. 자격 없는 검사만 실행** |
| dev-ecs-release.yml | workflow_call 전용(제품 저장소가 호출) | 호출한 쪽 설정에 따름 | 아니오(이 저장소의 dev push로는 실행되지 않음) |

결론:
- dev push·병합 때 돌아가는 것은 자격 없는 terraform-validate뿐이다.
- 3단계 뒤에는 기본 브랜치가 dev가 되므로, workflow_dispatch 기본 ref도 dev가 된다. main 전용 job은 그 ref에서 건너뛴다(skip). 운영자는 반드시 `ref=main`을 지정해 실행한다. 지정하지 않으면 운영 plan·apply가 실행되지 않는다(실패 방식이 아니라 건너뛰기다).
- dev-shared-plan을 수동(workflow_dispatch)으로 실행하는 것은 진단용이며 실제 Plan·Apply가 아니다.
- 실제 Plan·Apply는 main push 조건에서만 실행된다.
- 이 확인은 3차 직전에 다시 한다. 워크플로가 그 사이 바뀌었을 수 있기 때문이다. 재확인 명령:

```sh
git fetch origin main dev
# 0) dev와 main의 워크플로·액션·스크립트가 같아야 한다. 차이가 하나라도 있으면 3단계를 멈추고 Owner가 다시 판단한다
git diff --exit-code origin/main origin/dev -- .github/workflows .github/actions .github/scripts
# 1) 트리거 브랜치 필터: main만 남아 있어야 한다(terraform-validate는 필터가 없다는 것이 기준선이다)
git grep -n "branches:" origin/main -- .github/workflows
# 2) 운영 자격 발급 줄과 그 job의 if 조건을 확인한다. 자격 발급은 모두 refs/heads/main 조건 안에 있어야 한다
git grep -n "role-to-assume" origin/main -- .github/workflows
git grep -n "refs/heads/main" origin/main -- .github/workflows
# 3) 실제로 등록된 워크플로와 상태를 확인한다
gh api repos/ranikun-labs/platform-infra/actions/workflows --jq '.workflows[] | [.name,.path,.state] | @tsv'
```

- 0번 `git diff --exit-code`의 exit code가 0이 아니면(차이 있음) 3단계 apply를 하지 않는다.

- 재확인 결과가 위 표와 다르면(새 push 트리거, `refs/heads/main` 조건이 없는 자격 발급, 새 워크플로) **3차 apply를 하지 않는다.** 표를 고친 뒤 Owner가 다시 판단한다.
- 기존 `develop` 브랜치와 protect-develop(28547607) 규칙은 dev 병합의 우회 경로로 쓰지 않는다. 운영 Apply는 main push와 `dev-infra-apply` 승인으로만 일어난다. develop에 대한 병합이나 push가 있는지도 3차 직전에 확인한다.

## 5. 1단계 보존 속성 검증 (필수)

provider 6.13.0은 `require_extra_approval_for_unattributed_changes`와 `dismissal_restriction`을 표현하지 못한다. 실측값은 둘 다 꺼져 있다(`false`, `disabled`).
**plan의 개수가 맞는 것만으로는 승인하지 않는다.** 아래 게이트를 모두 통과해야 다음 단계로 간다. 하나라도 실패하면 **즉시 중단**하고 다음 단계로 넘어가지 않는다.

### Apply 전 확인 사항

- **사전 기준값 비교(필수).** apply 전 GET 결과를 PR 작성 시점에 승인된 기준값 전체와 비교한다. 기준값은 아래 정규화 JSON이다(비밀값 없음). 비교에서 빼는 것은 `updated_at`, `etag`, `_links` 같은 변동 필드뿐이다. 하나라도 다르면 **apply하지 않는다.**
- **`require_extra_approval_for_unattributed_changes`: 1단계 apply에서 `false → true`로 바뀌었다(2026-12-21 실측, §5-2).** provider 6.13.0이 이 필드를 보내지 않자 GitHub가 기본값 `true`를 넣은 것으로 추정한다. 이 한 필드의 이 방향 변경만 Owner가 예외로 승인했다(RPL-499, 2026-12-21). 게이트 A의 다른 비교는 완화하지 않는다.

기준값(정규화 JSON, 2026-12-16 실측 · 변동 필드 제거). 이 블록을 `baseline-28547545.json`으로 저장해 사용한다:

```json
{
  "bypass_actors": [],
  "conditions": {
    "ref_name": {
      "exclude": [],
      "include": [
        "~DEFAULT_BRANCH"
      ]
    }
  },
  "created_at": "2026-12-02T07:32:37.177Z",
  "current_user_can_bypass": "never",
  "enforcement": "active",
  "id": 28547545,
  "name": "protect-main",
  "node_id": "RRS_lACqUmVwb3NpdG9yec5Uasu-zgGzmdk",
  "rules": [
    {
      "type": "deletion"
    },
    {
      "type": "non_fast_forward"
    },
    {
      "parameters": {
        "allowed_merge_methods": [
          "merge"
        ],
        "dismiss_stale_reviews_on_push": false,
        "dismissal_restriction": {
          "allowed_actors": [],
          "enabled": false
        },
        "require_code_owner_review": false,
        "require_extra_approval_for_unattributed_changes": false,
        "require_last_push_approval": false,
        "required_approving_review_count": 0,
        "required_review_thread_resolution": false,
        "required_reviewers": []
      },
      "type": "pull_request"
    }
  ],
  "source": "ranikun-labs/platform-infra",
  "source_type": "Repository",
  "target": "branch"
}
```

공통 변수와 비교 규칙:

```sh
REPO=ranikun-labs/platform-infra
RS=28547545
# 비교 키: include 한 값만 빼고 나머지(exclude 포함) 전부 비교한다. 갱신 시각·etag·링크 같은 메타데이터만 뺀다.
CMP='del(.conditions.ref_name.include, .updated_at, .etag, ._links)'
```

1. apply 전 사전 확인과 저장. GET 결과를 기준값 전체와 비교한다(변동 필드만 제외).
   ```sh
   gh api repos/$REPO/rulesets/$RS > before-raw.json
   BASE_CMP='del(.updated_at, .etag, ._links)'
   diff <(jq -S "$BASE_CMP" baseline-28547545.json) <(jq -S "$BASE_CMP" before-raw.json) >/dev/null \
     || { echo "중단: 사전 상태가 기준값과 다르다"; exit 1; }
   jq -e '.conditions.ref_name.include == ["~DEFAULT_BRANCH"] and .enforcement == "active"' before-raw.json >/dev/null \
     || { echo "중단: 사전 include 또는 enforcement가 원래 값이 아니다"; exit 1; }
   ```
2. stage 1 apply를 한다.
3. apply 후 다시 읽는다.
   ```sh
   gh api repos/$REPO/rulesets/$RS > after-raw.json
   ```
4. **게이트 A: 나머지 전부 동일 (한정 예외 1건).** include와 아래 예외 필드 한 개를 뺀 나머지 전체(exclude, bypass_actors, enforcement, rules, dismissal_restriction 포함)가 사전과 같아야 한다.
   - 예외: `pull_request` 규칙의 `require_extra_approval_for_unattributed_changes`. 허용하는 결과는 사전 `false` → 사후 `true`, 또는 사전·사후 같은 값뿐이다. 그 밖(예: `true → false`, 필드 소실)은 실패다.
   ```sh
   UA='(.rules[] | select(.type=="pull_request") | .parameters.require_extra_approval_for_unattributed_changes)'
   CMP_A="$CMP | del($UA)"
   diff <(jq -S "$CMP_A" before-raw.json) <(jq -S "$CMP_A" after-raw.json) >/dev/null \
     || { echo "중단: include·예외 필드 외 값이 바뀌었다"; exit 1; }
   B_UA=$(jq -c "[$UA]" before-raw.json); A_UA=$(jq -c "[$UA]" after-raw.json)
   { [ "$B_UA" = "$A_UA" ] || { [ "$B_UA" = "[false]" ] && [ "$A_UA" = "[true]" ]; }; } \
     && echo "게이트 A 통과 (예외 필드: $B_UA -> $A_UA)" || { echo "중단: 예외 필드 변경이 허용 범위 밖이다"; exit 1; }
   ```
5. **게이트 B: 목표 상태 직접 확인.** include가 정확히 `["refs/heads/main"]`이고 enforcement가 `active`여야 한다. 게이트 A와 별도로 본다.
   ```sh
   jq -e '.conditions.ref_name.include == ["refs/heads/main"] and .enforcement == "active"' after-raw.json >/dev/null \
     && echo "게이트 B 통과" || { echo "중단: 목표 include 또는 enforcement가 다르다"; exit 1; }
   ```
6. 게이트 A와 B가 모두 통과해야 다음 단계(2단계)로 간다. 하나라도 실패하면 다음 단계로 넘어가지 않는다.
7. 기본 브랜치도 확인한다: `gh api repos/$REPO --jq .default_branch` 결과가 main이어야 한다.

### 5-2. 1단계 실측 기록 (2026-12-21)

- 사전·사후 GET 원본(`_links`만 제거. GET 응답에는 `etag`가 없다): `evidence/stage1-28547545-before.json`, `evidence/stage1-28547545-after.json`. 사전 기준값(위 JSON 블록)은 수정하지 않고 보존한다.
- 1단계 plan: import 2 / change 1 / create 0 / destroy 0 (main `d4be9b4`). apply 결과 동일.
- 게이트 B 통과. 원래 게이트 A는 아래 한 필드 때문에 실패했다. 나머지 값은 모두 같았다.
  - `rules[pull_request].parameters.require_extra_approval_for_unattributed_changes`: `false` → `true`
- GitHub 공식 문서 근거(2026-12-21 확인):
  - REST "Create a repository ruleset" 본문에 이 boolean이 있다: "When Copilot opens a pull request without a human collaborator, require one more approving review if a non-zero approval count is required." 기본값은 REST 문서에 적혀 있지 않다. (https://docs.github.com/en/rest/repos/rules)
  - "Available rules for rulesets": 이 설정은 새 ruleset과 기존 ruleset 모두 기본으로 켜져 있다. 또 "This setting has no effect if the ruleset requires zero approvals"라고 적혀 있다. public preview 기능이다. (https://docs.github.com/en/repositories/configuring-branches-and-merges-in-your-repository/managing-rulesets/available-rules-for-rulesets)
- 영향 판단: protect-main의 `required_approving_review_count`는 0이므로 문서 기준으로 효과가 없다. 값이 바뀐 방향도 승인 요구를 더하는 쪽이다. 보호 약화가 없고 main 병합 흐름도 바뀌지 않는다. 다만 앞으로 승인 수를 1 이상으로 올리면 사람이 참여하지 않은 Copilot PR은 승인이 1건 더 필요해진다.
- 복구 PUT과 재apply는 하지 않는다(Owner 결정).

### 5-1. 실패 시 복구 (PUT 본문 정규화)

- GitHub REST "Update a repository ruleset"(`PUT /repos/{owner}/{repo}/rulesets/{ruleset_id}`)의 본문 필드는 `name`, `target`, `enforcement`, `conditions`, `rules`, `bypass_actors`다. **이 PR 작성 시점에 GitHub 문서 원문을 이 세션에서 열어 확인하지 못했다. 이 목록은 문서 기준으로 적었지만 실제 PUT 수용 여부는 아직 증명되지 않았다.** 복구 전 문서 원문을 다시 확인한다.
- `require_extra_approval_for_unattributed_changes`는 공식 PUT body에 없으므로 복구 PUT이 이 값을 보존하는지 UNKNOWN이다. 복구 PUT도 1단계 apply처럼 GitHub 기본값 `true`를 넣을 가능성이 높다(추정). 그래서 복구·복구용 import 비교에도 §5 게이트 A의 한정 예외(`CMP_A`와 예외 필드 판정)를 그대로 쓴다. 예외 범위는 넓히지 않는다(`false→true` 또는 무변경만 허용).
- GET 응답을 그대로 PUT하지 않는다. 읽기 전용 필드(`id`, `source`, `source_type`, `node_id`, `_links`, `created_at`, `updated_at`, `current_user_can_bypass`, `etag` 등)를 뺀 정규화 본문만 보낸다. `rules[].parameters`는 그대로 둔다.
  ```sh
  jq -S '{name, target, enforcement, conditions, rules, bypass_actors}' before-raw.json > restore-body.json
  ```
- `restore-body.json`의 `include`는 사전 값 `["~DEFAULT_BRANCH"]`다. 1단계 변경을 되돌리는 것이다.
  ```sh
  gh api -X PUT repos/$REPO/rulesets/$RS --input restore-body.json > /dev/null
  ```
- 복구 뒤 다시 읽고, 정규화한 사전 JSON과 비교한다. 같은 게이트를 적용한다.
  ```sh
  gh api repos/$REPO/rulesets/$RS > restored-raw.json
  # CMP_A, UA는 §5 게이트 A 정의를 그대로 쓴다
  [ "$(jq -c "[$UA]" before-raw.json)" = "$(jq -c "[$UA]" restored-raw.json)" ] \
    || { [ "$(jq -c "[$UA]" before-raw.json)" = "[false]" ] && [ "$(jq -c "[$UA]" restored-raw.json)" = "[true]" ]; } \
    || { echo "중단: 복구 후 예외 필드가 허용 범위 밖이다"; exit 1; }
  diff <(jq -S "$CMP_A" before-raw.json) <(jq -S "$CMP_A" restored-raw.json) >/dev/null \
    && echo "복구 비교 통과" || { echo "중단: 복구 후에도 사전 상태와 다르다"; exit 1; }
  jq -e '.conditions.ref_name.include == ["~DEFAULT_BRANCH"] and .enforcement == "active"' restored-raw.json >/dev/null \
    || { echo "중단: 복구 후 include 또는 enforcement가 복구 기준과 다르다"; exit 1; }
  ```
- 복구 뒤 `terraform plan`(같은 stage)을 실행해 state와 GitHub 상태의 차이를 본다. 허용되는 plan은 두 가지뿐이다.
  - state에 protect-main이 있는 경우(1단계 apply가 끝난 뒤 복구): **change 1**(protect_main include만, `~DEFAULT_BRANCH` → `refs/heads/main`). 이것은 1단계 변경을 다시 적용하는 의도된 diff다. 다른 change는 나오면 apply하지 않는다.
  - state에 protect-main이 없는 경우(apply가 중간에 실패): **import 2 / change 1 / create 0 / destroy 0**. 이 plan에서도 change는 include 하나뿐이어야 한다.
- 복구 과정에서 state를 맞춰야 하면 import를 쓴다. **복구용 import에도 같은 중단 조건을 적용한다.** import 전후로 위 게이트 A(비교)를 통과해야 하고, 실패하면 중단한다.
  ```sh
  terraform import github_repository_ruleset.protect_main platform-infra:28547545
  gh api repos/$REPO/rulesets/$RS > imported-raw.json
  [ "$(jq -c "[$UA]" before-raw.json)" = "$(jq -c "[$UA]" imported-raw.json)" ] \
    || { [ "$(jq -c "[$UA]" before-raw.json)" = "[false]" ] && [ "$(jq -c "[$UA]" imported-raw.json)" = "[true]" ]; } \
    || { echo "중단: import 후 예외 필드가 허용 범위 밖이다"; exit 1; }
  diff <(jq -S "$CMP_A" before-raw.json) <(jq -S "$CMP_A" imported-raw.json) >/dev/null || { echo "중단: import 후 비교 실패"; exit 1; }
  jq -e '.conditions.ref_name.include == ["~DEFAULT_BRANCH"] and .enforcement == "active"' imported-raw.json >/dev/null \
    || { echo "중단: import 후 복구 기준 include 또는 enforcement가 다르다"; exit 1; }
  ```
  - 복구용 import도 게이트 A(위 비교)와 게이트 B(복구 기준 include·enforcement)를 모두 통과해야 한다. 하나라도 실패하면 중단한다.
- 복구 뒤 코드를 되돌리는 PR을 올리거나 state를 맞춘다. 이 사이 `terraform apply`는 하지 않는다.

## 6. protect-dev 효력 확인 (2단계 직후, 필수)

- ruleset은 ref 패턴 대상이라 dev 브랜치가 없어도 만들 수 있다는 것은 GitHub 문서 기준 **추정**이다. 실제 효력은 아래로 확인한다.
  ```sh
  gh api repos/ranikun-labs/platform-infra/rulesets/<protect-dev ID> --jq '{enforcement, include: .conditions.ref_name.include}'
  ```
- dev 브랜치를 만든 뒤 적용 규칙을 읽는다. 읽기만 하는 명령이다.
  ```sh
  gh api repos/ranikun-labs/platform-infra/rules/branches/dev
  ```
  - `deletion`, `non_fast_forward`, `pull_request` 규칙이 보이면 효력이 있다.
- **push로 차단을 시험하지 않는다.** 규칙이 실제로 없으면 dev가 바뀌거나 삭제될 수 있다. 차단 확인은 위 읽기 확인으로 한다.
- 위 읽기 확인이 불가능하면: dev 생성 ~ 보호 확인 사이에는 Writer·CI 작업을 하지 않는다(Owner 단독 창).

## 7. 2단계 실행 순서 (dev 생성, 보호 공백 0)

이 PR로 실행 가능한 단계는 1과 2뿐이다. 기본 브랜치 전환(3)과 protect-develop import(4)는 별도 Owner 승인 후 별도 PR로 연다.

### dev 시작점 (Owner 확정: #101 병합 후 검증된 최신 main HEAD)

- 시작 SHA는 코드에 하드코딩하지 않는다. Owner가 Apply 직전에 확인한 SHA를 `dev_source_sha`로 넣는다.
- plan은 `data.github_branch.main`으로 실제 main HEAD를 읽고, 입력값과 다르면 precondition으로 실패한다.

### 순서

1. #101을 병합한다(Owner 승인 한시 부트스트랩 예외, base main).
2. Merge SHA와 main HEAD를 확인한다: `gh api repos/ranikun-labs/platform-infra/git/ref/heads/main --jq .object.sha`. 두 값이 같거나, Merge SHA가 main HEAD의 조상인지 확인한다.
3. 확인한 main HEAD를 `-var="stage=2" -var="dev_source_sha=<40자리 SHA>"`로 넣는다.
4. 실제 plan은 Owner가 로컬에서 실행한다. **2 add / 0 change / 0 destroy**(protect-dev, dev)가 아니면 중단한다. protect-main 변경, stage 1 리소스 생성이 나와도 중단한다.
5. Owner가 로컬에서 apply한다.
6. GitHub에서 다시 조회해 확인한다: `gh api repos/ranikun-labs/platform-infra/branches/dev --jq .commit.sha`(입력 SHA와 같아야 한다), `gh api repos/ranikun-labs/platform-infra/rules/branches/dev`(protect-dev 규칙), `gh api repos/ranikun-labs/platform-infra --jq .default_branch`(main 그대로).

### 복구

- protect-dev 삭제는 일반 복구 절차가 아니다. 별도 Owner 승인이 필요하며, dev 브랜치가 있는 동안에는 dev 보호가 유지되어야 한다(dev를 보호 없이 두지 않는다).
- dev 브랜치 삭제는 되돌리기 어려우므로 별도 Owner 승인을 받은 뒤에만 한다. 두 리소스 모두 `prevent_destroy`다.

## 8. 4단계 (protect-develop import)

- 본문은 실측과 같아 change 0이어야 한다. change가 나오면 apply하지 않는다.
- 4단계 apply 후 protect-develop은 state에 편입되지만 **삭제되지 않는다**. 삭제는 4b(별도 PR, 별도 Owner 승인).
- 삭제 전에 `develop` 브랜치 존재 여부와 그 브랜치를 쓰는 워크플로가 없는지 확인한다.

## 9. 자동 실행 제외 검증

- `dev-platform-plan`, `dev-shared-plan`, `dev-github-settings-plan`, `dev-terraform-apply`의 `paths` 필터에 이 root 경로가 없다.
- 워크플로가 `environments/dev/*`를 순회하는 glob은 없다(PR 작성 시 grep으로 확인).
- `terraform-validate.yml` 매트릭스에 `platform-infra-self`를 추가했다. 이 job은 AWS·GitHub 자격 단계가 없다.

## 10. drift 확인 (분기별, Owner 로컬)

- CI가 plan하지 않으므로 drift를 자동으로 못 잡는다. 분기마다 Owner가 `terraform plan -var="stage=<현재 단계>" -detailed-exitcode`를 실행한다.
- 실행 결과가 0(no change)이어야 한다. 2이면 drift가 있으니 원인을 확인하고 apply하지 않는다.
- 이 점검을 수행하는 주기와 책임자는 Owner다. 자동화는 후속 과제다.

## 11. state 손상 시 복구

- state에서 리소스가 사라졌거나 손상되면 import 블록을 다시 실행한다(import 블록은 `imports.tf`에 있다). `terraform plan`에서 import가 나오면 그 값으로 apply한다.
- 이미 state에 있는 주소는 import 블록이 무시된다.
- 복구 후 반드시 §5의 보존 속성 jq diff를 다시 수행한다.
- state 복구 절차는 §5-1의 Plan 허용 형태와 중단 조건을 그대로 적용한다. 허용되는 plan은 change 1(include만) 또는 import 2 / change 1 / create 0 / destroy 0 뿐이다. 그 밖의 plan이면 apply하지 않는다.

## 12. 도구 한계

- provider 6.13.0 github ruleset 스키마 기준. 표현하지 못하는 속성:
  - `require_extra_approval_for_unattributed_changes` (1단계 전 false, 1단계 apply 후 true. GitHub 기본값은 켜짐. §5-2)
  - `dismissal_restriction` (실측 disabled, allowed_actors 없음. 1단계 후에도 같음)
- 이 두 속성은 provider가 보내지 않는다. provider가 ruleset을 PUT하거나 create할 때마다 GitHub 기본값이 들어갈 수 있다. 확인은 §5 게이트 A가 한다.
- protect-dev(2단계 create)도 같은 이유로 `require_extra_approval_for_unattributed_changes = true`로 생성될 가능성이 높다(추정). §6 확인 때 실제 값을 기록한다. 승인 수가 0이면 효과가 없다.
- `terraform plan`은 이 필드의 차이를 보여 주지 않는다. 따라서 drift 점검(§10)의 exit 0만으로 이 값이 그대로라고 볼 수 없다. 분기 점검 때 gh api로 함께 읽는다.
- `github_repository_ruleset` data source가 6.13.0에 없어 선행 조건 확인은 읽기 명령(gh api)으로 한다.

## 13. 실패 복구 요약

| 실패 | 조치 |
| --- | --- |
| 1단계 게이트 A(한정 예외 적용 후) 또는 B 실패 | 즉시 중단. §5-1의 정규화 PUT 복구, 복구 후 비교(게이트 A와 같은 한정 예외) 통과 확인 |
| 2단계 효력 확인 실패 | 즉시 중단하고 Owner에게 보고. protect-dev 삭제는 별도 Owner 승인 대상이며 dev 보호는 유지한다 |
| 2단계 plan이 create 2(protect-dev, dev)가 아님 | apply 금지 |
| 4단계 change가 0이 아님 | apply 금지, 값 차이를 Jira에 기록 |

## 14. 승인 경계

- 이 README와 PR은 **절차 초안**이다. 실제 단계별 apply, DEC-085 예외 발효, protect-develop 삭제는 각각 별도 Owner 승인이다.
- 이 PR은 plan·apply를 실행하지 않았다.
