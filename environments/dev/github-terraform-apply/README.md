# DEV Terraform apply role (one-time administrator bootstrap)

Rule for the DEV tfvars secrets (`DEV_SHARED_TFVARS_JSON`, `DEV_PLATFORM_TFVARS_JSON`): configuration values only. Never put passwords, tokens, or keys in them. Keep secrets in their own secret store and reference them by name or ARN.

**Owner risk acceptance (2026-12-03): DEV apply role has `AdministratorAccess`. Each run is controlled by the `dev-infra-apply` environment (Owner approval). Return to a least-privilege role before PROD.**

This root creates the GitHub OIDC role that the approved DEV apply job assumes. It is applied **once, by an administrator, by hand**. CI never plans or applies this root. Its state key (`dev/github-terraform-apply/terraform.tfstate`) is separate from the DEV roots' keys.

Do not apply it from this branch without the Owner's approval.

## What it creates

- IAM role `ranikun-dev-terraform-apply` (name configurable, must start with `ranikun-dev-`).
- Trust: only `repo:ranikun-labs/platform-infra:environment:dev-infra-apply`, `aud = sts.amazonaws.com`, through the account's existing GitHub OIDC provider.
- Managed policy attachment: `arn:aws:iam::aws:policy/AdministratorAccess`.

## One-time steps

1. Confirm the account has the GitHub OIDC provider `token.actions.githubusercontent.com` and the state bucket `ranikun-dev-tfstate-<account-id>`.
2. Use an administrator session for the DEV account. Keep the variable values in a private file outside the repository.
3. Initialize with the backend, then save and review the plan:

   ```bash
   cd environments/dev/github-terraform-apply
   terraform init -input=false -lockfile=readonly \
     -backend-config='bucket=ranikun-dev-tfstate-<ACCOUNT_ID>' \
     -backend-config='region=ap-northeast-2' \
     -backend-config='allowed_account_ids=["<ACCOUNT_ID>"]'
   terraform plan -input=false -var-file=/private/path/apply-role.tfvars -out=/private/path/apply-role.tfplan
   terraform show /private/path/apply-role.tfplan   # review: one role, one policy attachment, no other changes
   ```

4. Apply the reviewed plan once: `terraform apply /private/path/apply-role.tfplan`.
5. Read the output `apply_role_arn`, then set the GitHub repository variable `DEV_TERRAFORM_APPLY_ROLE_ARN` to it.
6. Delete the private plan and tfvars files after use.

## Known limits

- The role can do anything in the DEV account. Each apply still needs approval in `dev-infra-apply` (required reviewer = Owner, deployment branch = `main`). Keep that environment restricted to `main`.
- The plan gate (blocking deletes and replaces) lives in the workflow, not in IAM.
- Before PROD: replace `AdministratorAccess` with a least-privilege policy and re-verify the DEV roots against it.
