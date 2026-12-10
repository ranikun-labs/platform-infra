# Applied DB migration SHA for the DEV carelog release gate (RPL-387 W1). One SSM parameter replaces the repository
# variable DB_APPLIED_SHA_CARELOG. Terraform creates the parameter with a placeholder and never manages its value
# (ignore_changes). An operator seeds the real SHA only after the migration is verified (Owner-gated, see
# environments/dev/release/README.md). The placeholder is not a commit SHA, so the release workflow fails closed until
# the seed runs. Never put a real SHA in this file.

locals {
  db_applied_sha_parameter_name = "/ranikun/dev/carelog/db-applied-sha"
  # Mirrors environments/dev/release-boundaries/main.tf (deploy boundary). Both must change together.
  db_applied_sha_parameter_arn = "arn:aws:ssm:${var.aws_region}:${var.aws_account_id}:parameter${local.db_applied_sha_parameter_name}"
}

resource "aws_ssm_parameter" "db_applied_sha" {
  name  = local.db_applied_sha_parameter_name
  type  = "String"
  value = "PLACEHOLDER-SEED-REQUIRED"
  tags  = var.tags

  lifecycle {
    ignore_changes = [value]
  }
}

# Deployer grant, scoped to exactly this parameter. The reusable workflow reads it (fail-closed) in the deploy job.
data "aws_iam_policy_document" "deployer_db_applied_sha" {
  statement {
    actions   = ["ssm:GetParameter", "ssm:PutParameter"]
    resources = [local.db_applied_sha_parameter_arn]
  }
}

resource "aws_iam_role_policy" "deployer_db_applied_sha" {
  role   = module.release["carelog"].deployer_role_name
  policy = data.aws_iam_policy_document.deployer_db_applied_sha.json
}
