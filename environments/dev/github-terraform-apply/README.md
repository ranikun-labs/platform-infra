# DEV Terraform CI role (one-time administrator bootstrap)

Rule for the DEV tfvars secrets (`DEV_SHARED_TFVARS_JSON`, `DEV_PLATFORM_TFVARS_JSON`): configuration values only. Never put passwords, tokens, or keys in them. Keep secrets in their own secret store and reference them by name or ARN.

**Owner 결정(2026-12-03, 린 운영): DEV CI 역할 1개(`ranikun-dev-terraform-ci`), `AdministratorAccess`. PR plan·main push plan·승인된 apply가 모두 이 역할을 쓴다.** 결정 기록: [docs/decisions/0001-dev-ci-single-admin-role.md](../../../docs/decisions/0001-dev-ci-single-admin-role.md). 범위: main에서 Owner가 승인한 apply까지. 실행마다 `dev-infra-apply` Owner 승인으로 통제한다. PROD 전 최소 권한으로 복귀한다.

This root creates one OIDC role. It is applied **once, by an administrator, by hand**. CI never plans or applies this root. Its state key (`dev/github-terraform-apply/terraform.tfstate`) is not granted to the CI role by any S3 policy in this repository, because there is none: the role has administrator access, so the isolation of this root's state is an operator rule, not an IAM boundary.

## Role

| Role (repo variable) | Used by | Trust `sub` (GitHub environment) | Permissions |
| --- | --- | --- | --- |
| DEV CI (`DEV_TERRAFORM_CI_ROLE_ARN`) | `plan` job on pull requests and `workflow_dispatch` (`dev-plan-pr`, `-lock=false`, no apply) | `repo:ranikun-labs@211108135/platform-infra@1416285118:environment:dev-plan-pr` | AdministratorAccess |
| DEV CI | `plan` job on pushes to `main` (`dev-plan`, lock writes and `plans/` writes) | `repo:ranikun-labs@211108135/platform-infra@1416285118:environment:dev-plan` | AdministratorAccess |
| DEV CI | `apply` job after approval (`dev-infra-apply`, main only) | `repo:ranikun-labs@211108135/platform-infra@1416285118:environment:dev-infra-apply` | AdministratorAccess |

- `aud` = `sts.amazonaws.com`. Trust has no `ref` condition. The three `sub` values are one `StringEquals` list (OR), each exact, no wildcard, all for this repository only.
- The `sub` carries immutable IDs in the form GitHub issues (owner 211108135, repository 1416285118). They are derived in `main.tf`, not taken as input.
- The GitHub OIDC provider is **reused** (`github_oidc_provider_arn`), not created here.
- **IAM does not separate the jobs.** Read-only plans are enforced only by the workflow (`-lock=false`, no apply step on PR runs). See Known limits.

**Required before the role is used (Owner settings in GitHub):**

1. `dev-infra-apply`: deployment branch policy = `main` only, required reviewer = Owner. An environment sub has no ref in it, so this policy is the only thing that keeps other branches and pull requests out of the approval path.
2. `dev-plan`: deployment branch policy = `main` only.
3. `dev-plan-pr`: deployment branch policy allows pull request runs. Consider a required reviewer (see Known limits).
4. `dev-plan` and `dev-plan-pr` hold the tfvars secrets (`DEV_SHARED_TFVARS_JSON`, `DEV_PLATFORM_TFVARS_JSON`, same names, values set separately per environment, configuration values only).

## Plan artifact (no public artifact)

The plan job stores the reviewed plan in the state bucket, not in a GitHub artifact:

- Key: `plans/<root>/<run_id>-<run_attempt>.tfplan`. Each attempt writes a new key.
- The plan job's job output carries the SHA-256 of the file. The apply job downloads the object, checks the SHA-256 against that output, and applies only that file.
- The GitHub job summary and logs show addresses, actions, and changed attribute **names** only. No values.
- Apply log (`.github/scripts/filter_apply_log.sh`): on success the job prints only the `Apply complete!` summary. The Outputs block is never printed. On failure it prints each `Error:` block with its body, so a cause such as a state lock conflict is visible in the job log. The filter is tested by `test_apply_log_filter.py`.
- Known risk: an `Error:` body can contain a value (for example, a `Lock Info` `Info` field or a provider message that echoes an attribute). The failure path accepts that risk so that the cause can be diagnosed from the job log. Do not paste a failure log into a ticket or chat without reading it first.
- The object is encrypted by the bucket's encryption setting. With one role, the bucket policy is the only other control on `plans/*`: it must not grant access beyond the CI role and the bucket owner.

External requirements (outside this repository; the bucket is not managed here):

1. Bucket `ranikun-dev-tfstate-<ACCOUNT_ID>` keeps its existing encryption, versioning, and public-access block.
2. Lifecycle for `plans/`: expire current and noncurrent objects after 7 days. Set it with `manage_plan_prefix_lifecycle = true` in this root, or by hand. **Enabling it through this root replaces the bucket's whole lifecycle configuration.** Read the existing rules first and merge them in before enabling. An expired plan makes the apply fail closed.
3. Bucket policy: no statement may grant access to `plans/*` beyond the CI role. Check it when you run the bootstrap.

## One-time bootstrap (Owner-approved local apply)

1. Confirm the account has the GitHub OIDC provider `token.actions.githubusercontent.com` and the state bucket `ranikun-dev-tfstate-<account-id>`.
2. Confirm the environment settings listed in "Required before the role is used".
3. Owner approves the one-time apply. Use an administrator session for the DEV account. Keep variable values in a private file outside the repository.
4. Initialize with the backend, then save and review the plan:

   ```bash
   cd environments/dev/github-terraform-apply
   terraform init -input=false -lockfile=readonly \
     -backend-config='bucket=ranikun-dev-tfstate-<ACCOUNT_ID>' \
     -backend-config='region=ap-northeast-2' \
     -backend-config='allowed_account_ids=["<ACCOUNT_ID>"]'
   terraform plan -input=false -var-file=/private/path/bootstrap.tfvars -out=/private/path/bootstrap.tfplan
   terraform show /private/path/bootstrap.tfplan   # review: 1 role, 1 policy attachment, the role's trust policy, no other changes
   ```

5. Apply the reviewed plan once: `terraform apply /private/path/bootstrap.tfplan`.
6. Set the repository variable from the output: `DEV_TERRAFORM_CI_ROLE_ARN` = `role_arn`. This is the only role variable. The workflows fail with `Missing repository variable DEV_TERRAFORM_CI_ROLE_ARN` until it is set.
7. Delete the private plan and tfvars files after use.

## Tests and checks (CI)

- `terraform fmt -check`, `terraform validate` and `terraform test` (`tests/trust.tftest.hcl`, mock provider, no AWS call) run in `terraform-validate.yml`.
- `tests/rendered/ci_trust.json` holds the trust document as Terraform renders it. `.github/scripts/test_bootstrap_policies.py` checks it: one allow, the STS audience, exactly the three environment subjects, no wildcard, no `ref` condition.
- Re-render after changing `main.tf`: `python3 .github/scripts/render_bootstrap_policies.py` (set `TERRAFORM` to a binary other than `terraform` if needed). CI runs it with `--check` and fails on any difference.

## Known limits

- **The CI role has AdministratorAccess for every job.** Before this decision, PR plans could not read secret values or write state. Now a job that is allowed to use `dev-plan-pr` (any branch that can run a workflow in this repository, and `workflow_dispatch` from any branch) holds the same rights as the apply role. The apply step's approval gate (`dev-infra-apply`) does not cover that path. Mitigation to set in GitHub: a required reviewer on `dev-plan-pr` (Owner decision; not set by this repository).
- Read-only PR plans are enforced by workflow code (`-lock=false`, no apply step), not by IAM. A change to a workflow file on a branch can remove that enforcement; the change then goes through review like any other.
- The apply role's destroy guard is in the workflow (`plan_destroy_gate.sh`), not in IAM.
- Apply `GetSecretValue` is not denied (Owner decision, 2026-12-03). The control is the `dev-infra-apply` approval gate.
- Before PROD: replace `AdministratorAccess` with a least-privilege policy per job, and split the role again (see the decision record's review conditions).
