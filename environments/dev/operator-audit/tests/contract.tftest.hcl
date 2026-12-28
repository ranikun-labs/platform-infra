# Plan only: prevent_destroy would block the cleanup of an applied run. Every value checked here is known at plan.
mock_provider "aws" {
  mock_data "aws_caller_identity" {
    defaults = { account_id = "111122223333" }
  }
  mock_data "aws_iam_role" {
    defaults = { arn = "arn:aws:iam::111122223333:role/example/ExampleLogReader" }
  }
  mock_data "aws_iam_roles" {
    defaults = { names = [], arns = [] }
  }
}

variables {
  aws_region     = "ap-northeast-2"
  aws_account_id = "111122223333"
}

run "default_creates_nothing" {
  command = plan
  assert {
    condition = sum([
      length(aws_s3_bucket.logs), length(aws_s3_bucket_public_access_block.logs), length(aws_s3_bucket_ownership_controls.logs),
      length(aws_s3_bucket_server_side_encryption_configuration.logs), length(aws_s3_bucket_versioning.logs),
      length(aws_s3_bucket_object_lock_configuration.logs), length(aws_s3_bucket_lifecycle_configuration.logs),
      length(aws_s3_bucket_policy.logs), length(aws_cloudtrail.access), length(aws_cloudtrail.permission),
      length(data.aws_caller_identity.current), length(data.aws_iam_role.log_reader), length(data.aws_iam_role.service),
    ]) == 0 && length(output.trail_names) == 0
    error_message = "With the switch off this root must create and look up nothing."
  }
}

run "reader_alone_creates_nothing" {
  command = plan
  variables {
    log_reader_role_name = "ExampleLogReader"
  }
  assert {
    condition     = length(aws_s3_bucket.logs) == 0 && length(aws_cloudtrail.access) == 0
    error_message = "A reader without the switch must not create anything."
  }
}

run "table_filter_leaves_out_only_the_services" {
  command = plan
  variables {
    operator_audit_enabled = true
    log_reader_role_name   = "ExampleLogReader"
  }

  assert {
    condition = (length(aws_cloudtrail.access[0].advanced_event_selector) == 2 && toset([
      for f in aws_cloudtrail.access[0].advanced_event_selector[0].field_selector : f.field
    ]) == toset(["eventCategory", "resources.type", "resources.ARN", "userIdentity.arn"]))
    error_message = "The table selector must filter on exactly these four fields (no readOnly or eventName: reads and writes both count)."
  }
  assert {
    condition = alltrue([for f in aws_cloudtrail.access[0].advanced_event_selector[0].field_selector : (
      f.field == "eventCategory" ? join(",", f.equals) == "Data" :
      f.field == "resources.type" ? join(",", f.equals) == "AWS::DynamoDB::Table" :
      f.field == "resources.ARN" ? join(",", f.starts_with) == "arn:aws:dynamodb:ap-northeast-2:111122223333:table/dev-platform-" :
      length(f.not_starts_with) == 3
    )])
    error_message = "The access trail must record data events of every dev-platform- table and leave out three callers."
  }
  assert {
    condition = alltrue([for caller in [
      "arn:aws:sts::111122223333:assumed-role/ranikun-platform-dev-identity-exec/ranikun-platform-dev-identity",
      "arn:aws:sts::111122223333:assumed-role/dev-platform-oauth-exec/dev-platform-oauth",
      "arn:aws:sts::111122223333:assumed-role/dev-platform-mcp-resource-exec/dev-platform-mcp-resource",
      ] : anytrue([for f in aws_cloudtrail.access[0].advanced_event_selector[0].field_selector :
        anytrue([for prefix in coalesce(f.not_starts_with, []) : startswith(caller, prefix)]) if f.field == "userIdentity.arn"
    ])])
    error_message = "Normal service calls must not be recorded: they would log user activity."
  }
  # Negative: people, CI, root and a role with a similar name must stay recorded.
  assert {
    condition = !anytrue([for caller in [
      "arn:aws:sts::111122223333:assumed-role/ExampleAdmin/person@example.com",
      "arn:aws:sts::111122223333:assumed-role/example-ci/run",
      "arn:aws:sts::111122223333:assumed-role/dev-platform-oauth-exec-copy/person@example.com",
      "arn:aws:sts::444455556666:assumed-role/dev-platform-oauth-exec/other-account",
      "arn:aws:iam::111122223333:root",
      ] : anytrue([for f in aws_cloudtrail.access[0].advanced_event_selector[0].field_selector :
        anytrue([for prefix in coalesce(f.not_starts_with, []) : startswith(caller, prefix)]) if f.field == "userIdentity.arn"
    ])])
    error_message = "Only the three service roles may be left out."
  }
}

run "direct_call_filter_and_trails" {
  command = plan
  variables {
    operator_audit_enabled = true
    log_reader_role_name   = "ExampleLogReader"
  }
  assert {
    condition = (length(aws_cloudtrail.access[0].advanced_event_selector[1].field_selector) == 4
      && alltrue([for f in aws_cloudtrail.access[0].advanced_event_selector[1].field_selector : (
        f.field == "eventCategory" ? join(",", f.equals) == "Data" :
        f.field == "resources.type" ? join(",", f.equals) == "AWS::Lambda::Function" :
        f.field == "resources.ARN" ? toset(f.starts_with) == toset([
          "arn:aws:lambda:ap-northeast-2:111122223333:function:ranikun-platform-dev-identity",
          "arn:aws:lambda:ap-northeast-2:111122223333:function:dev-platform-oauth",
          "arn:aws:lambda:ap-northeast-2:111122223333:function:dev-platform-mcp-resource",
        ]) :
        f.field == "userIdentity.arn" && toset(f.starts_with) == toset(["arn:aws:sts::111122223333:", "arn:aws:iam::111122223333:"])
    )]))
    error_message = "The function selector must record only callers with an ARN of this account."
  }
  assert {
    condition = (!aws_cloudtrail.access[0].is_multi_region_trail && aws_cloudtrail.permission[0].is_multi_region_trail
      && aws_cloudtrail.permission[0].include_global_service_events
      && aws_cloudtrail.access[0].enable_log_file_validation && aws_cloudtrail.permission[0].enable_log_file_validation
    && aws_cloudtrail.access[0].enable_logging && aws_cloudtrail.permission[0].enable_logging)
    error_message = "Both trails must record with file validation. The permission trail covers every region."
  }
  assert {
    condition = (length(aws_cloudtrail.permission[0].advanced_event_selector) == 1
      && [for f in aws_cloudtrail.permission[0].advanced_event_selector[0].field_selector : "${f.field}=${join(",", f.equals)}"] == ["eventCategory=Management"]
    )
    error_message = "The permission trail must record management events only, without a read/write filter."
  }
}

run "buckets_are_locked_for_one_day_and_private" {
  command = plan
  variables {
    operator_audit_enabled = true
    log_reader_role_name   = "ExampleLogReader"
  }
  assert {
    condition = (toset(keys(aws_s3_bucket.logs)) == toset(["access", "permission"])
      && aws_s3_bucket.logs["access"].bucket == "dev-devai-operator-access-111122223333"
      && aws_s3_bucket.logs["permission"].bucket == "dev-devai-permission-changes-111122223333"
    && alltrue([for b in aws_s3_bucket.logs : b.object_lock_enabled && !b.force_destroy && length(b.bucket) <= 63]))
    error_message = "Two buckets with Object Lock and without force_destroy."
  }
  assert {
    condition = alltrue([for c in aws_s3_bucket_object_lock_configuration.logs :
    c.rule[0].default_retention[0].mode == "GOVERNANCE" && c.rule[0].default_retention[0].days == 1])
    error_message = "The lock must stay at one day in governance mode. A longer lock needs its own approval."
  }
  assert {
    condition = alltrue([for key, days in { access = 400, permission = 1100 } : (
      aws_s3_bucket_lifecycle_configuration.logs[key].rule[0].expiration[0].days == days
      && aws_s3_bucket_lifecycle_configuration.logs[key].rule[0].noncurrent_version_expiration[0].noncurrent_days == 1
      && alltrue([for r in aws_s3_bucket_lifecycle_configuration.logs[key].rule : r.status == "Enabled"])
    )])
    error_message = "Files must expire after 400 days (access) and 1100 days (permission), including old versions."
  }
  assert {
    condition = (alltrue([for b in aws_s3_bucket_public_access_block.logs : b.block_public_acls && b.block_public_policy && b.ignore_public_acls && b.restrict_public_buckets])
      && alltrue([for v in aws_s3_bucket_versioning.logs : v.versioning_configuration[0].status == "Enabled"])
      && alltrue([for o in aws_s3_bucket_ownership_controls.logs : o.rule[0].object_ownership == "BucketOwnerEnforced"])
    && alltrue([for e in aws_s3_bucket_server_side_encryption_configuration.logs : one(one(e.rule).apply_server_side_encryption_by_default).sse_algorithm == "AES256"]))
    error_message = "Public access must be blocked, versioning on, ACLs off and files encrypted."
  }
}

run "bucket_policy_limits_writers_readers_and_deletes" {
  command = plan
  variables {
    operator_audit_enabled = true
    log_reader_role_name   = "ExampleLogReader"
  }
  assert {
    condition = alltrue([for key, trail in { access = "dev-devai-operator-access", permission = "dev-devai-permission-changes" } : (
      jsonencode({ for s in jsondecode(aws_s3_bucket_policy.logs[key].policy).Statement : s.Sid => s if s.Effect == "Allow" }) == jsonencode({
        CloudTrailAclCheck = {
          Sid       = "CloudTrailAclCheck", Effect = "Allow", Action = "s3:GetBucketAcl", Principal = { Service = "cloudtrail.amazonaws.com" }
          Resource  = "arn:aws:s3:::${trail}-111122223333"
          Condition = { StringEquals = { "aws:SourceArn" = "arn:aws:cloudtrail:ap-northeast-2:111122223333:trail/${trail}" } }
        }
        CloudTrailWrite = {
          Sid      = "CloudTrailWrite", Effect = "Allow", Action = "s3:PutObject", Principal = { Service = "cloudtrail.amazonaws.com" }
          Resource = "arn:aws:s3:::${trail}-111122223333/AWSLogs/111122223333/*"
          Condition = { StringEquals = {
            "aws:SourceArn" = "arn:aws:cloudtrail:ap-northeast-2:111122223333:trail/${trail}"
            "s3:x-amz-acl"  = "bucket-owner-full-control"
          } }
        }
      })
    )])
    error_message = "The only grants must be to CloudTrail, each bucket for its own trail."
  }
  assert {
    condition = alltrue([for key, p in aws_s3_bucket_policy.logs : (
      toset([for s in jsondecode(p.policy).Statement : s.Sid if s.Effect == "Deny" && s.Principal == "*"]) == toset([
        "DenyWritesExceptThisTrail", "DenyReadsExceptLogReader", "DenyDeleteAndLockBypass", "DenyInsecureTransport",
      ])
      && [for s in jsondecode(p.policy).Statement : s.Condition.StringNotEquals["aws:PrincipalArn"] if s.Sid == "DenyReadsExceptLogReader"] == ["arn:aws:iam::111122223333:role/example/ExampleLogReader"]
      && [for s in jsondecode(p.policy).Statement : endswith(s.Condition.StringNotEquals["aws:SourceArn"], key == "access" ? "trail/dev-devai-operator-access" : "trail/dev-devai-permission-changes") if s.Sid == "DenyWritesExceptThisTrail"] == [true]
      && [for s in jsondecode(p.policy).Statement : !can(s.Condition) && toset(s.Action) == toset(["s3:DeleteObject", "s3:DeleteObjectVersion", "s3:BypassGovernanceRetention", "s3:PutObjectRetention", "s3:PutObjectLegalHold"]) if s.Sid == "DenyDeleteAndLockBypass"] == [true]
    )])
    error_message = "Everyone but the trail must be denied writing, everyone but the reader reading, and everyone deleting, changing or bypassing the lock."
  }
}

run "recording_can_be_paused_without_removing_anything" {
  command = plan
  variables {
    operator_audit_enabled     = true
    log_reader_role_name       = "ExampleLogReader"
    access_logging_enabled     = false
    permission_logging_enabled = false
    record_direct_invocations  = false
  }
  assert {
    condition = (!aws_cloudtrail.access[0].enable_logging && !aws_cloudtrail.permission[0].enable_logging
    && length(aws_cloudtrail.access[0].advanced_event_selector) == 1 && length(aws_s3_bucket.logs) == 2)
    error_message = "Pausing must keep the trails and the buckets."
  }
}

run "rejects_missing_reader" {
  command = plan
  variables {
    operator_audit_enabled = true
  }
  expect_failures = [var.log_reader_role_name]
}

run "rejects_wildcard_reader" {
  command = plan
  variables {
    operator_audit_enabled = true
    log_reader_role_name   = "Example*"
  }
  expect_failures = [var.log_reader_role_name]
}

run "rejects_other_region" {
  command = plan
  variables {
    aws_region = "us-east-1"
  }
  expect_failures = [var.aws_region]
}

# RPL-633 document hub: off by default, so the three existing services keep their exact lists.
run "default_service_list_has_no_hub" {
  command = plan
  variables {
    operator_audit_enabled = true
    log_reader_role_name   = "ExampleLogReader"
  }
  assert {
    condition = toset(keys(data.aws_iam_role.service)) == toset([
      "ranikun-platform-dev-identity-exec", "dev-platform-oauth-exec", "dev-platform-mcp-resource-exec",
    ])
    error_message = "With the hub switch off the root must look up exactly the three service roles."
  }
  assert {
    condition = anytrue([for f in aws_cloudtrail.access[0].advanced_event_selector[1].field_selector :
      toset(f.starts_with) == toset([for n in ["ranikun-platform-dev-identity", "dev-platform-oauth", "dev-platform-mcp-resource"] :
      "arn:aws:lambda:ap-northeast-2:111122223333:function:${n}"]) if f.field == "resources.ARN"
    ])
    error_message = "With the hub switch off the direct-call selector must name exactly the three functions."
  }
}

# RPL-633 document hub: on, the hub function and its role are part of both selectors and the role lookup.
# If the hub were left out of the list, these assertions fail.
run "hub_switch_adds_function_and_role" {
  command = plan
  variables {
    operator_audit_enabled = true
    log_reader_role_name   = "ExampleLogReader"
    include_document_hub   = true
  }
  assert {
    condition = toset(keys(data.aws_iam_role.service)) == toset([
      "ranikun-platform-dev-identity-exec", "dev-platform-oauth-exec", "dev-platform-mcp-resource-exec", "dev-platform-document-hub-exec",
    ])
    error_message = "With the hub switch on the root must look up the hub execution role as well as the three service roles."
  }
  assert {
    condition = anytrue([for f in aws_cloudtrail.access[0].advanced_event_selector[0].field_selector :
      contains(coalesce(f.not_starts_with, []), "arn:aws:sts::111122223333:assumed-role/dev-platform-document-hub-exec/")
    if f.field == "userIdentity.arn"])
    error_message = "With the hub switch on the hub execution role must be left out of the table trail, like the other services."
  }
  assert {
    condition = anytrue([for f in aws_cloudtrail.access[0].advanced_event_selector[1].field_selector :
      contains(f.starts_with, "arn:aws:lambda:ap-northeast-2:111122223333:function:dev-platform-document-hub")
    if f.field == "resources.ARN"])
    error_message = "With the hub switch on the direct-call selector must name the hub function."
  }
}

# RPL-633 optional roles: a plural lookup. Role present while its input is off is refused. Role absent passes either way.
run "role_present_but_hub_off_is_refused" {
  command = plan
  variables {
    operator_audit_enabled = true
    log_reader_role_name   = "ExampleLogReader"
  }
  override_data {
    target = data.aws_iam_roles.document_hub[0]
    values = { names = ["dev-platform-document-hub-exec"], arns = ["arn:aws:iam::111122223333:role/dev-platform-document-hub-exec"] }
  }
  expect_failures = [data.aws_iam_roles.document_hub[0]]
}

run "role_absent_and_hub_off_passes" {
  command = plan
  variables {
    operator_audit_enabled = true
    log_reader_role_name   = "ExampleLogReader"
  }
  assert {
    condition     = length(data.aws_iam_roles.document_hub) == 1 && length(data.aws_iam_roles.withdrawal_check) == 1 && length(data.aws_iam_roles.document_hub[0].names) == 0
    error_message = "With the role absent and the input off the plan must pass and look the role up."
  }
}

run "role_present_and_hub_on_passes" {
  command = plan
  variables {
    operator_audit_enabled = true
    log_reader_role_name   = "ExampleLogReader"
    include_document_hub   = true
  }
  override_data {
    target = data.aws_iam_roles.document_hub[0]
    values = { names = ["dev-platform-document-hub-exec"], arns = ["arn:aws:iam::111122223333:role/dev-platform-document-hub-exec"] }
  }
}

run "withdrawal_role_present_but_input_off_is_refused" {
  command = plan
  variables {
    operator_audit_enabled = true
    log_reader_role_name   = "ExampleLogReader"
  }
  override_data {
    target = data.aws_iam_roles.withdrawal_check[0]
    values = { names = ["dev-platform-withdrawal-check-exec"], arns = ["arn:aws:iam::111122223333:role/dev-platform-withdrawal-check-exec"] }
  }
  expect_failures = [data.aws_iam_roles.withdrawal_check[0]]
}

# RPL-633 direct calls with an optional input on: the service roles' normal calls are left out, people are still recorded.
run "hub_on_leaves_out_service_callers_only" {
  command = plan
  variables {
    operator_audit_enabled = true
    log_reader_role_name   = "ExampleLogReader"
    include_document_hub   = true
  }
  assert {
    condition = alltrue([for caller in [
      "arn:aws:sts::111122223333:assumed-role/dev-platform-document-hub-exec/dev-platform-document-hub",
      "arn:aws:sts::111122223333:assumed-role/dev-platform-mcp-resource-exec/dev-platform-mcp-resource",
      "arn:aws:sts::111122223333:assumed-role/ranikun-platform-dev-identity-exec/ranikun-platform-dev-identity",
      "arn:aws:sts::111122223333:assumed-role/dev-platform-oauth-exec/dev-platform-oauth",
      ] : anytrue([for f in aws_cloudtrail.access[0].advanced_event_selector[1].field_selector :
        anytrue([for p in coalesce(f.not_starts_with, []) : startswith(caller, p)]) if f.field == "userIdentity.arn"
    ])])
    error_message = "With the hub on, the normal calls of the service roles (including the MCP role calling the hub) must be left out of the direct-call trail."
  }
  # The account prefixes must stay in starts_with with the switch on (a field may hold both operators).
  assert {
    condition = anytrue([for f in aws_cloudtrail.access[0].advanced_event_selector[1].field_selector :
      f.field == "userIdentity.arn" && toset(f.starts_with) == toset(["arn:aws:sts::111122223333:", "arn:aws:iam::111122223333:"])
    ])
    error_message = "With an optional input on, starts_with must stay at the two account prefixes."
  }
  assert {
    condition = !anytrue([for caller in [
      "arn:aws:sts::111122223333:assumed-role/ExampleAdmin/person@example.com",
      "arn:aws:sts::111122223333:assumed-role/example-ci/run",
      "arn:aws:sts::111122223333:assumed-role/dev-platform-document-hub-exec-copy/person@example.com",
      "arn:aws:iam::111122223333:root",
      ] : anytrue([for f in aws_cloudtrail.access[0].advanced_event_selector[1].field_selector :
        anytrue([for p in coalesce(f.not_starts_with, []) : startswith(caller, p)]) if f.field == "userIdentity.arn"
    ])])
    error_message = "With the hub on, people, CI, root and similarly named roles must still be recorded."
  }
}

run "hub_off_keeps_direct_call_filter_unchanged" {
  command = plan
  variables {
    operator_audit_enabled = true
    log_reader_role_name   = "ExampleLogReader"
  }
  assert {
    condition = anytrue([for f in aws_cloudtrail.access[0].advanced_event_selector[1].field_selector :
      f.field == "userIdentity.arn" && toset(f.starts_with) == toset(["arn:aws:sts::111122223333:", "arn:aws:iam::111122223333:"]) && f.not_starts_with == null
    ])
    error_message = "With the optional inputs off the direct-call user filter must stay as it was."
  }
}

# RPL-633: the withdrawal check's scheduled role is a normal caller with the switch on, so it is left out of the direct-call trail.
run "withdrawal_on_leaves_out_scheduler_only" {
  command = plan
  variables {
    operator_audit_enabled   = true
    log_reader_role_name     = "ExampleLogReader"
    include_withdrawal_check = true
  }
  assert {
    condition = anytrue([for f in aws_cloudtrail.access[0].advanced_event_selector[1].field_selector :
      f.field == "userIdentity.arn" && contains(coalesce(f.not_starts_with, []), "arn:aws:sts::111122223333:assumed-role/dev-platform-withdrawal-check-scheduler/")
    ])
    error_message = "With the withdrawal check on, its scheduled role must be left out of the direct-call trail."
  }
  assert {
    condition = anytrue([for f in aws_cloudtrail.access[0].advanced_event_selector[1].field_selector :
      f.field == "userIdentity.arn" && toset(f.starts_with) == toset(["arn:aws:sts::111122223333:", "arn:aws:iam::111122223333:"])
    ])
    error_message = "The account prefixes must stay in starts_with with the withdrawal input on."
  }
}
