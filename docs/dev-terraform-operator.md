# Local DEV Terraform operator interface

This candidate does not create or authorize its S3 backend or IAM roles. AWS execution and runtime provisioning are not approved by this document. Before use, separately approve the DEV account, role, backend, resource changes and cost; verify the S3 bucket's ownership, encryption, locking permissions and isolation, and IAM boundaries for each root. A successful identity check does not prove those boundaries. Never use production credentials or a production backend.

Install Terraform 1.10.5 and AWS CLI, and activate the separately authorized assumed role. Supply its **role name** (not a session name), the 12-digit DEV account ID, and the existing DEV state bucket and its region. The active STS identity must match the account and role exactly. Backend keys are fixed in the selected root, with encryption and native S3 locking enabled. The script operates on one of `shared`, `platform`, `carelog`, `finance`, or `identity-lambda` at a time; it does not assume a role or bootstrap the backend. Every `plan` runs the deletion gate that CI also uses (`.github/scripts/plan_destroy_gate.sh`, block policy): a plan that deletes or replaces any resource is removed and no context is written. This local path checks only deletion and replacement, the same as CI; it does not run the NAT-free shape check. The only deletion exception is an exact-address allowance: `--allow-delete-address EXACT_ADDRESS` (repeatable) on `plan`. It passes only a planned resource whose action is exactly `delete` at that address. Wildcards, prefixes, replaces, and any other delete or replace still block the whole plan. An address that is not a planned delete-only change fails the plan. The accepted addresses are written after the six base lines in the `.dev-context` file, and `apply` re-runs the gate on the reviewed bytes with that list. `--approval-ref APPROVAL_REF` (Jira key or decision ID) is required with every `--allow-delete-address` and is rejected without one. There is no global allow-all path. Any unlisted delete or replace blocks the plan. Each `plan` and `apply` appends one JSON line (UTC time, root, addresses, approval reference, plan SHA-256, result) to an append-only local log. The default is `${XDG_STATE_HOME:-$HOME/.local/state}/dev-terraform/audit.jsonl`. Override it with `DEV_TERRAFORM_AUDIT_LOG`, which must be outside the repository. The log never records the account ID or role. Failures before Terraform runs (bad arguments, identity check) are not logged. CI does not use this option. This document does not grant approval.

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
