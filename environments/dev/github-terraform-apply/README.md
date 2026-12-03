# DEV Terraform apply role (one-time administrator bootstrap)

Rule for the DEV tfvars secrets (`DEV_SHARED_TFVARS_JSON`, `DEV_PLATFORM_TFVARS_JSON`): configuration values only. Never put passwords, tokens, or keys in them. Keep secrets in their own secret store and reference them by name or ARN.

This root creates the GitHub OIDC role that the approved DEV apply job assumes. It is applied **once, by an administrator, by hand**. CI never plans or applies this root. Its state key (`dev/github-terraform-apply/terraform.tfstate`) is outside the apply role's S3 grant, so the role cannot change its own definition.

Do not apply it from this branch without the Owner's approval of the exact role permissions.

## What it creates

- IAM role `ranikun-dev-terraform-apply` (name configurable, must start with `ranikun-dev-`).
- Trust: only `repo:ranikun-labs/platform-infra:environment:dev-infra-apply` through the account's existing GitHub OIDC provider.
- Two inline policies: `dev-terraform-services` and `dev-terraform-iam`.

## One-time steps

1. Confirm the account has the GitHub OIDC provider `token.actions.githubusercontent.com` and the state bucket `ranikun-dev-tfstate-<account-id>` (versioning and encryption on, as for the other roots).
2. Confirm the Owner has supplied `iam_permissions_boundary_arns` (the boundary policy ARNs the DEV ECS roles must carry). The variable has no default; an empty list fails validation.
3. Use an administrator session for the DEV account. Keep the variable values in a private file outside the repository.
4. Initialize with the backend, then save and review the plan:

   ```bash
   cd environments/dev/github-terraform-apply
   terraform init -input=false -lockfile=readonly \
     -backend-config='bucket=ranikun-dev-tfstate-<ACCOUNT_ID>' \
     -backend-config='region=ap-northeast-2' \
     -backend-config='allowed_account_ids=["<ACCOUNT_ID>"]'
   terraform plan -input=false -var-file=/private/path/apply-role.tfvars -out=/private/path/apply-role.tfplan
   terraform show /private/path/apply-role.tfplan   # review: one role, two inline policies, no other changes
   ```

5. Apply the reviewed plan once: `terraform apply /private/path/apply-role.tfplan`.
6. Read the output `apply_role_arn`, then set the GitHub repository variable `DEV_TERRAFORM_APPLY_ROLE_ARN` to it.
7. Delete the private plan and tfvars files after use.

## Why some permissions stay broad

The apply role must create resources whose ARNs do not exist until creation. These grants are therefore limited by region (`ap-northeast-2`), not by name:

- EC2 networking mutations and `ec2:CreateTags` / `ec2:DeleteTags` (VPC, subnets, routes, NAT, EIP, security groups).
- Elastic Load Balancing mutations and Cloud Map mutations.
- Application Auto Scaling mutations.
- ECS task-definition registration (`RegisterTaskDefinition` has no name scope before the call).
- Route 53 hosted-zone writes, required by the Cloud Map private DNS namespace. Not limited by name.
- `iam:CreateServiceLinkedRole` for the listed AWS service names.

Names are limited where possible: Aurora, ElastiCache, SQS, CloudWatch alarms, log groups, IAM roles (`ranikun-dev-*`) and ECS services (`ranikun-dev-*`).

## What the role cannot do (enforced in IAM)

- Write the state bucket outside `dev/shared/*` and `dev/platform/*`, or change its bucket policy or settings.
- Create or change customer-managed policies, or change the `dev-boundary/*` boundary policies.
- Change its own role or the OIDC provider.
- Create an IAM role without the approved permissions boundary.

## Known limits (not enforced here)

- The plan gate (destroy and replace blocking) lives in the workflow, not in IAM. The role itself can delete resources in its granted services.
- Environment protection (required reviewer, deployment branch `main`) is what stops other workflows from using this role. Keep the `dev-infra-apply` environment restricted to `main`.
- `iam:UpdateAssumeRolePolicy` and `iam:PutRolePolicy` are allowed on `ranikun-dev-*` roles, so the role can change the trust of those roles. The boundary limits their effective permissions.
