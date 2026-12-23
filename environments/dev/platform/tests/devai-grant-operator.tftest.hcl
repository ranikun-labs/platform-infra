mock_provider "aws" {
  mock_data "aws_iam_policy_document" {
    defaults = { json = "{\"Version\":\"2012-10-17\",\"Statement\":[]}" }
  }
  mock_data "aws_caller_identity" {
    defaults = { account_id = "111122223333", arn = "arn:aws:sts::111122223333:assumed-role/test/test", id = "111122223333", user_id = "test" }
  }
}

variables {
  beta_permissions_boundary_arn      = "arn:aws:iam::111122223333:policy/dev-boundary/dev-platform-beta-lambda"
  core_task_permissions_boundary_arn = "arn:aws:iam::111122223333:policy/dev-boundary/dev-platform-core-task"
  aws_region                         = "ap-northeast-2"
  aws_account_id                     = "111122223333"
  name_prefix                        = "test-dev"
  vpc_id                             = "vpc-0123456789abcdef0"
  private_subnet_ids                 = ["subnet-0123456789abcdef0", "subnet-0123456789abcdef1"]
  public_subnet_ids                  = ["subnet-0123456789abcdef2", "subnet-0123456789abcdef3"]
  cluster_arn                        = "arn:aws:ecs:ap-northeast-2:111122223333:cluster/test-dev"
  namespace_id                       = "ns-0123456789abcdef0"
  namespace_name                     = "dev.internal"
  certificate_arn                    = "arn:aws:acm:ap-northeast-2:111122223333:certificate/11111111-1111-1111-1111-111111111111"
  alb_ingress_cidrs                  = ["192.0.2.0/24"]
  gateway_readiness_path             = "/actuator/health/readiness"
  gateway_runtime = {
    image                  = "111122223333.dkr.ecr.ap-northeast-2.amazonaws.com/gateway@sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
    ecr_repository_arn     = "arn:aws:ecr:ap-northeast-2:111122223333:repository/gateway"
    cpu                    = 256
    memory                 = 512
    environment            = {}
    secrets                = {}
    execution_secret_arns  = []
    execution_kms_key_arns = []
    health_check           = { command = ["CMD", "/test"], interval = 30, timeout = 5, retries = 3, start_period = 30 }
    log_retention_days     = 7
  }
  core_runtime = {
    image                  = "111122223333.dkr.ecr.ap-northeast-2.amazonaws.com/core@sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
    ecr_repository_arn     = "arn:aws:ecr:ap-northeast-2:111122223333:repository/core"
    cpu                    = 256
    memory                 = 512
    environment            = {}
    secrets                = {}
    execution_secret_arns  = []
    execution_kms_key_arns = []
    health_check           = { command = ["CMD", "/test"], interval = 30, timeout = 5, retries = 3, start_period = 30 }
    log_retention_days     = 7
  }
}

# RPL-537: DEVAI grant operator role. Plan only with the mock provider: no AWS calls, no apply.
run "off_by_default_creates_nothing" {
  command = plan

  assert {
    condition     = length(aws_iam_role.devai_grant_operator) == 0 && length(aws_iam_role_policy.devai_grant_operator) == 0 && length(aws_ssm_parameter.devai_grant) == 0 && length(data.aws_caller_identity.devai_grant) == 0
    error_message = "devai_grant_operator_enabled defaults to false: no role, policy, parameter or data source may be planned."
  }

  assert {
    condition     = output.devai_grant_operator_role_arn == null
    error_message = "The role ARN output must be null while off."
  }
}

run "on_creates_role_policy_and_eight_parameters" {
  command = plan

  variables {
    devai_grant_operator_enabled                  = true
    devai_grant_operator_trusted_principal_arns   = ["arn:aws:iam::111122223333:role/aws-reserved/sso.amazonaws.com/ap-northeast-2/AWSReservedSSO_TestAdmin_0123456789abcdef"]
    devai_grant_operator_permissions_boundary_arn = "arn:aws:iam::111122223333:policy/dev-boundary/dev-platform-devai-grant-operator"
    devai_grant_aurora_host                       = "dev-shared.cluster-example.ap-northeast-2.rds.amazonaws.com"
    devai_grant_aurora_database                   = "app"
    devai_grant_operator_identity_table_name      = "test-dev-identity"
    devai_grant_operator_email_hmac_secret_arn    = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:ranikun/dev/identity/devai-email-hmac-key-AbC123"
  }

  assert {
    condition     = aws_iam_role.devai_grant_operator[0].name == "dev-platform-devai-grant-operator" && aws_iam_role.devai_grant_operator[0].path == "/" && aws_iam_role.devai_grant_operator[0].max_session_duration == 3600
    error_message = "Role must be dev-platform-devai-grant-operator, path /, 3600s sessions."
  }

  assert {
    condition     = length(aws_iam_role.devai_grant_operator) == 1 && can(regex("(?m)^devai_grant_operator_enabled +=\\s*true$", file("dev-pinned.tfvars"))) && !can(regex("(?m)^[^#]*(arn:aws:|[0-9]{12})", file("dev-pinned.tfvars")))
    error_message = "The committed DEV input must keep the role on (dropping it plans deletions) and must hold no ARN or account ID."
  }

  assert {
    condition     = aws_iam_role.devai_grant_operator[0].permissions_boundary == "arn:aws:iam::111122223333:policy/dev-boundary/dev-platform-devai-grant-operator"
    error_message = "The role must carry the grant operator boundary."
  }

  assert {
    condition     = jsonencode(jsondecode(aws_iam_role.devai_grant_operator[0].assume_role_policy).Statement) == jsonencode([{ Action = "sts:AssumeRole", Effect = "Allow", Principal = { AWS = ["arn:aws:iam::111122223333:role/aws-reserved/sso.amazonaws.com/ap-northeast-2/AWSReservedSSO_TestAdmin_0123456789abcdef"] }, Sid = "OwnerSsoRoleAssume" }])
    error_message = "Trust must be sts:AssumeRole from exactly the one approved SSO role ARN."
  }

  # Allowed actions of all statements, sorted, duplicates kept: a new statement or action changes this list.
  assert {
    condition     = jsonencode(sort(flatten([for s in jsondecode(aws_iam_role_policy.devai_grant_operator[0].policy).Statement : s.Effect == "Allow" ? s.Action : []]))) == jsonencode(["dynamodb:ConditionCheckItem", "dynamodb:ConditionCheckItem", "dynamodb:ConditionCheckItem", "dynamodb:GetItem", "dynamodb:GetItem", "dynamodb:PutItem", "dynamodb:UpdateItem", "dynamodb:UpdateItem", "secretsmanager:GetSecretValue", "ssm:GetParameter"])
    error_message = "Allowed actions must be exactly the CLI set: SSM read, account-status Get/Update/ConditionCheck, identity Get/Put/Update/ConditionCheck and one secret read (no rds-db, no Query, Scan or DeleteItem)."
  }

  assert {
    condition = alltrue([for s in jsondecode(aws_iam_role_policy.devai_grant_operator[0].policy).Statement : s.Effect != "Allow" || (
      s.Sid == "GrantTargetParamRead" ? sort(s.Resource) == sort([for k in ["aws-account-id", "operator-role-arn", "region", "aurora-host", "aurora-database", "account-status-table", "handoff-table", "identity-table"] : "arn:aws:ssm:ap-northeast-2:111122223333:parameter/dev/platform/devai-grant/${k}"]) :
      s.Sid == "AccountStatusGetUpdate" ? s.Resource == ["arn:aws:dynamodb:ap-northeast-2:111122223333:table/dev-platform-account-status"] :
      s.Sid == "AccountStatusRevokeCheck" ? s.Action == ["dynamodb:ConditionCheckItem"] && s.Resource == ["arn:aws:dynamodb:ap-northeast-2:111122223333:table/dev-platform-account-status"] :
      s.Sid == "EmailIndexKeyRead" ? s.Resource == ["arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:ranikun/dev/identity/devai-email-hmac-key-AbC123"] :
      contains(["IdentityAuditWrite", "IdentityRevokePendingCheck", "IdentityProfileExistsCheck", "IdentityEmailIndexRead", "IdentityRevokePendingClose"], s.Sid) && s.Resource == ["arn:aws:dynamodb:ap-northeast-2:111122223333:table/test-dev-identity"]
    )])
    error_message = "Allow resources: the exact 8 SSM parameter ARNs, the account-status table only (no handoff table), the identity table only for the five identity statements, and the one email HMAC secret ARN."
  }

  assert {
    condition     = alltrue([for sid in ["DenyTargetParamWrite", "DenyIam", "DenyRoleChaining", "DenyProdNamedResources"] : anytrue([for s in jsondecode(aws_iam_role_policy.devai_grant_operator[0].policy).Statement : s.Sid == sid && s.Effect == "Deny"])])
    error_message = "The four explicit Deny statements must be present."
  }

  assert {
    condition = alltrue([for s in jsondecode(aws_iam_role_policy.devai_grant_operator[0].policy).Statement : s.Sid != "DenyTargetParamWrite" || (
      sort(s.Action) == sort(["ssm:PutParameter", "ssm:DeleteParameter", "ssm:DeleteParameters", "ssm:LabelParameterVersion", "ssm:UnlabelParameterVersion", "ssm:AddTagsToResource", "ssm:RemoveTagsFromResource"]) &&
      s.Resource == ["arn:aws:ssm:ap-northeast-2:111122223333:parameter/dev/platform/devai-grant/*"]
    )])
    error_message = "SSM write Deny must cover the seven write actions on the devai-grant path."
  }

  assert {
    condition     = alltrue([for s in jsondecode(aws_iam_role_policy.devai_grant_operator[0].policy).Statement : s.Sid != "DenyIam" || (s.Action == ["iam:*"] && s.Resource == ["*"])]) && alltrue([for s in jsondecode(aws_iam_role_policy.devai_grant_operator[0].policy).Statement : s.Sid != "DenyRoleChaining" || (s.Action == ["sts:AssumeRole"] && s.Resource == ["*"])])
    error_message = "iam:* and sts:AssumeRole must be denied on all resources."
  }

  assert {
    condition     = toset(keys(aws_ssm_parameter.devai_grant)) == toset(["aws-account-id", "operator-role-arn", "region", "aurora-host", "aurora-database", "account-status-table", "handoff-table", "identity-table"])
    error_message = "Exactly the seven JPA keys plus identity-table (RPL-446) must be planned."
  }

  assert {
    condition     = alltrue([for k, p in aws_ssm_parameter.devai_grant : p.name == "/dev/platform/devai-grant/${k}" && p.type == "String"])
    error_message = "Every parameter must be a String under /dev/platform/devai-grant/."
  }

  assert {
    condition     = aws_ssm_parameter.devai_grant["operator-role-arn"].value == "arn:aws:iam::111122223333:role/dev-platform-devai-grant-operator" && aws_ssm_parameter.devai_grant["region"].value == "ap-northeast-2" && aws_ssm_parameter.devai_grant["account-status-table"].value == "dev-platform-account-status" && aws_ssm_parameter.devai_grant["handoff-table"].value == "dev-platform-identity-handoff" && aws_ssm_parameter.devai_grant["aws-account-id"].value == "111122223333" && aws_ssm_parameter.devai_grant["aurora-database"].value == "app" && aws_ssm_parameter.devai_grant["identity-table"].value == "test-dev-identity"
    error_message = "Parameter values must follow the role ARN form, region, and table names from Terraform."
  }
}

# RPL-446: identity table name is required when on (fail closed), and must be a plain table name.
run "on_without_identity_table_fails_the_plan" {
  command = plan

  variables {
    devai_grant_operator_enabled                  = true
    devai_grant_operator_trusted_principal_arns   = ["arn:aws:iam::111122223333:role/aws-reserved/sso.amazonaws.com/ap-northeast-2/AWSReservedSSO_TestAdmin_0123456789abcdef"]
    devai_grant_operator_permissions_boundary_arn = "arn:aws:iam::111122223333:policy/dev-boundary/dev-platform-devai-grant-operator"
    devai_grant_aurora_host                       = "dev-shared.cluster-example.ap-northeast-2.rds.amazonaws.com"
    devai_grant_aurora_database                   = "app"
  }

  expect_failures = [aws_iam_role.devai_grant_operator]
}

run "identity_table_rejects_arn_form" {
  command = plan
  variables {
    devai_grant_operator_identity_table_name = "arn:aws:dynamodb:ap-northeast-2:111122223333:table/test-dev-identity"
  }
  expect_failures = [var.devai_grant_operator_identity_table_name]
}

# RPL-446: default OFF keeps the policy output free of identity parts, so the planned output is unchanged from before.
run "off_policy_output_has_no_identity_statement" {
  command = plan

  assert {
    condition     = length(regexall("IdentityGrantAuditAndPendingCheck|IdentityAuditWrite|IdentityRevokePendingCheck|IdentityProfileExistsCheck|identity-table|AccountStatusRevokeCheck|IdentityEmailIndexRead|IdentityRevokePendingClose|secretsmanager", jsonencode(output.devai_grant_operator_policy_json))) == 0
    error_message = "With no identity table name, the policy output and parameter set must match the pre-RPL-446 shape."
  }
}

# RPL-446: off with an identity name still creates nothing (the name alone is not an enable).
run "off_with_identity_name_creates_nothing" {
  command = plan

  variables {
    devai_grant_operator_identity_table_name = "test-dev-identity"
  }

  assert {
    condition     = length(aws_iam_role.devai_grant_operator) == 0 && length(aws_ssm_parameter.devai_grant) == 0 && length(aws_iam_role_policy.devai_grant_operator) == 0
    error_message = "devai_grant_operator_enabled=false must plan no role, policy or parameter even when the identity name is set."
  }
}

run "boundary_of_another_account_fails_the_plan" {
  command = plan

  variables {
    devai_grant_operator_permissions_boundary_arn = "arn:aws:iam::999988887777:policy/dev-boundary/dev-platform-devai-grant-operator"
    devai_grant_operator_enabled                  = true
    devai_grant_operator_trusted_principal_arns   = ["arn:aws:iam::111122223333:role/aws-reserved/sso.amazonaws.com/ap-northeast-2/AWSReservedSSO_TestAdmin_0123456789abcdef"]
    devai_grant_aurora_host                       = "dev-shared.cluster-example.ap-northeast-2.rds.amazonaws.com"
    devai_grant_aurora_database                   = "app"
    devai_grant_operator_identity_table_name      = "test-dev-identity"
    devai_grant_operator_email_hmac_secret_arn    = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:ranikun/dev/identity/devai-email-hmac-key-AbC123"
  }

  expect_failures = [aws_iam_role.devai_grant_operator]
}

# RPL-557: this is how DEV runs. Account-specific inputs are empty and the plan reads them from AWS.
run "empty_inputs_are_read_from_aws" {
  command = plan
  variables {
    devai_grant_operator_enabled             = true
    devai_grant_operator_identity_table_name = "test-dev-identity"
  }
  override_data {
    target = data.aws_iam_roles.devai_grant_admin_sso[0]
    values = { arns = ["arn:aws:iam::111122223333:role/aws-reserved/sso.amazonaws.com/ap-northeast-2/AWSReservedSSO_TestAdmin_0123456789abcdef"] }
  }
  override_data {
    target = data.aws_iam_policy.devai_grant_boundary[0]
    values = { arn = "arn:aws:iam::111122223333:policy/dev-boundary/dev-platform-devai-grant-operator" }
  }
  override_data {
    target = data.aws_secretsmanager_secret.devai_grant_email_hmac[0]
    values = { arn = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:ranikun/dev/identity/devai-email-hmac-key-AbC123" }
  }
  assert {
    condition     = length(aws_iam_role.devai_grant_operator) == 1 && length(aws_iam_role_policy.devai_grant_operator) == 1 && toset(keys(aws_ssm_parameter.devai_grant)) == toset(["aws-account-id", "operator-role-arn", "region", "account-status-table", "handoff-table", "identity-table"])
    error_message = "With the switch and the identity table name only, 8 resources must be planned: role, policy and 6 parameters (no Aurora pair)."
  }
  assert {
    condition     = jsondecode(aws_iam_role.devai_grant_operator[0].assume_role_policy).Statement[0].Principal.AWS == ["arn:aws:iam::111122223333:role/aws-reserved/sso.amazonaws.com/ap-northeast-2/AWSReservedSSO_TestAdmin_0123456789abcdef"] && aws_iam_role.devai_grant_operator[0].permissions_boundary == "arn:aws:iam::111122223333:policy/dev-boundary/dev-platform-devai-grant-operator"
    error_message = "Trust and boundary must be exactly the looked-up role and the operator boundary."
  }
  assert {
    condition     = [for s in jsondecode(aws_iam_role_policy.devai_grant_operator[0].policy).Statement : s.Resource if s.Sid == "EmailIndexKeyRead"] == [["arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:ranikun/dev/identity/devai-email-hmac-key-AbC123"]] && length(regexall("aurora", aws_iam_role_policy.devai_grant_operator[0].policy)) == 0
    error_message = "The secret read must name the looked-up secret, and no Aurora parameter may be readable."
  }
  assert {
    condition     = data.aws_iam_roles.devai_grant_admin_sso[0].path_prefix == "/aws-reserved/sso.amazonaws.com/" && can(regex(data.aws_iam_roles.devai_grant_admin_sso[0].name_regex, "AWSReservedSSO_TestAdmin_0123456789abcdef")) && !can(regex(data.aws_iam_roles.devai_grant_admin_sso[0].name_regex, "AWSReservedSSO_TestReadOnly_0123456789abcdef"))
    error_message = "The lookup must cover admin SSO roles only."
  }
}

run "lookup_without_an_admin_role_fails_the_plan" {
  command = plan
  variables {
    devai_grant_operator_enabled             = true
    devai_grant_operator_identity_table_name = "test-dev-identity"
  }
  override_data {
    target = data.aws_iam_roles.devai_grant_admin_sso[0]
    values = { arns = [] }
  }
  override_data {
    target = data.aws_iam_policy.devai_grant_boundary[0]
    values = { arn = "arn:aws:iam::111122223333:policy/dev-boundary/dev-platform-devai-grant-operator" }
  }
  override_data {
    target = data.aws_secretsmanager_secret.devai_grant_email_hmac[0]
    values = { arn = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:ranikun/dev/identity/devai-email-hmac-key-AbC123" }
  }
  expect_failures = [aws_iam_role.devai_grant_operator]
}

run "lookup_with_two_admin_roles_fails_the_plan" {
  command = plan
  variables {
    devai_grant_operator_enabled             = true
    devai_grant_operator_identity_table_name = "test-dev-identity"
  }
  override_data {
    target = data.aws_iam_roles.devai_grant_admin_sso[0]
    values = { arns = ["arn:aws:iam::111122223333:role/aws-reserved/sso.amazonaws.com/ap-northeast-2/AWSReservedSSO_TestAdmin_0123456789abcdef", "arn:aws:iam::111122223333:role/aws-reserved/sso.amazonaws.com/ap-northeast-2/AWSReservedSSO_OtherAdmin_0123456789abcdef"] }
  }
  override_data {
    target = data.aws_iam_policy.devai_grant_boundary[0]
    values = { arn = "arn:aws:iam::111122223333:policy/dev-boundary/dev-platform-devai-grant-operator" }
  }
  override_data {
    target = data.aws_secretsmanager_secret.devai_grant_email_hmac[0]
    values = { arn = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:ranikun/dev/identity/devai-email-hmac-key-AbC123" }
  }
  expect_failures = [aws_iam_role.devai_grant_operator]
}

run "lookup_of_another_account_fails_the_plan" {
  command = plan
  variables {
    devai_grant_operator_enabled             = true
    devai_grant_operator_identity_table_name = "test-dev-identity"
  }
  override_data {
    target = data.aws_iam_roles.devai_grant_admin_sso[0]
    values = { arns = ["arn:aws:iam::999988887777:role/aws-reserved/sso.amazonaws.com/ap-northeast-2/AWSReservedSSO_TestAdmin_0123456789abcdef"] }
  }
  override_data {
    target = data.aws_iam_policy.devai_grant_boundary[0]
    values = { arn = "arn:aws:iam::111122223333:policy/dev-boundary/dev-platform-devai-grant-operator" }
  }
  override_data {
    target = data.aws_secretsmanager_secret.devai_grant_email_hmac[0]
    values = { arn = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:ranikun/dev/identity/devai-email-hmac-key-AbC123" }
  }
  expect_failures = [aws_iam_role.devai_grant_operator]
}

run "lookup_of_a_non_sso_role_fails_the_plan" {
  command = plan
  variables {
    devai_grant_operator_enabled             = true
    devai_grant_operator_identity_table_name = "test-dev-identity"
  }
  override_data {
    target = data.aws_iam_roles.devai_grant_admin_sso[0]
    values = { arns = ["arn:aws:iam::111122223333:root"] }
  }
  override_data {
    target = data.aws_iam_policy.devai_grant_boundary[0]
    values = { arn = "arn:aws:iam::111122223333:policy/dev-boundary/dev-platform-devai-grant-operator" }
  }
  override_data {
    target = data.aws_secretsmanager_secret.devai_grant_email_hmac[0]
    values = { arn = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:ranikun/dev/identity/devai-email-hmac-key-AbC123" }
  }
  expect_failures = [aws_iam_role.devai_grant_operator]
}

run "aurora_host_without_database_fails_the_plan" {
  command = plan
  variables {
    devai_grant_operator_enabled             = true
    devai_grant_operator_identity_table_name = "test-dev-identity"
    devai_grant_aurora_host                  = "dev-shared.cluster-example.ap-northeast-2.rds.amazonaws.com"
  }
  override_data {
    target = data.aws_iam_roles.devai_grant_admin_sso[0]
    values = { arns = ["arn:aws:iam::111122223333:role/aws-reserved/sso.amazonaws.com/ap-northeast-2/AWSReservedSSO_TestAdmin_0123456789abcdef"] }
  }
  override_data {
    target = data.aws_iam_policy.devai_grant_boundary[0]
    values = { arn = "arn:aws:iam::111122223333:policy/dev-boundary/dev-platform-devai-grant-operator" }
  }
  override_data {
    target = data.aws_secretsmanager_secret.devai_grant_email_hmac[0]
    values = { arn = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:ranikun/dev/identity/devai-email-hmac-key-AbC123" }
  }
  expect_failures = [aws_iam_role.devai_grant_operator]
}

run "trusted_principal_rejects_wildcard" {
  command = plan
  variables {
    devai_grant_operator_trusted_principal_arns = ["arn:aws:iam::111122223333:role/aws-reserved/sso.amazonaws.com/*/AWSReservedSSO_TestAdmin_0123456789abcdef"]
  }
  expect_failures = [var.devai_grant_operator_trusted_principal_arns]
}

run "trusted_principal_rejects_account_root" {
  command = plan
  variables {
    devai_grant_operator_trusted_principal_arns = ["arn:aws:iam::111122223333:root"]
  }
  expect_failures = [var.devai_grant_operator_trusted_principal_arns]
}

run "trusted_principal_rejects_non_sso_role" {
  command = plan
  variables {
    devai_grant_operator_trusted_principal_arns = ["arn:aws:iam::111122223333:role/some-admin"]
  }
  expect_failures = [var.devai_grant_operator_trusted_principal_arns]
}

run "boundary_arn_must_be_the_grant_boundary" {
  command = plan
  variables {
    devai_grant_operator_permissions_boundary_arn = "arn:aws:iam::111122223333:policy/dev-boundary/dev-platform-lambda"
  }
  expect_failures = [var.devai_grant_operator_permissions_boundary_arn]
}

run "trusted_principal_rejects_cross_account_sso_role" {
  command = plan

  variables {
    devai_grant_operator_enabled                  = true
    devai_grant_operator_trusted_principal_arns   = ["arn:aws:iam::999988887777:role/aws-reserved/sso.amazonaws.com/ap-northeast-2/AWSReservedSSO_TestAdmin_0123456789abcdef"]
    devai_grant_operator_permissions_boundary_arn = "arn:aws:iam::111122223333:policy/dev-boundary/dev-platform-devai-grant-operator"
    devai_grant_aurora_host                       = "dev-shared.cluster-example.ap-northeast-2.rds.amazonaws.com"
    devai_grant_aurora_database                   = "app"
  }

  expect_failures = [aws_iam_role.devai_grant_operator]
}

# RPL-537 follow-up: what the role allows and refuses. The release-boundaries test evaluates its boundary with the same
# request list, so every request the CLI makes is allowed by both documents.
run "role_access_policy" {
  command = plan
  variables {
    devai_grant_operator_identity_table_name   = "test-dev-identity"
    devai_grant_operator_email_hmac_secret_arn = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:ranikun/dev/identity/devai-email-hmac-key-AbC123"
  }
}

run "role_access_matrix" {
  command = plan
  module {
    source = "../../../modules/test-iam-eval"
  }
  variables {
    policy_json = run.role_access_policy.devai_grant_operator_policy_json.policy
  }

  assert {
    condition     = length(output.wrongly_denied) == 0
    error_message = "The role must allow every CLI request. Denied: ${jsonencode(output.wrongly_denied)}"
  }
  assert {
    condition     = length(output.wrongly_allowed) == 0
    error_message = "The role must refuse everything else. Allowed: ${jsonencode(output.wrongly_allowed)}"
  }
}

# The helper refuses a condition it cannot evaluate, so a new condition cannot pass the matrix unnoticed.
run "access_helper_rejects_unsupported_condition" {
  command = plan
  module {
    source = "../../../modules/test-iam-eval"
  }
  variables {
    policy_json = jsonencode({ Version = "2012-10-17", Statement = [{
      Effect    = "Allow"
      Action    = ["dynamodb:PutItem"]
      Resource  = ["arn:aws:dynamodb:ap-northeast-2:111122223333:table/test-dev-identity"]
      Condition = { StringEquals = { "dynamodb:Attributes" = ["pk"] } }
    }] })
  }
  expect_failures = [var.policy_json]
}

# The email HMAC secret ARN is exact and in this DEV region and account, given or looked up.
run "looked_up_email_hmac_secret_of_another_name_fails_the_plan" {
  command = plan
  override_data {
    target = data.aws_secretsmanager_secret.devai_grant_email_hmac[0]
    values = { arn = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:ranikun/dev/identity/devai-signing-key-AbC123" }
  }
  variables {
    devai_grant_operator_enabled                  = true
    devai_grant_operator_trusted_principal_arns   = ["arn:aws:iam::111122223333:role/aws-reserved/sso.amazonaws.com/ap-northeast-2/AWSReservedSSO_TestAdmin_0123456789abcdef"]
    devai_grant_operator_permissions_boundary_arn = "arn:aws:iam::111122223333:policy/dev-boundary/dev-platform-devai-grant-operator"
    devai_grant_aurora_host                       = "dev-shared.cluster-example.ap-northeast-2.rds.amazonaws.com"
    devai_grant_aurora_database                   = "app"
    devai_grant_operator_identity_table_name      = "test-dev-identity"
  }
  expect_failures = [aws_iam_role.devai_grant_operator]
}

run "email_hmac_secret_rejects_other_region" {
  command = plan
  variables {
    devai_grant_operator_enabled                  = true
    devai_grant_operator_trusted_principal_arns   = ["arn:aws:iam::111122223333:role/aws-reserved/sso.amazonaws.com/ap-northeast-2/AWSReservedSSO_TestAdmin_0123456789abcdef"]
    devai_grant_operator_permissions_boundary_arn = "arn:aws:iam::111122223333:policy/dev-boundary/dev-platform-devai-grant-operator"
    devai_grant_aurora_host                       = "dev-shared.cluster-example.ap-northeast-2.rds.amazonaws.com"
    devai_grant_aurora_database                   = "app"
    devai_grant_operator_identity_table_name      = "test-dev-identity"
    devai_grant_operator_email_hmac_secret_arn    = "arn:aws:secretsmanager:us-east-1:111122223333:secret:ranikun/dev/identity/devai-email-hmac-key-AbC123"
  }
  expect_failures = [aws_iam_role.devai_grant_operator]
}

run "email_hmac_secret_rejects_wildcard" {
  command = plan
  variables {
    devai_grant_operator_email_hmac_secret_arn = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:ranikun/dev/identity/devai-email-hmac-key-*"
  }
  expect_failures = [var.devai_grant_operator_email_hmac_secret_arn]
}

run "email_hmac_secret_rejects_other_secret" {
  command = plan
  variables {
    devai_grant_operator_email_hmac_secret_arn = "arn:aws:secretsmanager:ap-northeast-2:111122223333:secret:ranikun/dev/identity/devai-signing-key-AbC123"
  }
  expect_failures = [var.devai_grant_operator_email_hmac_secret_arn]
}
