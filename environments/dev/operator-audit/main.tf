# RPL-626: records which person opened DevAI user data and who changed permissions. Default off: plans nothing.
# Runbook: docs/runbooks/dev-operator-audit.md

locals {
  account_id = one(data.aws_caller_identity.current[*].account_id)

  # Same functions as environments/dev/devai-alarms. Each one runs as the role "<function>-exec".
  # Optional functions are added only by their own input. Each name matches the local name in its root, and its role is that name plus "-exec".
  service_functions = concat(
    ["ranikun-platform-dev-identity", "dev-platform-oauth", "dev-platform-mcp-resource"],
    var.include_document_hub ? ["dev-platform-document-hub"] : [],
    var.include_withdrawal_check ? ["dev-platform-withdrawal-check"] : [],
  )
  service_roles = [for name in local.service_functions : "${name}-exec"]

  # With an optional input on, the direct-call filter also leaves out the normal calls of the service roles (the MCP role
  # calling the hub, the hub calling Identity) and of the scheduled withdrawal check. The account prefixes stay in starts_with.
  # One field may hold starts_with and not_starts_with together. AWS documents (filtering-data-events) that StartsWith values
  # are OR'd, NotStartsWith values are AND'd, and the two groups are AND'd. Off, the filter is unchanged.
  scheduler_roles         = var.include_withdrawal_check ? ["dev-platform-withdrawal-check-scheduler"] : []
  direct_excluded_roles   = concat(local.service_roles, local.scheduler_roles)
  exclude_service_callers = var.include_document_hub || var.include_withdrawal_check

  # Constants, not variables: a longer lock cannot be taken back for files already stored, so changing it needs a
  # reviewed code change and its own approval.
  lock_mode = "GOVERNANCE"
  lock_days = 1

  # The trail ARN is built from the name because the bucket policy must exist before the trail.
  logs = { for key, log in {
    access     = { trail = "dev-devai-operator-access", retention_days = 400 }
    permission = { trail = "dev-devai-permission-changes", retention_days = 1100 }
    } : key => merge(log, {
      bucket    = "${log.trail}-${local.account_id}"
      trail_arn = "arn:aws:cloudtrail:${var.aws_region}:${local.account_id}:trail/${log.trail}"
  }) if var.operator_audit_enabled }
}

data "aws_caller_identity" "current" {
  count = var.operator_audit_enabled ? 1 : 0
}

# Lookup only: the plan stops if the reader does not exist, instead of locking everyone out of the logs.
data "aws_iam_role" "log_reader" {
  count = var.operator_audit_enabled ? 1 : 0
  name  = var.log_reader_role_name
}

# Optional roles: a plural lookup, so a missing role passes. If the role exists in DEV while its input is off, the plan fails.
data "aws_iam_roles" "document_hub" {
  count      = var.operator_audit_enabled ? 1 : 0
  name_regex = "^dev-platform-document-hub-exec$"

  lifecycle {
    postcondition {
      condition     = var.include_document_hub || length(self.names) == 0
      error_message = "The document hub execution role exists in DEV, so include_document_hub must be true. Set it before this plan."
    }
  }
}

data "aws_iam_roles" "withdrawal_check" {
  count      = var.operator_audit_enabled ? 1 : 0
  name_regex = "^dev-platform-withdrawal-check-exec$"

  lifecycle {
    postcondition {
      condition     = var.include_withdrawal_check || length(self.names) == 0
      error_message = "The withdrawal check execution role exists in DEV, so include_withdrawal_check must be true. Set it before this plan."
    }
  }
}

# Lookup only: the plan stops if a service role was renamed, instead of recording every user request.
data "aws_iam_role" "service" {
  for_each = var.operator_audit_enabled ? toset(local.service_roles) : toset([])
  name     = each.value
}

resource "aws_s3_bucket" "logs" {
  for_each            = local.logs
  bucket              = each.value.bucket
  object_lock_enabled = true
  force_destroy       = false

  lifecycle { prevent_destroy = true }
}

resource "aws_s3_bucket_public_access_block" "logs" {
  for_each                = local.logs
  bucket                  = aws_s3_bucket.logs[each.key].id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true

  lifecycle { prevent_destroy = true }
}

resource "aws_s3_bucket_ownership_controls" "logs" {
  for_each = local.logs
  bucket   = aws_s3_bucket.logs[each.key].id
  rule { object_ownership = "BucketOwnerEnforced" }
}

resource "aws_s3_bucket_server_side_encryption_configuration" "logs" {
  for_each = local.logs
  bucket   = aws_s3_bucket.logs[each.key].id
  rule {
    apply_server_side_encryption_by_default { sse_algorithm = "AES256" }
  }
}

resource "aws_s3_bucket_versioning" "logs" {
  for_each = local.logs
  bucket   = aws_s3_bucket.logs[each.key].id
  versioning_configuration { status = "Enabled" }

  lifecycle { prevent_destroy = true }
}

resource "aws_s3_bucket_object_lock_configuration" "logs" {
  for_each = local.logs
  bucket   = aws_s3_bucket.logs[each.key].id
  rule {
    default_retention {
      mode = local.lock_mode
      days = local.lock_days
    }
  }

  lifecycle { prevent_destroy = true }
  depends_on = [aws_s3_bucket_versioning.logs]
}

resource "aws_s3_bucket_lifecycle_configuration" "logs" {
  for_each = local.logs
  bucket   = aws_s3_bucket.logs[each.key].id

  # With versioning on, expiration only hides the file. The noncurrent rule removes the data a day later.
  rule {
    id     = "expire-logs"
    status = "Enabled"
    filter {}
    expiration { days = each.value.retention_days }
    noncurrent_version_expiration { noncurrent_days = 1 }
  }

  rule {
    id     = "remove-empty-delete-markers"
    status = "Enabled"
    filter {}
    expiration { expired_object_delete_marker = true }
  }

  depends_on = [aws_s3_bucket_versioning.logs]
}

# S3 lifecycle expiration is not affected by a bucket policy, so the Deny on deletes does not stop the retention rule.
resource "aws_s3_bucket_policy" "logs" {
  for_each = local.logs
  bucket   = aws_s3_bucket.logs[each.key].id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid       = "CloudTrailAclCheck"
        Effect    = "Allow"
        Principal = { Service = "cloudtrail.amazonaws.com" }
        Action    = "s3:GetBucketAcl"
        Resource  = "arn:aws:s3:::${each.value.bucket}"
        Condition = { StringEquals = { "aws:SourceArn" = each.value.trail_arn } }
      },
      {
        Sid       = "CloudTrailWrite"
        Effect    = "Allow"
        Principal = { Service = "cloudtrail.amazonaws.com" }
        Action    = "s3:PutObject"
        Resource  = "arn:aws:s3:::${each.value.bucket}/AWSLogs/${local.account_id}/*"
        Condition = { StringEquals = {
          "aws:SourceArn" = each.value.trail_arn
          "s3:x-amz-acl"  = "bucket-owner-full-control"
        } }
      },
      {
        # A request without aws:SourceArn (any person or role) also matches StringNotEquals.
        Sid       = "DenyWritesExceptThisTrail"
        Effect    = "Deny"
        Principal = "*"
        Action    = "s3:PutObject"
        Resource  = "arn:aws:s3:::${each.value.bucket}/*"
        Condition = { StringNotEquals = { "aws:SourceArn" = each.value.trail_arn } }
      },
      {
        Sid       = "DenyReadsExceptLogReader"
        Effect    = "Deny"
        Principal = "*"
        Action    = "s3:GetObject*"
        Resource  = "arn:aws:s3:::${each.value.bucket}/*"
        Condition = { StringNotEquals = { "aws:PrincipalArn" = data.aws_iam_role.log_reader[0].arn } }
      },
      {
        # The bucket default lock needs neither PutObjectRetention nor PutObjectLegalHold, so nobody may set them by hand.
        Sid       = "DenyDeleteAndLockBypass"
        Effect    = "Deny"
        Principal = "*"
        Action = [
          "s3:DeleteObject", "s3:DeleteObjectVersion", "s3:BypassGovernanceRetention",
          "s3:PutObjectRetention", "s3:PutObjectLegalHold",
        ]
        Resource = "arn:aws:s3:::${each.value.bucket}/*"
      },
      {
        Sid       = "DenyInsecureTransport"
        Effect    = "Deny"
        Principal = "*"
        Action    = "s3:*"
        Resource  = ["arn:aws:s3:::${each.value.bucket}", "arn:aws:s3:::${each.value.bucket}/*"]
        Condition = { Bool = { "aws:SecureTransport" = "false" } }
      },
    ]
  })

  lifecycle { prevent_destroy = true }
  depends_on = [aws_s3_bucket_public_access_block.logs]
}

# Who opened user data. Data events only.
resource "aws_cloudtrail" "access" {
  count                         = var.operator_audit_enabled ? 1 : 0
  name                          = local.logs["access"].trail
  s3_bucket_name                = aws_s3_bucket.logs["access"].id
  is_multi_region_trail         = false
  include_global_service_events = false
  enable_log_file_validation    = true
  enable_logging                = var.access_logging_enabled

  # Excludes the services instead of listing people, so a new role is recorded without a change here. The "/" after the
  # role name keeps a role with a longer name from being excluded too.
  advanced_event_selector {
    name = "DevAI tables, except the services"
    field_selector {
      field  = "eventCategory"
      equals = ["Data"]
    }
    field_selector {
      field  = "resources.type"
      equals = ["AWS::DynamoDB::Table"]
    }
    field_selector {
      field       = "resources.ARN"
      starts_with = ["arn:aws:dynamodb:${var.aws_region}:${local.account_id}:table/dev-platform-"]
    }
    field_selector {
      field           = "userIdentity.arn"
      not_starts_with = [for role in local.service_roles : "arn:aws:sts::${local.account_id}:assumed-role/${role}/"]
    }
  }

  # The other way round: only callers that have an ARN (people, CI, root). Calls from API Gateway are expected to have none.
  dynamic "advanced_event_selector" {
    for_each = var.record_direct_invocations ? [1] : []
    content {
      name = "Direct calls to the DevAI functions"
      field_selector {
        field  = "eventCategory"
        equals = ["Data"]
      }
      field_selector {
        field  = "resources.type"
        equals = ["AWS::Lambda::Function"]
      }
      field_selector {
        field       = "resources.ARN"
        starts_with = [for name in local.service_functions : "arn:aws:lambda:${var.aws_region}:${local.account_id}:function:${name}"]
      }
      field_selector {
        field           = "userIdentity.arn"
        starts_with     = ["arn:aws:sts::${local.account_id}:", "arn:aws:iam::${local.account_id}:"]
        not_starts_with = local.exclude_service_callers ? [for role in local.direct_excluded_roles : "arn:aws:sts::${local.account_id}:assumed-role/${role}/"] : null
      }
    }
  }

  lifecycle { prevent_destroy = true }
  # No file may arrive before the bucket is locked, encrypted and restricted.
  depends_on = [
    aws_s3_bucket_policy.logs, aws_s3_bucket_object_lock_configuration.logs, aws_s3_bucket_ownership_controls.logs,
    aws_s3_bucket_server_side_encryption_configuration.logs, aws_s3_bucket_lifecycle_configuration.logs,
  ]
}

# Who changed permissions, in every region: IAM and SSO events can be recorded outside Seoul. Management events only.
resource "aws_cloudtrail" "permission" {
  count                         = var.operator_audit_enabled ? 1 : 0
  name                          = local.logs["permission"].trail
  s3_bucket_name                = aws_s3_bucket.logs["permission"].id
  is_multi_region_trail         = true
  include_global_service_events = true
  enable_log_file_validation    = true
  enable_logging                = var.permission_logging_enabled

  advanced_event_selector {
    name = "Management events, read and write"
    field_selector {
      field  = "eventCategory"
      equals = ["Management"]
    }
  }

  lifecycle { prevent_destroy = true }
  depends_on = [
    aws_s3_bucket_policy.logs, aws_s3_bucket_object_lock_configuration.logs, aws_s3_bucket_ownership_controls.logs,
    aws_s3_bucket_server_side_encryption_configuration.logs, aws_s3_bucket_lifecycle_configuration.logs,
  ]
}
