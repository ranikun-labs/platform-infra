# DEV Terraform OIDC roles (one-time administrator bootstrap)

Rule for the DEV tfvars secrets (`DEV_SHARED_TFVARS_JSON`, `DEV_PLATFORM_TFVARS_JSON`): configuration values only. Never put passwords, tokens, or keys in them. Keep secrets in their own secret store and reference them by name or ARN.

**Owner 위험 수용(2026-12-03): DEV apply 역할 `AdministratorAccess`. 범위: main에서 Owner가 승인한 실행까지. 실행마다 `dev-infra-apply` Owner 승인으로 통제한다. PROD 전 최소 권한으로 복귀한다.**

This root creates three OIDC roles. It is applied **once, by an administrator, by hand**. CI never plans or applies this root. Its state key (`dev/github-terraform-apply/terraform.tfstate`) is outside every role's S3 grant.

## Roles

| Role (repo variable) | Used by | Trust `sub` (environment) | Permissions |
| --- | --- | --- | --- |
| apply (`DEV_TERRAFORM_APPLY_ROLE_ARN`) | `apply` job, after approval | `repo:ranikun-labs@211108135/platform-infra@1416285118:environment:dev-infra-apply` | AdministratorAccess (accepted risk, above) |
| PR plan (`DEV_TERRAFORM_PR_PLAN_ROLE_ARN`) | `plan` job on pull requests and `workflow_dispatch` (`-lock=false`, no storage) | `repo:ranikun-labs@211108135/platform-infra@1416285118:environment:dev-plan-pr` | ReadOnlyAccess; state read only for the `dev/shared` and `dev/platform` state files and their `.tflock` objects; listing only for the exact `s3:prefix` values `env:/` and the four state and lock keys; no `plans/` object read or listing; S3 objects outside them denied; secret values denied |
| push plan (`DEV_TERRAFORM_PUSH_PLAN_ROLE_ARN`) | `plan` job on pushes to `main` only | `repo:ranikun-labs@211108135/platform-infra@1416285118:environment:dev-plan` | ReadOnlyAccess kept (fallback option, see Known limits); state files read only; write and delete only on the lock objects `dev/<root>/terraform.tfstate.tflock`; write to `plans/*`; S3 reads and writes outside state and `plans/*` denied in every bucket; secret values denied |

- `aud` = `sts.amazonaws.com` for all three. Trust has no `ref` condition. The IAM condition key for the GitHub OIDC `ref` claim was not verified, so it is not used. Each role is bound to one environment instead, and the environment's branch policy is what limits it.
- Every `sub` is an exact string. No wildcard.
- The `sub` carries immutable IDs in the form GitHub issues (owner 211108135, repository 1416285118). It is derived in `main.tf`, not taken as input.

**Required before any role is used (Owner settings in GitHub):**

1. `dev-infra-apply`: deployment branch policy = `main` only, required reviewer = Owner. An environment sub has no ref in it, so this policy is the only thing that keeps other branches and pull requests out of the apply role.
2. `dev-plan`: deployment branch policy = `main` only. Push plan role only.
3. `dev-plan-pr`: deployment branch policy allows pull request runs. PR plan role only.
4. Both `dev-plan` and `dev-plan-pr` hold the tfvars secrets (`DEV_SHARED_TFVARS_JSON`, `DEV_PLATFORM_TFVARS_JSON`, same names, values set separately per environment, configuration values only).

## Backend locking and state access

- All DEV roots use S3 native locking (`use_lockfile = true`). The lock object is `<state key>.tflock`. No DynamoDB table is used.
- Push plan role: state files are read-only (`dev/shared/terraform.tfstate`, `dev/platform/terraform.tfstate`). It writes and deletes only the two `.tflock` objects, and writes only `plans/*`. A `DenyStateFileWrites` statement enforces the state-file rule.
- PR plan role: reads only the `dev/shared` and `dev/platform` state files and their `.tflock` objects. It may list only the exact `s3:prefix` values `env:/` (the S3 backend's workspace discovery, observed as the only listing call during a `-lock=false` plan) and the two state keys and two lock keys. Any other prefix, including unprefixed listing, is denied for `ListBucket` and `ListBucketVersions`, so `plans/` keys cannot be enumerated. It cannot read `plans/` objects.
- `workflow_dispatch` takes the PR path (read-only). It never gets the push role.

## Rendered policy contract (checked by CI)

- `tests/rendered/*.json` holds the policies and trust documents as Terraform renders them. `.github/scripts/test_bootstrap_policies.py` checks them in CI: each statement has exactly one of `Action` or `NotAction`; the PR role cannot list or read `plans/`; the push role cannot write state files; each trust `sub` is exact.
- Re-render after changing `main.tf`: `python3 .github/scripts/render_bootstrap_policies.py` (set `TERRAFORM` to a binary other than `terraform` if needed). It copies `main.tf`, `variables.tf`, `outputs.tf` to a scratch directory, swaps the backend and provider for a skip-everything provider, runs `terraform plan -out` (no apply, no AWS call), and writes `tests/rendered/*.json`. CI runs it with `--check` and fails on any difference. Note: the trust fixtures were regenerated in Terraform's key order, so their diff is reordering only.

## Plan artifact (no public artifact)

The plan job stores the reviewed plan in the state bucket, not in a GitHub artifact:

- Key: `plans/<root>/<run_id>-<run_attempt>.tfplan`. Each attempt writes a new key.
- The plan job's job output carries the SHA-256 of the file. The apply job downloads the object with the apply role, checks the SHA-256 against that output, and applies only that file.
- The GitHub job summary and logs show addresses, actions, and changed attribute **names** only. No values.
- Apply log (`.github/scripts/filter_apply_log.sh`): on success the job prints only the `Apply complete!` summary. The Outputs block is never printed. On failure it prints each `Error:` block with its body, so a cause such as a state lock conflict is visible in the job log. The filter is tested by `test_apply_log_filter.py`.
- Known risk: an `Error:` body can contain a value (for example, a `Lock Info` `Info` field or a provider message that echoes an attribute). The failure path accepts that risk so that the cause can be diagnosed from the job log. Do not paste a failure log into a ticket or chat without reading it first. If an error body must not reach the log, the Owner must decide to narrow the filter again.
- The object is encrypted by the bucket's encryption setting. Access is limited by IAM to the push plan role (write), and to the apply role (read).

External requirements (outside this repository; the bucket is not managed here):

1. Bucket `ranikun-dev-tfstate-<ACCOUNT_ID>` keeps its existing encryption, versioning, and public-access block.
2. Lifecycle for `plans/`: expire current and noncurrent objects after 7 days. Set it with `manage_plan_prefix_lifecycle = true` in this root, or by hand. **Enabling it through this root replaces the bucket's whole lifecycle configuration.** Read the existing rules first and merge them in before enabling. An expired plan makes the apply fail closed.
3. Bucket policy: no statement may grant access to `plans/*` beyond the three roles above. Check it when you run the bootstrap.

## One-time steps

1. Confirm the account has the GitHub OIDC provider `token.actions.githubusercontent.com` and the state bucket `ranikun-dev-tfstate-<account-id>`.
2. Confirm the environment settings listed in "Required before any role is used".
3. Use an administrator session for the DEV account. Keep variable values in a private file outside the repository.
4. Initialize with the backend, then save and review the plan:

   ```bash
   cd environments/dev/github-terraform-apply
   terraform init -input=false -lockfile=readonly \
     -backend-config='bucket=ranikun-dev-tfstate-<ACCOUNT_ID>' \
     -backend-config='region=ap-northeast-2' \
     -backend-config='allowed_account_ids=["<ACCOUNT_ID>"]'
   terraform plan -input=false -var-file=/private/path/bootstrap.tfvars -out=/private/path/bootstrap.tfplan
   terraform show /private/path/bootstrap.tfplan   # review: 3 roles, 4 policy attachments or inline policies, no other changes
   ```

5. Apply the reviewed plan once: `terraform apply /private/path/bootstrap.tfplan`.
6. Set repository variables from the outputs: `DEV_TERRAFORM_APPLY_ROLE_ARN` = `apply_role_arn`, `DEV_TERRAFORM_PR_PLAN_ROLE_ARN` = `pr_plan_role_arn`, `DEV_TERRAFORM_PUSH_PLAN_ROLE_ARN` = `push_plan_role_arn`.
7. Delete the private plan and tfvars files after use.

## Known limits

- The apply role can do anything in the DEV account. It is limited only by the `dev-infra-apply` approval, the `main` branch policy, and the destroy guard in the workflow (the guard is not in IAM).
- ReadOnlyAccess covers many read APIs. The PR and push plan roles keep ReadOnlyAccess. Reasons: the explicit Describe/List/Get list for every service the DEV roots refresh is not yet inventoried, and an incomplete list fails plan refresh. Instead, the S3 denies cover object reads and listing (state and plans only), and secret values are denied. Other read APIs (for example SSM parameters) are still readable. Follow-up: inventory the refresh services and replace ReadOnlyAccess with an explicit list before PROD.
- Apply role `GetSecretValue` is intentionally not denied (Owner decision, 2026-12-03). Terraform may need to read secret versions to plan or apply. The control is the `dev-infra-apply` approval gate, not a secret-read deny.
- `dev-plan-pr` can be requested by a workflow on any branch, not only by pull requests (a branch policy cannot match PR merge refs). The PR role is read-only and cannot read secret values, but the job that uses `dev-plan-pr` can read its tfvars secret. Owner decision.
- Before PROD: replace `AdministratorAccess` with a least-privilege policy and re-verify the DEV roots against it.
