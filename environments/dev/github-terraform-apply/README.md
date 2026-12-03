# DEV Terraform OIDC roles (one-time administrator bootstrap)

Rule for the DEV tfvars secrets (`DEV_SHARED_TFVARS_JSON`, `DEV_PLATFORM_TFVARS_JSON`): configuration values only. Never put passwords, tokens, or keys in them. Keep secrets in their own secret store and reference them by name or ARN.

**Owner 위험 수용(2026-12-03): DEV apply 역할 `AdministratorAccess`. 범위: main에서 Owner가 승인한 실행까지. 실행마다 `dev-infra-apply` Owner 승인으로 통제한다. PROD 전 최소 권한으로 복귀한다.**

This root creates three OIDC roles. It is applied **once, by an administrator, by hand**. CI never plans or applies this root. Its state key (`dev/github-terraform-apply/terraform.tfstate`) is outside every role's S3 grant.

## Roles

| Role (repo variable) | Used by | Trust `sub` | Extra trust condition | Permissions |
| --- | --- | --- | --- | --- |
| apply (`DEV_TERRAFORM_APPLY_ROLE_ARN`) | `apply` job, after approval in `dev-infra-apply` | `repo:ranikun-labs@211108135/platform-infra@1416285118:environment:dev-infra-apply` | none | AdministratorAccess (accepted risk, above) |
| PR plan (`DEV_TERRAFORM_PR_PLAN_ROLE_ARN`) | `plan` job on pull requests (`-lock=false`) | `repo:ranikun-labs@211108135/platform-infra@1416285118:environment:dev-plan` | `ref` matches `refs/pull/*/merge` | ReadOnlyAccess; state `dev/*` read only; no `plans/` access; secret values denied |
| push plan (`DEV_TERRAFORM_PUSH_PLAN_ROLE_ARN`) | `plan` job on pushes to `main` | same as PR plan | `ref` equals `refs/heads/main` | ReadOnlyAccess; state `dev/*` read/write (locks); write to `plans/*`; secret values denied |

- `aud` = `sts.amazonaws.com` for all three.
- `sub` values are exact strings. No wildcard appears in any `sub`. The `ref` for PR plans is a pattern because the PR number changes.
- The `sub` carries immutable IDs in the form GitHub issues (owner 211108135, repository 1416285118). It is derived in `main.tf`, not taken as input.

**Required before any role is used: the `dev-infra-apply` environment's deployment branch policy = `main` only, with the Owner as required reviewer.** An environment-based `sub` has no ref in it. Without this policy, a pull request, another branch, or a `workflow_dispatch` on an arbitrary ref could enter the environment and assume the apply role. The plan roles' `ref` condition does not protect the apply role.

## Plan artifact (no public artifact)

The plan job stores the reviewed plan in the state bucket, not in a GitHub artifact:

- Key: `plans/<root>/<run_id>-<run_attempt>.tfplan`. Each attempt writes a new key.
- The plan job's job output carries the SHA-256 of the file. The apply job downloads the object with the apply role, checks the SHA-256 against that output, and applies only that file.
- The GitHub job summary and logs show addresses, actions, and changed attribute **names** only. No values.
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
- ReadOnlyAccess covers many read APIs. The PR and push plan roles are denied only secret values and state-bucket objects outside the allowed prefixes. Other read APIs (for example SSM parameters) are still readable. Before PROD, narrow them.
- The `ref` claim is a standard GitHub OIDC claim. It is not yet captured from a live run for these roles. Confirm with a filtered diagnostic before relying on it.
- Any workflow that runs on `main` with environment `dev-plan` can use the push plan role. Protect `dev-plan` accordingly.
- Before PROD: replace `AdministratorAccess` with a least-privilege policy and re-verify the DEV roots against it.
