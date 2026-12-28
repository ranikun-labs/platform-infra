# DEV Lambda release storage and release roles (RPL-647). Source: docs/dev-lambda-release.md (PR 172) sections 5.1, 5.2, 8.2, 12.3, 12.7.
# Changes no existing resource. Creates nothing while both switches are false.
#
# Each release role may do only what 5.1 lists, on its own product's functions, aliases and S3 prefix dev-lambda/<product>/.
# No delete action, no wildcard resource, no other product's function or prefix. Permissions that 12.6 says the public path
# check needs (apigateway:GET, lambda:GetFunctionUrlConfig, kms) are NOT here: the brief limits this root to 5.1.

locals {
  # Product key = the "product" input of the release workflow. The function, aliases and caller repository are fixed here
  # (PR 172 lib.sh allow-list, section 8.2 and 12.3). The aliases are the ones the release tool moves.
  products = {
    identity = {
      function   = "ranikun-platform-dev-identity"
      aliases    = ["live"]
      repository = "ranikun-labs/platform-services"
    }
    devai-oauth = {
      function   = "dev-platform-oauth"
      aliases    = ["live"]
      repository = "ranikun-labs/oh-my-ai"
    }
    devai-mcp = {
      function   = "dev-platform-mcp-resource"
      aliases    = ["live"]
      repository = "ranikun-labs/oh-my-ai"
    }
    document-hub = {
      function   = "dev-platform-document-hub"
      aliases    = ["web", "mcp"]
      repository = "ranikun-labs/platform-services"
    }
  }

  bucket_name   = "ranikun-dev-lambda-artifacts-${var.aws_account_id}"
  bucket_arn    = "arn:aws:s3:::${local.bucket_name}"
  oidc_provider = "arn:aws:iam::${var.aws_account_id}:oidc-provider/token.actions.githubusercontent.com"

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

# Versioning is required by 5.2: a failed release must be recoverable from an earlier object version.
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

# ---- Release roles (one per product). Trust: exact sub (environment), aud and job_workflow_ref. No wildcard in any value.

resource "aws_iam_role" "release" {
  for_each             = var.release_roles_enabled
  name                 = "dev-lambda-release-${each.key}"
  permissions_boundary = var.permissions_boundary_arn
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
          "token.actions.githubusercontent.com:sub"              = "repo:${local.products[each.key].repository}:environment:dev-lambda-${each.key}"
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
      condition     = var.permissions_boundary_arn != null
      error_message = "permissions_boundary_arn is required to enable a release role. The boundary is created by the administrator path, never here."
    }
  }
}

resource "aws_iam_role_policy" "release" {
  for_each = var.release_roles_enabled
  name     = "lambda-artifact-release"
  role     = aws_iam_role.release[each.key].id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        # Read the function state, including the aliases this product moves. The function alias ARNs are exact (no qualifier wildcard).
        Sid    = "LambdaReadState"
        Effect = "Allow"
        Action = ["lambda:GetFunction", "lambda:GetFunctionConfiguration"]
        Resource = concat(
          ["arn:aws:lambda:${var.aws_region}:${var.aws_account_id}:function:${local.products[each.key].function}"],
          [for a in local.products[each.key].aliases : "arn:aws:lambda:${var.aws_region}:${var.aws_account_id}:function:${local.products[each.key].function}:${a}"],
        )
      },
      {
        Sid      = "LambdaUpdateCodeAndPublish"
        Effect   = "Allow"
        Action   = ["lambda:UpdateFunctionCode", "lambda:PublishVersion"]
        Resource = ["arn:aws:lambda:${var.aws_region}:${var.aws_account_id}:function:${local.products[each.key].function}"]
      },
      {
        # Move only this product's aliases. Other aliases of the same function (for example identity document-hub) are not listed.
        Sid      = "LambdaMoveOwnAliases"
        Effect   = "Allow"
        Action   = ["lambda:GetAlias", "lambda:UpdateAlias"]
        Resource = [for a in local.products[each.key].aliases : "arn:aws:lambda:${var.aws_region}:${var.aws_account_id}:function:${local.products[each.key].function}:${a}"]
      },
      {
        Sid      = "ArtifactWriteOwnPrefix"
        Effect   = "Allow"
        Action   = ["s3:PutObject"]
        Resource = ["${local.bucket_arn}/dev-lambda/${each.key}/*"]
      },
      {
        Sid      = "ArtifactReadOwnPrefix"
        Effect   = "Allow"
        Action   = ["s3:GetObject", "s3:GetObjectVersion"]
        Resource = ["${local.bucket_arn}/dev-lambda/${each.key}/*"]
      },
      {
        # Lets a missing key return 404 instead of 403 on the first upload. Listing is limited to this prefix.
        Sid      = "ArtifactListOwnPrefix"
        Effect   = "Allow"
        Action   = ["s3:ListBucket"]
        Resource = [local.bucket_arn]
        Condition = {
          StringLike = { "s3:prefix" = ["dev-lambda/${each.key}/*"] }
        }
      },
    ]
  })
}
