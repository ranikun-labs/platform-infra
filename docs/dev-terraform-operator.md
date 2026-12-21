# Local DEV Terraform operator interface

This candidate does not create or authorize its S3 backend or IAM roles. AWS execution and runtime provisioning are not approved by this document. Before use, separately approve the DEV account, role, backend, resource changes and cost; verify the S3 bucket's ownership, encryption, locking permissions and isolation, and IAM boundaries for each root. A successful identity check does not prove those boundaries. Never use production credentials or a production backend.

Install Terraform 1.10.5 and AWS CLI, and activate the separately authorized assumed role. Supply its **role name** (not a session name), the 12-digit DEV account ID, and the existing DEV state bucket and its region. The active STS identity must match the account and role exactly. Backend keys are fixed in the selected root, with encryption and native S3 locking enabled. The script operates on one of `shared`, `platform`, `carelog`, `finance`, or `identity-lambda` at a time; it does not assume a role or bootstrap the backend. Every `plan` runs the deletion gate that CI also uses (`.github/scripts/plan_destroy_gate.sh`, block policy): a plan that deletes or replaces any resource is removed and no context is written. This local path checks only deletion and replacement, the same as CI; it does not run the NAT-free shape check. There is no `allow_destroy`-style exception here, so an intended deletion cannot be done with this script. Supply the root's other required variables through a separately protected `terraform.tfvars` in the root or `TF_VAR_*` environment variables. The script supplies the expected account ID itself.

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
# Obtain explicit approval of the exact plan and its printed SHA-256.
scripts/dev-terraform apply carelog /private/path/carelog.tfplan REVIEWED_64_CHARACTER_SHA256
```

The CI role that GitHub Actions uses (`DEV_TERRAFORM_CI_ROLE_ARN`) is a separate, Owner-approved bootstrap; its decision record is [docs/decisions/0001-dev-ci-single-admin-role.md](decisions/0001-dev-ci-single-admin-role.md). This local operator path does not use it.

Plan and `.dev-context` files are sensitive: keep them in a private location outside the repository, do not upload or commit them, and delete both after use. The context file binds the intended root, role, account and backend to the digest for accidental mismatch detection; it is not a signature or proof of approval. The apply command checks the supplied reviewed digest against a private copy and applies those exact bytes. Treat the printed digest as a confirmation of the reviewed file, not as approval. Terraform may reject stale plans; generate and review a new plan rather than bypassing that check. Verify the identity, backend and plan contents independently before approval. Do not expose plan output or variable values in shared logs.

## DEV Terraform 실행 기준: dev (RPL-499, 2026-12-21 Owner 승인)

- 기능 브랜치 → `dev` → `main` 순서로 병합한다. 기본 브랜치는 3단계 후 `dev`다.
- `dev` 병합(push)이 DEV Terraform plan을 자동 실행하고, 같은 승인 게이트(`dev-infra-apply`)를 거쳐 apply한다.
- `main` push는 DEV apply를 하지 않는다(PROD가 없고 릴리즈 전용이다). `main` 대상 PR은 같은 저장소의 `dev` 브랜치에서만 올 수 있다(`main-source-guard.yml`).
- 병합 순서: 이 PR은 `dev` 브랜치 생성(platform-infra-self stage 2) 뒤에 `main`에 병합한다. 병합 전에는 `dev`가 없어 DEV apply가 실행되지 않는다. 병합 승인은 Owner가 한다(운영 apply 경로 변경).
- 되돌리기: 워크플로 트리거 기준을 `main`으로 되돌리는 PR을 연다. 기본 브랜치는 platform-infra-self stage 2로 낮춘다.
- 주의: 다른 저장소 설정 워크플로(`dev-github-settings-*`)는 environment 배포 정책이 main 전용이라 `main`에 남긴다. 기본 브랜치가 dev가 된 뒤 수동 실행은 `ref=main`을 지정한다. 지정하지 않으면 건너뛴다.
