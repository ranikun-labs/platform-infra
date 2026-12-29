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

  # RPL-647 single list (config/dev-lambda-products.json): only dev_lambda_release products.
  release_catalog = { for k, p in jsondecode(file("${path.module}/../../../config/dev-lambda-products.json")).products : k => p if try(p.dev_lambda_release, false) }

  # Caller repository name per product (PR 172 lib.sh ALLOWED_REPO). Owner is ranikun-labs.
  # RPL-647 C안: every product calls the release workflow from the ONE shared environment `dev-lambda` of its repository.
  repo_name = { for k, p in local.release_catalog : k => split("/", p.repository)[1] }

  # Products whose release runs the public route check (lib.sh ROUTE_REQUIRED=yes). Each needs an API ID and integration IDs.
  route_products = [for k, p in local.release_catalog : k if p.public_host != null]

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
    # Block SSE-C (customer-provided keys). Written explicitly so the live value stays the stricter one
    # (the server returns this value after apply; without it the next plan shows a removal of the block).
    blocked_encryption_types = ["SSE-C"]
    # Server value is false. Written explicitly so the plan shows no difference.
    bucket_key_enabled = false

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
  products          = local.release_catalog
  aws_account_id    = var.aws_account_id
  aws_region        = var.aws_region
  bucket_name       = local.bucket_name
  api_id            = try(var.route_targets[each.key].api_id, "")
  integration_ids   = try(var.route_targets[each.key].integration_ids, [])
  ssm_parameter_arn = lookup(var.ssm_parameter_arns, each.key, null)
  # RPL-647: default off. Only document-hub may get the web-alias invoke; the boundary root must get the same value first.
  invoke_web_alias = each.key == "document-hub" && var.document_hub_invoke_web_alias
}

# ---- Release roles (one per product). Trust: every value is exact (StringEquals), no wildcard, no StringLike.
#
# Claim sources. The release is a reusable workflow (platform-infra dev-lambda-release.yml) called from the product repository on dev:
#   * sub, repository, repository_id, repository_owner_id, ref are the CALLER's values: the product repo, its immutable IDs,
#     and refs/heads/dev (the push that runs the caller). The sub form repo:<owner>@<id>/<repo>@<id>:environment:<name> is the one
#     this organization issues (see environments/dev/github-terraform-apply/main.tf).
#   * job_workflow_ref is the REUSABLE workflow's path and pinned commit (platform-infra), so a different workflow cannot assume the role.
#   * Support: AWS IAM condition-key reference (reference_policies_iam-condition-keys, GitHub tab) lists
#     token.actions.githubusercontent.com:job_workflow_ref, repository, repository_id, repository_owner_id, ref, environment. Read on 2026-12-28.
#     The live token values are NOT_RUN: confirm them with .github/scripts/oidc_claim_diagnostics.py (runbook 7절).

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
          "token.actions.githubusercontent.com:aud"                 = "sts.amazonaws.com"
          "token.actions.githubusercontent.com:sub"                 = "repo:ranikun-labs@${try(var.github_ids[each.key].owner_id, "")}/${local.repo_name[each.key]}@${try(var.github_ids[each.key].repo_id, "")}:environment:dev-lambda"
          "token.actions.githubusercontent.com:job_workflow_ref"    = lookup(var.job_workflow_ref_by_product, each.key, var.job_workflow_ref)
          "token.actions.githubusercontent.com:repository"          = "ranikun-labs/${local.repo_name[each.key]}"
          "token.actions.githubusercontent.com:repository_id"       = try(var.github_ids[each.key].repo_id, "")
          "token.actions.githubusercontent.com:repository_owner_id" = try(var.github_ids[each.key].owner_id, "")
          "token.actions.githubusercontent.com:ref"                 = "refs/heads/dev"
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
      condition     = contains(keys(var.github_ids), each.key) && try(var.github_ids[each.key].owner_id, "") != "" && try(var.github_ids[each.key].repo_id, "") != ""
      error_message = "github_ids needs this product's numeric owner_id and repo_id. Without them the subject cannot be pinned and the role is not enabled."
    }
    precondition {
      condition     = lookup(var.job_workflow_ref_by_product, each.key, var.job_workflow_ref) != null
      error_message = "job_workflow_ref (or this product's job_workflow_ref_by_product entry) is required to enable a release role. It is pinned to a 40-character commit SHA and left empty by default."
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
