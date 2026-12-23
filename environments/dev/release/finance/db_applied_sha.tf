# Applied DB migration SHA for the DEV finance deploy gate (RPL-636). Same pattern as release/carelog/db_applied_sha.tf:
# Terraform creates one String parameter with a placeholder and never manages its value (ignore_changes). The value is
# seeded by an operator only after the migration is verified (see environments/dev/release/README.md). The placeholder
# is not a commit SHA, so a workflow that reads it fails closed. Never put a real SHA in this file.
#
# Off by default (db_applied_sha_ssm_enabled = false): with the switch off this root creates nothing here. No workflow
# reads this parameter yet, so enabling it changes no deploy until a caller passes db_applied_sha_ssm_parameter.
# Deployer grant: GetParameter only, on exactly this parameter. There is no PutParameter: the finance service has no write step.

locals {
  db_applied_sha_parameter_name = "/ranikun/dev/finance/db-applied-sha"
  # Mirrors environments/dev/release-boundaries/main.tf (deploy boundary for finance). Both must change together.
  db_applied_sha_parameter_arn = "arn:aws:ssm:${var.aws_region}:${var.aws_account_id}:parameter${local.db_applied_sha_parameter_name}"
}

resource "aws_ssm_parameter" "db_applied_sha" {
  count = var.db_applied_sha_ssm_enabled ? 1 : 0
  name  = local.db_applied_sha_parameter_name
  type  = "String"
  value = "PLACEHOLDER-SEED-REQUIRED"
  tags  = var.tags

  lifecycle {
    ignore_changes  = [value]
    prevent_destroy = true
  }
}

data "aws_iam_policy_document" "deployer_db_applied_sha" {
  count = var.db_applied_sha_ssm_enabled ? 1 : 0

  statement {
    actions   = ["ssm:GetParameter"]
    resources = [local.db_applied_sha_parameter_arn]
  }
}

resource "aws_iam_role_policy" "deployer_db_applied_sha" {
  count  = var.db_applied_sha_ssm_enabled ? 1 : 0
  role   = module.release["finance"].deployer_role_name
  policy = data.aws_iam_policy_document.deployer_db_applied_sha[0].json
}
