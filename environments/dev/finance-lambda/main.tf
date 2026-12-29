# Finance Lambda root (RPL-643). Parallel to ECS finance (not replacing it). Off by default: enabled = false creates 0 resources.
# Separate state key from dev/finance. This root never touches the ECS service, shared, or the bootstrap roles.

# Non-secret environment names the Finance Lambda may set (fin-637-lambda docs/lambda-runtime.md and its profile sources).
# Passwords, JWT and API keys are NOT here: they arrive through secret_arns.
locals {
  environment_allowed_keys = [
    "FINANCE_DB_URL",
    "FINANCE_DB_USERNAME",
    "FINANCE_DB_APPLICATION_NAME",
    "FINANCE_SERVICE_NAME",
    "FINANCE_METRICS_ENVIRONMENT",
  ]
}

module "product" {
  source = "../../../modules/product-lambda"

  enabled                   = var.enabled
  environment_allowed_keys  = local.environment_allowed_keys
  product                   = "finance"
  name                      = "ranikun-finance-dev-lambda"
  aws_region                = var.aws_region
  aws_account_id            = var.aws_account_id
  runtime                   = "java21"
  handler                   = "labs.ranikun.finance.lambda.StreamLambdaHandler::handleRequest"
  artifact_s3_bucket        = var.artifact_s3_bucket
  artifact_s3_key           = var.artifact_s3_key
  artifact_source_code_hash = var.artifact_source_code_hash
  snap_start                = var.snap_start
  alias_version             = var.alias_version
  environment               = var.environment
  permissions_boundary_arn  = var.permissions_boundary_arn
  reserved_concurrency      = var.reserved_concurrency
  db_type                   = var.db_type
  db_connection_limit       = var.db_connection_limit
  db_pool_size              = var.db_pool_size
  protected_value_refs      = var.protected_value_refs
  secret_kms_key_arn        = var.secret_kms_key_arn
  secret_arns               = var.secret_arns
  secret_delivery_ready     = var.secret_delivery_ready
  route_path_prefix         = "/finance/"
  route_keys                = var.route_keys
  gateway_role_arn          = var.gateway_role_arn
  vpc_subnet_ids            = var.vpc_subnet_ids
  vpc_security_group_ids    = var.vpc_security_group_ids
  vpc_execution_policy_arn  = var.vpc_execution_policy_arn
  ipv6_egress_enabled       = var.ipv6_egress_enabled
  log_retention_days        = var.log_retention_days
  tags                      = var.tags

  snap_start_disabled_reason = var.snap_start_disabled_reason
}

# PostgreSQL needs the verify-full URL. Counted only when enabled, so default-off still creates 0 resources.
resource "terraform_data" "db_url_contract" {
  count = var.enabled && var.db_type == "postgresql" ? 1 : 0

  lifecycle {
    precondition {
      condition     = contains(keys(var.environment), "FINANCE_DB_URL")
      error_message = "db_type postgresql needs FINANCE_DB_URL in environment (verify-full contract). The value is not shown."
    }
  }
}
