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
terraform plan -var="stage=<단계>" -input=false -no-color
```

- `<DEV state 버킷 이름>`, `<버킷 리전>`은 `environments/dev/github-repo-settings`의 CI init 값을 Owner가 확인해 넣는다. 이 문서와 커밋에는 계정 ID를 쓰지 않는다.
- `stage`는 1~4다. 한 번에 한 단계만 올리고 단계 사이에 실제 GitHub 상태를 읽어 확인한다.

## 4. 단계 (stage)

| stage | 변경 | 선행 조건 | 기대 plan | 확인할 것 |
| --- | --- | --- | --- | --- |
| 1 | protect-main(28547545) import, include `~DEFAULT_BRANCH` → `refs/heads/main`, 기본 브랜치 import(main) | 이 PR 병합, 실측 JSON 보존(§5 1단계) | **import 2 / change 1 / create 0 / destroy 0** | change는 include 하나만. 나머지 규칙·파라미터는 그대로. |
| 2 | protect-dev 신규 생성(대상 `refs/heads/dev`, 삭제·force push 금지, PR 필수, 병합 rebase) | 1단계 apply 후 protect-main 실측이 그대로인지 읽기 확인 | **create 1 / change 0 / destroy 0** | 생성 직후 §6 효력 확인. dev 브랜치는 아직 없다. |
| 3 | 기본 브랜치를 dev로 변경 | 아래 **3단계 선행 조건** 전부 충족 | **change 1 / create 0 / destroy 0** | 변경 대상이 `github_branch_default`뿐인지. 다른 리소스가 나오면 apply 금지. |
| 4 | protect-develop(28547607) import만 | 3단계 apply 후 기본 브랜치가 dev인지 읽기 확인 | **import 1 / change 0 / destroy 0** | 본문이 실측과 같아 change가 0이어야 한다. |
| 4b(별도 PR) | protect-develop 삭제 | 4단계 import 후 Owner 별도 승인 | destroy 1 | 이 PR에는 없다. `removed` 블록으로 따로 한다. |

- 원래 계획의 "4차 import 1 + destroy 1"은 한 plan에서 나올 수 없다(같은 주소를 import하면서 destroy할 수 없다). 그래서 삭제를 4b로 분리했다.

### 3단계 선행 조건 (모두 충족해야 한다)

1. protect-main(28547545)이 active이고 include가 `refs/heads/main`인지 읽기 확인.
2. protect-dev가 active이고 include가 `refs/heads/dev`인지 읽기 확인.
3. `dev` 브랜치가 존재하는지 확인. 기본 브랜치를 없는 브랜치로 바꾸면 GitHub가 거부하거나 저장소가 불안정해진다.
4. 이 3가지를 읽기 명령으로 확인하고 결과를 PR 또는 Jira에 남긴다.

```sh
gh api repos/ranikun-labs/platform-infra/rulesets --jq '.[] | [.id,.name,.target,.enforcement] | @tsv'
gh api repos/ranikun-labs/platform-infra/rulesets/28547545 --jq '{enforcement, include: .conditions.ref_name.include}'
gh api repos/ranikun-labs/platform-infra/branches/dev --jq .name
```

## 5. 1단계 보존 속성 검증 (필수)

provider 6.13.0은 `require_extra_approval_for_unattributed_changes`를 표현하지 못한다. 실측값은 `false`다.
**plan의 개수가 맞는 것만으로는 승인하지 않는다.** 다음 순서로 확인한다.

1. apply 전에 실측 JSON을 저장한다. 이 PR 작성 시점의 실측 JSON과 include 외 모든 필드가 같은지 먼저 확인한다.
   ```sh
   gh api repos/ranikun-labs/platform-infra/rulesets/28547545 > before-28547545.json
   ```
2. stage 1 apply를 한다.
3. apply 후 다시 읽는다.
   ```sh
   gh api repos/ranikun-labs/platform-infra/rulesets/28547545 > after-28547545.json
   ```
4. `include` 외 모든 필드를 jq로 비교한다. 비교 대상에는 `require_extra_approval_for_unattributed_changes`, `dismissal_restriction`, `bypass_actors`, `enforcement`, `rules`가 모두 들어간다.
   ```sh
   diff <(jq -S 'del(.conditions, .updated_at, .etag, ._links)' before-28547545.json) \
        <(jq -S 'del(.conditions, .updated_at, .etag, ._links)' after-28547545.json) && echo SAME
   ```
   - 출력이 SAME이 아니면(속성 누락·초기화·약화) **즉시 중단한다.**
5. 실패 시 복구: Owner가 `gh api -X PUT repos/ranikun-labs/platform-infra/rulesets/28547545 --input <사전 JSON에서 include만 원래 값으로 둔 파일>`로 사전 JSON을 적용한다. 복구 뒤에는 코드를 되돌리는 PR을 올리거나 state를 맞춘다. 이 사이 `terraform apply`는 하지 않는다.
   - 주의: 복구 PUT의 `include`는 **원래 값 `~DEFAULT_BRANCH`** 으로 둔다. 1단계 변경이 되돌아가야 한다(이 PUT이 1단계 전체를 되돌린다).
6. 1차 전·후 기본 브랜치도 `gh api repos/ranikun-labs/platform-infra --jq .default_branch`로 확인한다(main이어야 한다).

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

## 7. 3단계 실행 순서 (보호 공백 0)

1. 2단계 apply(protect-dev 생성).
2. §6 효력 확인.
3. Owner가 `main`에서 `dev` 브랜치를 생성한다. dev 생성 직후 §6의 `rules/branches/dev`를 읽는다.
4. §4 선행 조건 3가지를 읽기로 확인한다.
5. 3단계 plan(change 1)을 보고 apply한다.
6. 3단계 후 `gh api repos/ranikun-labs/platform-infra --jq .default_branch`가 dev인지 확인한다.
- main 전용 워크플로(`github.ref == refs/heads/main`)는 영향이 없다. `workflow_dispatch`는 `ref=main`으로 실행한다는 운영 규칙을 지킨다.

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

## 12. 도구 한계

- provider 6.13.0 github ruleset 스키마 기준. 표현하지 못하는 속성:
  - `require_extra_approval_for_unattributed_changes` (실측 false)
  - `dismissal_restriction` (실측 disabled, allowed_actors 없음)
- 이 두 속성은 provider가 보내지 않는다. GitHub가 기본값으로 되돌릴 가능성이 있다. 실측 기본값이 둘 다 같아서 약화 위험은 낮지만, 확인은 §5의 diff가 한다.
- `github_repository_ruleset` data source가 6.13.0에 없어 선행 조건 확인은 읽기 명령(gh api)으로 한다.

## 13. 실패 복구 요약

| 실패 | 조치 |
| --- | --- |
| 1단계 보존 속성 diff가 다름 | 즉시 중단. §5 5번의 사전 JSON 복구 |
| 2단계 효력 확인 실패 | 3단계 진행 금지. protect-dev 삭제 전에 Owner 확인 |
| 3단계 선행 조건 중 하나라도 없음 | apply 금지 |
| 3단계 후 default_branch가 dev가 아님 | 이전 값 main으로 되돌리는 PR, Owner 로컬 apply |
| 4단계 change가 0이 아님 | apply 금지, 값 차이를 Jira에 기록 |

## 14. 승인 경계

- 이 README와 PR은 **절차 초안**이다. 실제 단계별 apply, DEC-085 예외 발효, protect-develop 삭제는 각각 별도 Owner 승인이다.
- 이 PR은 plan·apply를 실행하지 않았다.
