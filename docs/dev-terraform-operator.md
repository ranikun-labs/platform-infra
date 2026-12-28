# Local DEV Terraform operator interface

This candidate does not create or authorize its S3 backend or IAM roles. AWS execution and runtime provisioning are not approved by this document. Before use, separately approve the DEV account, role, backend, resource changes and cost; verify the S3 bucket's ownership, encryption, locking permissions and isolation, and IAM boundaries for each root. A successful identity check does not prove those boundaries. Never use production credentials or a production backend.

Install Terraform 1.10.5 and AWS CLI, and activate the separately authorized assumed role. Supply its **role name** (not a session name), the 12-digit DEV account ID, and the existing DEV state bucket and its region. The active STS identity must match the account and role exactly. Backend keys are fixed in the selected root, with encryption and native S3 locking enabled. The script operates on one of `shared`, `platform`, `carelog`, `finance`, `identity-lambda`, `devai-alarms`, `operator-audit`, or `document-hub` at a time; it does not assume a role or bootstrap the backend. Any other root, including `release-boundaries` and `github-terraform-apply`, is rejected. Both are trust roots that change the IAM boundaries they run under (`docs/decisions/0003-terraform-execution-tiers.md` section 7), and this tool does not grant them an independent approval path. `document-hub` needs two Owner values with no default, `max_read_request_units` and `max_write_request_units`; without them its precondition fails the plan. Supply them through a protected tfvars or `TF_VAR_*`, not through the repository. Every `plan` runs the deletion gate that CI also uses (`.github/scripts/plan_destroy_gate.sh`, block policy): a plan that deletes or replaces any resource is removed and no context is written. This local path checks only deletion and replacement, the same as CI; it does not run the NAT-free shape check. The only deletion exception is an exact-address allowance: `--allow-delete-address EXACT_ADDRESS` (repeatable) on `plan`. It passes only a planned resource whose action is exactly `delete` at that address. Wildcards, prefixes, replaces, and any other delete or replace still block the whole plan. An address that is not a planned delete-only change fails the plan. The accepted addresses are written after the six base lines in the `.dev-context` file, and `apply` re-runs the gate on the reviewed bytes with that list. `--approval-ref APPROVAL_REF` (Jira key or decision ID) is required with every `--allow-delete-address` and is rejected without one. There is no global allow-all path. Any unlisted delete or replace blocks the plan. Each `plan` and `apply` appends one JSON line (UTC time, root, addresses, approval reference, plan SHA-256, result) to an append-only local log. The default is `${XDG_STATE_HOME:-$HOME/.local/state}/dev-terraform/audit.jsonl`. Override it with `DEV_TERRAFORM_AUDIT_LOG`, which must be outside the repository. The log never records the account ID or role. Failures before Terraform runs (bad arguments, identity check) are not logged. CI does not use this option. This document does not grant approval.

**Reuse procedure (any dev-terraform root):** the Owner approves the exact address(es) and an approval reference → `plan ROOT PLAN --allow-delete-address ADDR --approval-ref REF` → review the printed addresses and `show` output → approve the printed SHA-256 → `apply`. `apply` always re-runs the destroy gate on the reviewed bytes with the addresses recorded in `.dev-context`. Removing those lines from the context cannot skip the check; the plan is then judged by the plain block rule. The `approval-ref` is only format-checked and written to the audit log. It is not verified against an approval record or the plan bytes, so it does not prove that an approval exists. Supply the root's other required variables through a separately protected `terraform.tfvars` in the root or `TF_VAR_*` environment variables. The script supplies the expected account ID itself.

```bash
export DEV_AWS_ACCOUNT_ID=123456789012
export DEV_AWS_ROLE_NAME=approved-dev-role
export DEV_STATE_BUCKET=approved-dev-state-bucket
export DEV_STATE_REGION=ap-northeast-2
scripts/dev-terraform plan carelog /private/path/carelog.tfplan
# Initialize a private temporary data directory for inspection; no backend or AWS credentials.
inspect_dir=$(mktemp -d)
TF_DATA_DIR="$inspect_dir" terraform -chdir=environments/dev/carelog init -backend=false -input=false -lockfile=readonly
TF_DATA_DIR="$inspect_dir" terraform -chdir=environments/dev/carelog show /private/path/carelog.tfplan
rm -rf -- "$inspect_dir"
# Only with a separately approved exact address and approval reference (example shows the shape, not an approval):
# scripts/dev-terraform plan identity-lambda /private/path/identity.tfplan --allow-delete-address 'EXACT_ADDRESS' --approval-ref APPROVAL_REF
# Obtain explicit approval of the exact plan and its printed SHA-256.
scripts/dev-terraform apply carelog /private/path/carelog.tfplan REVIEWED_64_CHARACTER_SHA256
```

The CI role that GitHub Actions uses (`DEV_TERRAFORM_CI_ROLE_ARN`) is a separate, Owner-approved bootstrap; its decision record is [docs/decisions/0001-dev-ci-single-admin-role.md](decisions/0001-dev-ci-single-admin-role.md). This local operator path does not use it.

Plan and `.dev-context` files are sensitive: keep them in a private location outside the repository, do not upload or commit them, and delete both after use. The context file binds the intended root, role, account and backend to the digest for accidental mismatch detection; it is not a signature or proof of approval. The apply command checks the supplied reviewed digest against a private copy and applies those exact bytes. Treat the printed digest as a confirmation of the reviewed file, not as approval. Terraform may reject stale plans; generate and review a new plan rather than bypassing that check. Verify the identity, backend and plan contents independently before approval. Do not expose plan output or variable values in shared logs.

## DEV Terraform 실행 기준: dev (RPL-499, 2026-12-21 Owner 승인)

목표 흐름: 기능 브랜치 → `dev` → `main`. `main`은 정식 릴리즈 전용이며 DEV apply 경로가 아니다.
이 문서는 PR #116(워크플로 트리거 전환)을 병합하는 순서와, 병합 시점마다 어느 브랜치가 DEV Apply를 일으키는지 적는다.

### 원칙

- DEV Terraform apply는 어느 시점에도 한 브랜치 경로만 쓴다. 두 경로가 동시에 apply하지 않는다.
- 기존 main push 경로(`main` 트리거 DEV plan·apply)는 **승격 PR(dev → main) 병합 시점**에 끊긴다. 그 전까지는 구 경로가 유지된다.
- `dev` 신 경로는 운영 세션이 environment 배포 브랜치 정책(`dev-plan`, `dev-infra-apply`)을 `dev`로 바꾼 뒤에만 실제로 apply한다.

### 병합 경로 (부트스트랩 예외 없음)

기존 Governance에 이 PR만을 위한 한정 예외는 없다(#101 1회 예외는 재사용 불가, `environments/dev/platform-infra-self/README.md` §7). 그래서 다음 순서로 간다.

1. `dev` 브랜치를 만든다(platform-infra-self stage 2 apply, Owner). dev 생성은 Owner 단독 창에서 한다.
2. #116의 base를 `main`에서 `dev`로 바꾼다(PR base 변경. 재지정은 Owner 확인 뒤 한다).
3. #116을 `dev`에 병합한다(rebase merge, Owner 확인). `dev` push는 신 워크플로 트리거를 켜지만, 배포 브랜치 정책이 `main`만 허용하면 environment에서 거부된다(아래 표).
4. dev → main 승격 PR을 연다(merge commit, Owner 확인). 이 병합으로 `main` push 트리거가 사라진다.
5. 운영 세션이 `dev-plan`, `dev-infra-apply` 배포 브랜치 정책을 `dev`로 바꾼다(DEC-085, 티켓 요청). 이후 `dev`만 DEV apply한다.

### 시점별 apply 경로

| 시점 | `main` push | `dev` push | DEV apply 결과 |
| --- | --- | --- | --- |
| 1. #116 병합 전 | 구 워크플로: plan·apply 실행(기존 동작) | dev 브랜치 없음 | 구 경로만 |
| 2. #116을 dev에 병합 후, 승격 전 | 구 워크플로가 실행된다(main 트리거 유지) | 신 워크플로 실행. environment 정책이 main만이면 거부 | 구 경로만(이중 apply 없음) |
| 3. 승격 PR 병합 후, 정책 변경 전 | `main` 트리거 없음(동결) | 신 워크플로 실행, environment 정책이 main만이면 거부 | **apply 0 (동결 구간)** |
| 4. 운영 세션이 정책을 dev로 바꾼 뒤 | 트리거 없음 | 신 워크플로만 실행 | dev만 |

- 동결 구간(3번과 정책 변경 전까지): DEV 인프라 변경을 하지 않는다. 필요한 DEV 변경은 정책 변경 뒤로 미룬다.
- "main push에서 DEV Apply가 도는 구조의 종료"는 **승격 PR 병합 시점**이다. #116 병합 시점이 아니다.
- 2번 시점에 신 워크플로가 실행되어도 `dev` 배포 정책이 main만이면 environment 게이트에서 거부되어 apply가 실행되지 않는다. 이 거부가 이중 apply를 막는 장치다. 이 가정은 승격 병합 전까지 environment 정책이 `main`만 허용한 상태로 유지될 때만 성립한다(5단계 전에는 바꾸지 않는다).

### 배포 브랜치 정책 원칙 (운영 세션)

- `dev-plan`, `dev-infra-apply` environment의 배포 브랜치 정책은 **언제나 한 브랜치만 허용한다.** `main`과 `dev`를 동시에 허용하지 않는다(두 브랜치가 모두 apply 경로가 되는 창을 만들지 않는다).
- 변경은 추가가 아니라 **교체**다: `main`을 빼고 `dev`를 넣는 한 번의 변경으로 한다.
- 교체 시점은 승격 병합 뒤(아래 5단계)다. 그 전에 바꾸면 구 `main` 경로가 거부되어 DEV apply가 끊긴다.
- 이 PR은 environment 설정을 바꾸지 않는다.

### 선행 조건

1. (5단계, 승격 병합 뒤) 운영 세션이 `dev-plan`, `dev-infra-apply` environment의 배포 브랜치 정책을 `main`→`dev`로 교체한다(DEC-085, 티켓 요청). 위 원칙대로 한 번에 교체한다.
2. `dev-github-settings`는 main 유지. 근거: 이 environment의 배포 브랜치 정책은 `main` 전용이고, `.github/scripts/check_dev_github_settings_environment.sh`가 `[{"name":"main","type":"branch"}]`만 허용한다. `dev-github-settings-*` 워크플로를 `dev`로 옮기려면 이 정책을 먼저 바꾸고 check 스크립트와 테스트를 함께 고치는 별도 변경이 필요하다.
3. OIDC: IAM 변경은 필요 없다. trust는 environment 기준이며 `sub`에 ref 조건이 없다(`environments/dev/github-terraform-apply/main.tf` 23-33, 174, 281). `dev` 전환으로 IAM 정책은 바뀌지 않는다.

### 오래된 문구 갱신 대상

- `environments/dev/github-terraform-apply/README.md` 5, 13, 14, 25, 26행: 실행 기준(`main`)과 environment 정책 문구는 승격 후 `dev` 기준으로 바뀐다. 이 PR에서는 "후속 변경" 주석으로 표시만 한다.
- `docs/decisions/0001-dev-ci-single-admin-role.md` 13-14행: 결정 본문은 바꾸지 않는다. "후속 변경(RPL-499): 트리거 기준이 dev로 바뀐다" 주석 1줄만 추가한다.

### main-source-guard의 현재 효력

- `main-source-guard`는 **권고용**이다. Required Check로 지정되기 전에는 `main` 직접 병합을 막지 않는다. "직접 병합 차단 완료"로 보고하지 않는다.
- Required 지정은 `protect-main` ruleset 변경이다. 별도 Owner 승인과 platform-infra-self 후속 변경(stage 4 이후 또는 별도 PR)으로 한다.

### 되돌리기

- 워크플로 트리거를 `main`으로 되돌리는 PR을 연다. 되돌리는 동안에도 동결 구간 규칙을 지킨다.
- 기본 브랜치는 platform-infra-self stage 2로 낮춘다(`default_branch`가 main으로 돌아간다).
- `dev` 브랜치 삭제와 protect-dev 삭제는 이 PR 범위 밖이다. Owner 별도 승인 후 실행한다.

### 주의

- `dev-github-settings-*` 수동 실행은 `ref=main`을 지정한다. 기본 브랜치가 dev가 된 뒤 기본 ref로 실행하면 main 전용 job이 건너뛰어진다(실패가 아니라 skip).
