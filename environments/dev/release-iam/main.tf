# DEV Lambda release storage and release roles (RPL-647). Source: docs/dev-lambda-release.md (PR 172, merged) sections 5, 8.2, 12.
# Creates nothing while both switches are false. Changes no existing resource.
#
# Each release role gets exactly the actions that scripts/dev-lambda-release/*.sh call for its product
# (module modules/dev-lambda-release-policy; tests/release_iam.tftest.hcl compares the two). The same module builds the
# permissions boundary in environments/dev/release-boundaries, and the role's boundary is fixed by name, not by variable.

locals {
  bucket_name   = "ranikun-dev-lambda-artifacts-${var.aws_account_id}"
  bucket_arn    = "arn:aws:s3:::${local.bucket_name}"
  oidc_provider = "arn:aws:iam::${var.aws_account_id}:oidc-provider/token.actions.githubusercontent.com"

  # Caller repository per product (PR 172 lib.sh ALLOWED_REPO). Environment name per product: dev-lambda-<product>.
  repository = {
    identity     = "ranikun-labs/platform-services"
    devai-oauth  = "ranikun-labs/oh-my-ai"
    devai-mcp    = "ranikun-labs/oh-my-ai"
    document-hub = "ranikun-labs/platform-services"
  }

  # Products whose release runs the public route check (lib.sh ROUTE_REQUIRED=yes). Each needs an API ID and integration IDs.
  route_products = ["identity", "devai-oauth", "devai-mcp"]

  tags = {
    Environment = "dev"
    ManagedBy   = "terraform"
    Service     = "dev-lambda-release"
  }
}

# ---- Artifact bucket (DEV_LAMBDA_ARTIFACT_BUCKET). AES256 (SSE-S3): no KMS grant needed. No lifecycle rule: Owner has not decided retention.

resource "aws_s3_bucket" "artifacts" {
  count         = var.artifact_bucket_enabled ? 1 : 0
  bucket        = local.bucket_name
  force_destroy = false
  tags          = local.tags

  lifecycle {
    prevent_destroy = true
  }
}

resource "aws_s3_bucket_public_access_block" "artifacts" {
  count                   = var.artifact_bucket_enabled ? 1 : 0
  bucket                  = aws_s3_bucket.artifacts[0].id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_ownership_controls" "artifacts" {
  count  = var.artifact_bucket_enabled ? 1 : 0
  bucket = aws_s3_bucket.artifacts[0].id
  rule {
    object_ownership = "BucketOwnerEnforced"
  }
}

resource "aws_s3_bucket_server_side_encryption_configuration" "artifacts" {
  count  = var.artifact_bucket_enabled ? 1 : 0
  bucket = aws_s3_bucket.artifacts[0].id
  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }
  }
}

# Versioning is required (release.sh stops without a VersionId): a failed release must be recoverable from an earlier version.
resource "aws_s3_bucket_versioning" "artifacts" {
  count  = var.artifact_bucket_enabled ? 1 : 0
  bucket = aws_s3_bucket.artifacts[0].id
  versioning_configuration {
    status = "Enabled"
  }

  lifecycle {
    prevent_destroy = true
  }
}

resource "aws_s3_bucket_policy" "artifacts" {
  count  = var.artifact_bucket_enabled ? 1 : 0
  bucket = aws_s3_bucket.artifacts[0].id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Sid       = "DenyInsecureTransport"
      Effect    = "Deny"
      Principal = "*"
      Action    = "s3:*"
      Resource  = [local.bucket_arn, "${local.bucket_arn}/*"]
      Condition = {
        Bool = { "aws:SecureTransport" = "false" }
      }
    }]
  })
  depends_on = [aws_s3_bucket_public_access_block.artifacts]
}

# ---- Release policy per product (same document as the boundary). Built by the shared module.

module "policy" {
  source   = "../../../modules/dev-lambda-release-policy"
  for_each = var.release_roles_enabled

  product           = each.key
  aws_account_id    = var.aws_account_id
  aws_region        = var.aws_region
  bucket_name       = local.bucket_name
  api_id            = try(var.route_targets[each.key].api_id, "")
  integration_ids   = try(var.route_targets[each.key].integration_ids, [])
  ssm_parameter_arn = lookup(var.ssm_parameter_arns, each.key, null)
}

# ---- Release roles (one per product). Trust: exact sub (environment), aud and job_workflow_ref. No wildcard in any value.

resource "aws_iam_role" "release" {
  for_each             = var.release_roles_enabled
  name                 = "dev-lambda-release-${each.key}"
  permissions_boundary = "arn:aws:iam::${var.aws_account_id}:policy/dev-boundary/dev-lambda-release-${each.key}"
  tags                 = local.tags

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Federated = local.oidc_provider }
      Action    = "sts:AssumeRoleWithWebIdentity"
      Condition = {
        StringEquals = {
          "token.actions.githubusercontent.com:aud"              = "sts.amazonaws.com"
          "token.actions.githubusercontent.com:sub"              = "repo:${local.repository[each.key]}:environment:dev-lambda-${each.key}"
          "token.actions.githubusercontent.com:job_workflow_ref" = var.job_workflow_ref
        }
      }
    }]
  })

  lifecycle {
    precondition {
      condition     = var.artifact_bucket_enabled
      error_message = "A release role needs the artifact bucket. Enable artifact_bucket_enabled first (storage before roles)."
    }
    precondition {
      condition     = var.job_workflow_ref != null
      error_message = "job_workflow_ref is required to enable a release role. It is pinned to a 40-character commit SHA and left empty by default."
    }
    precondition {
      condition     = !contains(local.route_products, each.key) || (try(var.route_targets[each.key].api_id, "") != "" && length(try(var.route_targets[each.key].integration_ids, [])) > 0)
      error_message = "This product runs the public route check: route_targets needs its API ID and at least one exact integration ID. Without them the role is not enabled."
    }
  }
}

resource "aws_iam_role_policy" "release" {
  for_each = var.release_roles_enabled
  name     = "lambda-artifact-release"
  role     = aws_iam_role.release[each.key].id
  policy   = module.policy[each.key].policy_json
}
