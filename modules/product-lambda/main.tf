# Product Lambda (RPL-643). Shape: function + published versions + alias `live` + exec role + log group + dedicated HTTP API.
# API traffic goes through the alias (SnapStart-compatible). Every route is AWS_IAM; there is no $default route.
# Rollback: the release tool moves the alias to an older published version (alias_version only sets it at creation), or switch the caller back to ECS.
# Policies are jsonencode locals (plain values), so tests can inspect every statement without a provider call.

locals {
  on            = var.enabled ? 1 : 0
  route_set     = var.enabled ? var.route_keys : toset([])
  log_group     = "/aws/lambda/${var.name}"
  log_arn       = "arn:aws:logs:${var.aws_region}:${var.aws_account_id}:log-group:${local.log_group}"
  api_exec      = one(aws_apigatewayv2_api.this[*].execution_arn)
  secret_prefix = "ranikun/dev/${var.product}/"

  # Names the module owns. The product root may not set them, whether or not they are generated for this stack.
  reserved_env_names = [
    "APP_PROTECTED_VALUE_REFS",
    "SPRING_DATASOURCE_HIKARI_MAXIMUM_POOL_SIZE",
    "SPRING_DATASOURCE_HIKARI_MINIMUM_IDLE",
    "SPRING_DATASOURCE_HIKARI_IDLE_TIMEOUT",
    "AWS_USE_DUALSTACK_ENDPOINT",
  ]

  # Generated environment (values only from inputs; never secret values). Pool size is an input. Minimum idle 0 and
  # idle timeout 60 s ask Hikari to close unused connections; this is a setting, not a measured result. Lambda freezes
  # an idle environment, so the timeout runs only while it is thawed. Effect on Aurora auto-pause is UNKNOWN until measured.
  generated_env = merge(
    length(var.protected_value_refs) > 0 ? { APP_PROTECTED_VALUE_REFS = jsonencode(var.protected_value_refs) } : {},
    var.db_type == "postgresql" && var.db_pool_size != null ? {
      SPRING_DATASOURCE_HIKARI_MAXIMUM_POOL_SIZE = tostring(var.db_pool_size)
      SPRING_DATASOURCE_HIKARI_MINIMUM_IDLE      = "0"
      SPRING_DATASOURCE_HIKARI_IDLE_TIMEOUT      = "60000"
    } : {},
    # Dual-stack endpoints for every SDK call. Reserved above, so a product value can never replace it.
    var.ipv6_egress_enabled ? { AWS_USE_DUALSTACK_ENDPOINT = "true" } : {}
  )

  assume_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Sid       = "LambdaServiceOwnAccount"
      Effect    = "Allow"
      Principal = { Service = "lambda.amazonaws.com" }
      Action    = "sts:AssumeRole"
      Condition = { StringEquals = { "aws:SourceAccount" = var.aws_account_id } }
    }]
  })

  logs_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Sid      = "OwnLogGroupOnly"
      Effect   = "Allow"
      Action   = ["logs:CreateLogStream", "logs:PutLogEvents"]
      Resource = ["${local.log_arn}:*"]
    }]
  })

  # SSM parameters named by protected_value_refs (the exact ARNs, no #key). Read with GetParameters on those ARNs only.
  # Decrypt for the parameter's key (aws/ssm, account-specific, so key/* as in the platform precedent) only through SSM,
  # and only for the listed parameter ARNs via the encryption context. Empty when no SSM reference exists.
  ssm_param_arns = sort(distinct([for r in values(var.protected_value_refs) : r if strcontains(r, ":ssm:")]))
  ssm_read_statement = {
    Sid      = "ReadReferencedSsmParameters"
    Effect   = "Allow"
    Action   = ["ssm:GetParameters"]
    Resource = local.ssm_param_arns
  }
  ssm_decrypt_statement = {
    Sid      = "DecryptReferencedSsmParameterKey"
    Effect   = "Allow"
    Action   = ["kms:Decrypt"]
    Resource = ["arn:aws:kms:${var.aws_region}:${var.aws_account_id}:key/*"]
    Condition = {
      StringEquals = {
        "kms:ViaService"                      = "ssm.${var.aws_region}.amazonaws.com"
        "kms:EncryptionContext:PARAMETER_ARN" = local.ssm_param_arns
      }
    }
  }
  ssm_statements = [for s in [local.ssm_read_statement, local.ssm_decrypt_statement] : s if length(local.ssm_param_arns) > 0]

  # Read: GetSecretValue on the exact ARNs only. KMS: only when the secrets use a customer-managed key, Decrypt on
  # that exact key and only through Secrets Manager. The AWS-managed key needs no grant.
  secrets_policy = jsonencode({
    Version = "2012-10-17"
    Statement = concat(length(var.secret_arns) == 0 ? [] : [{
      Sid      = "ReadOwnProductSecretsOnly"
      Effect   = "Allow"
      Action   = ["secretsmanager:GetSecretValue"]
      Resource = sort(tolist(var.secret_arns))
      }], var.secret_kms_key_arn == null ? [] : [{
      Sid       = "DecryptSecretKeyViaSecretsManager"
      Effect    = "Allow"
      Action    = ["kms:Decrypt"]
      Resource  = var.secret_kms_key_arn
      Condition = { StringEquals = { "kms:ViaService" = "secretsmanager.${var.aws_region}.amazonaws.com" } }
    }], local.ssm_statements)
  })

  dynamodb_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Sid      = "ExactTablesOnly"
      Effect   = "Allow"
      Action   = ["dynamodb:GetItem", "dynamodb:PutItem", "dynamodb:UpdateItem", "dynamodb:Query"]
      Resource = sort(tolist(var.dynamodb_table_arns))
    }]
  })

  # Route ARN in the HTTP API format: <execution ARN>/<stage>/<METHOD><path>. Stage is $default.
  # Two ARNs per route (shape from the Lambda API Gateway doc: <api>/<stage>/<METHOD>/<path>; placeholder form for
  # {name} is NOT confirmed in docs, see docs/product-lambda.md section 4.1):
  #   source ARN (lambda permission): the route path as registered, {name} kept literally.
  #   policy ARN (Gateway invoke):    the request path that the caller sends, so every {name} slot is *.
  route_source_arn = local.on == 1 ? { for k in var.route_keys : k => "${local.api_exec}/$default/${split(" ", k)[0]}${split(" ", k)[1]}" } : {}
  route_policy_arn = local.on == 1 ? { for k in var.route_keys : k => "${local.api_exec}/$default/${split(" ", k)[0]}${join("/", [for s in split("/", split(" ", k)[1]) : can(regex("^\\{[A-Za-z_][A-Za-z0-9_]*\\}$", s)) ? "*" : s])}" } : {}

  gateway_invoke_policy = local.on == 1 ? jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Sid      = "InvokeProductRoutesOnly"
      Effect   = "Allow"
      Action   = ["execute-api:Invoke"]
      Resource = sort(values(local.route_policy_arn))
    }]
  }) : null
}

# ---- Logs (own group only, retention set here)
resource "aws_cloudwatch_log_group" "this" {
  count             = local.on
  name              = local.log_group
  retention_in_days = var.log_retention_days
  tags              = var.tags
}

# ---- Execution role: permissions boundary is the existing cap. Inline policies are per concern, exact resources only.
resource "aws_iam_role" "this" {
  count                = local.on
  name                 = "${var.name}-exec"
  assume_role_policy   = local.assume_policy
  permissions_boundary = var.permissions_boundary_arn
  tags                 = var.tags
}

resource "aws_iam_role_policy" "logs" {
  count  = local.on
  name   = "logs"
  role   = aws_iam_role.this[0].id
  policy = local.logs_policy
}

resource "aws_iam_role_policy" "secrets" {
  count  = local.on == 1 && (length(var.secret_arns) > 0 || length(local.ssm_param_arns) > 0) ? 1 : 0
  name   = "secrets"
  role   = aws_iam_role.this[0].id
  policy = local.secrets_policy

  lifecycle {
    precondition {
      # SSM references: same account and region as this stack, and only under this product's path.
      condition     = alltrue([for r in local.ssm_param_arns : split(":", r)[3] == var.aws_region && split(":", r)[4] == var.aws_account_id && startswith(split("parameter/", r)[1], local.secret_prefix)])
      error_message = "Every SSM protected value must be in this stack's account and region and under ranikun/dev/${var.product}/ (values not shown)."
    }
    precondition {
      # A secret of another product (other prefix) must never be readable by this role.
      condition     = alltrue([for a in var.secret_arns : startswith(split(":secret:", a)[1], local.secret_prefix)])
      error_message = "Every secret name must start with ${local.secret_prefix} (this product's prefix only)."
    }
    precondition {
      # The KMS key, when given, must be in this stack's region.
      condition     = var.secret_kms_key_arn == null || (split(":", coalesce(var.secret_kms_key_arn, "x:x:x:x:x:x"))[3] == var.aws_region && split(":", coalesce(var.secret_kms_key_arn, "x:x:x:x:x:x"))[4] == var.aws_account_id)
      error_message = "secret_kms_key_arn must be in this stack's region (${var.aws_region}) and account."
    }
    precondition {
      # ARN parts: arn:aws:secretsmanager:<region>:<account>:secret:<name>. Same account and region as this stack only.
      condition     = alltrue([for a in var.secret_arns : split(":", a)[3] == var.aws_region && split(":", a)[4] == var.aws_account_id])
      error_message = "Every secret ARN must be in this stack's region (${var.aws_region}) and account."
    }
  }
}

resource "aws_iam_role_policy" "dynamodb" {
  count  = local.on == 1 && length(var.dynamodb_table_arns) > 0 ? 1 : 0
  name   = "dynamodb"
  role   = aws_iam_role.this[0].id
  policy = local.dynamodb_policy

  lifecycle {
    precondition {
      # arn:aws:dynamodb:<region>:<account>:table/<name>
      condition     = alltrue([for a in var.dynamodb_table_arns : split(":", a)[3] == var.aws_region && split(":", a)[4] == var.aws_account_id])
      error_message = "Every DynamoDB table ARN must be in this stack's region (${var.aws_region}) and account."
    }
  }
}

# VPC ENI permissions only when Owner approved a managed policy (see docs/product-lambda.md).
resource "aws_iam_role_policy_attachment" "vpc" {
  count      = local.on == 1 && var.vpc_execution_policy_arn != null ? 1 : 0
  role       = aws_iam_role.this[0].name
  policy_arn = var.vpc_execution_policy_arn
}

# ---- Function
resource "aws_lambda_function" "this" {
  count         = local.on
  function_name = var.name
  role          = aws_iam_role.this[0].arn
  runtime       = var.runtime
  handler       = var.handler
  # Changing architectures may replace the function (provider behavior, not checked here). A replacement is created from
  # artifact_s3_key and artifact_source_code_hash, so the new ZIP must be uploaded before that apply.
  architectures = ["x86_64"]
  memory_size   = var.memory_mb
  timeout       = var.timeout_seconds
  # Abuse and fault-isolation cap. Also bounds DB connections (see precondition).
  reserved_concurrent_executions = var.reserved_concurrency
  publish                        = true

  s3_bucket        = var.artifact_s3_bucket
  s3_key           = var.artifact_s3_key
  source_code_hash = var.artifact_source_code_hash

  # On by default for Java (RPL-647). Off only with snap_start_disabled_reason: a snapshot can keep secrets loaded during init.
  # Off = no block at all. A block with apply_on "None" is reported as a change on every plan (RPL-641).
  dynamic "snap_start" {
    for_each = var.snap_start ? [1] : []
    content {
      apply_on = "PublishedVersions"
    }
  }

  environment {
    variables = merge(var.environment, local.generated_env)
  }

  dynamic "vpc_config" {
    for_each = length(var.vpc_subnet_ids) > 0 ? [1] : []
    content {
      subnet_ids         = sort(tolist(var.vpc_subnet_ids))
      security_group_ids = sort(tolist(var.vpc_security_group_ids))
      # null when off, so the default plan carries no new argument.
      ipv6_allowed_for_dual_stack = var.ipv6_egress_enabled ? true : null
    }
  }

  tags = var.tags

  # Secrets/SSM policy before the function: the first init reads secrets only when that grant exists.
  depends_on = [aws_cloudwatch_log_group.this, aws_iam_role_policy.logs, aws_iam_role_policy.secrets]

  lifecycle {
    # RPL-647: code belongs to the release tool after the first creation. The first apply uses artifact_s3_key and
    # artifact_source_code_hash; later plans ignore the code fields, so a plan never puts back an older zip.
    # Settings (environment, memory, SnapStart, ...) stay Terraform-owned. With publish = true a settings change
    # publishes a new version, but the live alias does not move: the release tool moves it. $LATEST keeps the code
    # the release tool uploaded last (not the code in the artifact_* inputs).
    ignore_changes = [s3_bucket, s3_key, s3_object_version, source_code_hash]

    precondition {
      # Every route sits under this product's Gateway-facing prefix (finance /finance/, carelog /api/v1/).
      condition     = alltrue([for k in var.route_keys : startswith(split(" ", k)[1], var.route_path_prefix)])
      error_message = "Every route must start with route_path_prefix (${var.route_path_prefix})."
    }
    precondition {
      # The internal API lives outside the public prefix and must never be registered on the public HTTP API.
      condition     = alltrue([for k in var.route_keys : !contains(split("/", trimprefix(split(" ", k)[1], var.route_path_prefix)), "internal")])
      error_message = "A route must not contain an internal path segment."
    }
    precondition {
      # Allowlist of non-secret names, set by the product root. Names only appear in the error; values never do.
      condition     = alltrue([for k in keys(var.environment) : contains(var.environment_allowed_keys, k)])
      error_message = "An environment name is not on environment_allowed_keys. Only the product root's non-secret list is accepted (values are not shown)."
    }
    precondition {
      condition     = var.secret_delivery_ready
      error_message = "Secret delivery is not ready. The handler has no resolved secret path yet: set secret_delivery_ready = true only after the Owner confirms how values reach the runtime."
    }
    precondition {
      # db_type none has no DB connection. A DB-shaped environment or protected name would mean an unchecked connection.
      condition     = var.db_type != "none" || (alltrue([for k in keys(var.environment) : !can(regex("datasource|hikari|jdbc|db|database|rds|postgres|sslmode|driver|url|host|port", lower(replace(replace(replace(k, ".", ""), "-", ""), "_", ""))))]) && alltrue([for k in keys(var.protected_value_refs) : !can(regex("datasource|hikari|jdbc|db|database|rds|postgres|sslmode|driver|url|host|port|password", lower(replace(replace(replace(k, ".", ""), "-", ""), "_", ""))))]))
      error_message = "db_type none must not carry DB-shaped environment or protected names (the connection-count check would be skipped). Names are not shown."
    }
    precondition {
      # Reserved names are rejected whether or not they would be generated for this stack.
      condition     = length(setintersection(keys(var.environment), local.reserved_env_names)) == 0
      error_message = "environment must not set module-owned names (protected-value refs, Hikari pool settings). Values are not shown."
    }
    precondition {
      # Protected values: every ARN named in the location map must be one of the exact secret_arns (read grant).
      condition     = alltrue([for r in values(var.protected_value_refs) : strcontains(r, ":ssm:") || contains(var.secret_arns, split("#", r)[0])])
      error_message = "Every Secrets Manager protected_value_refs ARN must appear exactly in secret_arns (SSM references are checked on the policy)."
    }
    precondition {
      # PostgreSQL: concurrent execution environments x pool size must fit the approved connection budget.
      condition     = var.db_type != "postgresql" || (var.db_pool_size != null && var.reserved_concurrency * coalesce(var.db_pool_size, 0) <= coalesce(var.db_connection_limit, 0))
      error_message = "db_type postgresql needs db_pool_size set and reserved_concurrency x db_pool_size <= db_connection_limit (Aurora budget)."
    }
    precondition {
      # PostgreSQL needs the VPC path to Aurora: subnets, security groups and the Owner-approved ENI policy.
      condition     = var.db_type != "postgresql" || (length(var.vpc_subnet_ids) > 0 && length(var.vpc_security_group_ids) > 0 && var.vpc_execution_policy_arn != null)
      error_message = "db_type postgresql needs vpc_subnet_ids, vpc_security_group_ids and vpc_execution_policy_arn (Aurora is private)."
    }
    precondition {
      condition     = var.db_type != "postgresql" || length(var.secret_arns) > 0
      error_message = "db_type postgresql needs a DB credential secret ARN in secret_arns."
    }
    precondition {
      condition     = var.db_type != "dynamodb" || length(var.dynamodb_table_arns) > 0
      error_message = "db_type dynamodb needs at least one exact table ARN in dynamodb_table_arns."
    }
    precondition {
      condition     = length(var.vpc_subnet_ids) == 0 || (var.vpc_execution_policy_arn != null && length(var.vpc_security_group_ids) > 0)
      error_message = "VPC needs vpc_execution_policy_arn (Owner-approved ENI policy) and at least one security group."
    }
    precondition {
      # IPv6 outbound only exists on a VPC function.
      condition     = !var.ipv6_egress_enabled || length(var.vpc_subnet_ids) > 0
      error_message = "ipv6_egress_enabled needs vpc_subnet_ids (IPv6 outbound applies only to VPC functions)."
    }
  }
}

resource "aws_lambda_alias" "live" {
  count            = local.on
  name             = "live"
  description      = "API traffic target. Moved by the release tool only (rollback: docs/dev-lambda-release.md). alias_version sets it at creation."
  function_name    = aws_lambda_function.this[0].function_name
  function_version = coalesce(var.alias_version, aws_lambda_function.this[0].version)

  # The release tool moves live between published versions. A plan must not move it back to alias_version or the newest version
  # (RPL-641, same rule as identity-lambda and document-hub). alias_version therefore applies only when the alias is created.
  lifecycle {
    ignore_changes = [function_version]
  }
}

# ---- Dedicated HTTP API (not the shared API). Payload 1.0 matches StreamLambdaHandler (API Gateway REST proxy events).
resource "aws_apigatewayv2_api" "this" {
  count         = local.on
  name          = "${var.name}-api"
  protocol_type = "HTTP"
  description   = "Product API for ${var.product} on Lambda (RPL-643). All routes require AWS_IAM."
  tags          = var.tags
}

resource "aws_apigatewayv2_stage" "default" {
  count       = local.on
  api_id      = aws_apigatewayv2_api.this[0].id
  name        = "$default"
  auto_deploy = true
  tags        = var.tags
}

resource "aws_apigatewayv2_integration" "this" {
  count                  = local.on
  api_id                 = aws_apigatewayv2_api.this[0].id
  integration_type       = "AWS_PROXY"
  integration_method     = "POST"
  integration_uri        = aws_lambda_alias.live[0].invoke_arn
  payload_format_version = "1.0"
  timeout_milliseconds   = 29000
}

resource "aws_apigatewayv2_route" "this" {
  for_each           = local.route_set
  api_id             = aws_apigatewayv2_api.this[0].id
  route_key          = each.value
  authorization_type = "AWS_IAM"
  target             = "integrations/${aws_apigatewayv2_integration.this[0].id}"
}

# One invoke grant per exact route, scoped to this API's execution ARN and the live alias.
resource "aws_lambda_permission" "api" {
  for_each      = local.route_set
  statement_id  = "AllowApiRoute-${substr(md5(each.value), 0, 16)}"
  action        = "lambda:InvokeFunction"
  function_name = aws_lambda_function.this[0].function_name
  qualifier     = aws_lambda_alias.live[0].name
  principal     = "apigateway.amazonaws.com"
  source_arn    = local.route_source_arn[each.value]
}
