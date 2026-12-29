# MCP public entry point: mcp.devai.<domain> (RPL-521). Off by default: the master switch
# devai_mcp_domains_enabled = false creates nothing. This file is additive: no existing resource is changed
# (its own certificate, its own HTTP API; devai-api-domains.tf, the Wake API and the ECS/Finance/Carelog resources are untouched).
#
# Shape: one NEW regional HTTP API with one custom domain, one ANY /mcp route, one AWS_PROXY integration onto the MCP
# Lambda (devai_mcp_function_arn, must equal the approved name below). The default execute-api endpoint is disabled.
#
# Why ANY /mcp and not an exact POST: a GET or DELETE reaches the app, which answers 405 itself, instead of an API Gateway 404.
# Why a separate certificate: adding this name as a SAN to aws_acm_certificate.devai_api would replace that certificate
# (create_before_destroy) and put the api and oauth hosts on a PENDING certificate while it validates.
#
# Two-step enablement (same pattern as devai-api-domains.tf; ACM DNS validation sits between the steps):
#   1. enabled = true, devai_mcp_certificate_issued = false: certificate, API, stage, route, integration and permission.
#      Read devai_mcp_domain_validation_records and register them in Cloudflare (Owner Gate, not in this repo).
#   2. After the certificate is ISSUED: devai_mcp_certificate_issued = true adds the domain name and the API mapping.
#      Then register devai_mcp_domain_target as a CNAME (Owner Gate, grey cloud / DNS only).
# Terraform never creates the DNS validation record and has no aws_acm_certificate_validation (it would hang on DNS).

variable "devai_mcp_domains_enabled" {
  description = "MCP public entry point (mcp.devai). Default false creates nothing. Enabling needs the Owner Gate (README 'MCP domain')."
  type        = bool
  default     = false
}

variable "devai_mcp_domain_name" {
  description = "Custom domain for the MCP Lambda (Claude connects to https://<this>/mcp). Must differ from the DevAI api and oauth hosts."
  type        = string
  default     = "mcp.devai.ranikunlabs.com"
  validation {
    condition     = can(regex("^[a-z0-9]([a-z0-9-]*[a-z0-9])?(\\.[a-z0-9]([a-z0-9-]*[a-z0-9])?)+$", var.devai_mcp_domain_name))
    error_message = "devai_mcp_domain_name must be a lowercase hostname without scheme or path."
  }
}

variable "devai_mcp_certificate_issued" {
  description = "Set true only after the ACM certificate for devai_mcp_domain_name is ISSUED (DNS validation registered in Cloudflare). Adds the custom domain name and API mapping, which fail on a pending certificate."
  type        = bool
  default     = false
}

variable "devai_mcp_route_enabled" {
  description = "Switch for the MCP route (RPL-521). true builds the approved <env>-platform-mcp-resource ARN from aws_region and aws_account_id (no account ID in the repo) and creates the MCP integration, route and permission. Needs devai_mcp_domains_enabled. Default false: no MCP route."
  type        = bool
  default     = false
}

variable "devai_mcp_function_arn" {
  description = "Optional explicit MCP function ARN (DEV name <env>-platform-mcp-resource, the U-10 mcp_resource role). Empty means: use the approved ARN built from aws_region and aws_account_id when devai_mcp_route_enabled is true. When set, it must match the approved name exactly (checked by precondition)."
  type        = string
  default     = ""
  validation {
    condition     = var.devai_mcp_function_arn == "" || can(regex("^arn:aws:lambda:[a-z0-9-]+:[0-9]{12}:function:[A-Za-z0-9-_]+$", var.devai_mcp_function_arn))
    error_message = "devai_mcp_function_arn must be empty or an unqualified Lambda function ARN."
  }
}

locals {
  devai_mcp_on         = var.devai_mcp_domains_enabled ? 1 : 0
  devai_mcp_route_on   = var.devai_mcp_domains_enabled && (var.devai_mcp_route_enabled || var.devai_mcp_function_arn != "") ? 1 : 0
  devai_mcp_domains_on = var.devai_mcp_domains_enabled && var.devai_mcp_certificate_issued ? 1 : 0
  devai_mcp_lambda_uri = "arn:aws:apigateway:${var.aws_region}:lambda:path/2015-03-31/functions/%s/invocations"
  # Approved name, same rule as devai_oauth_allowed_arn: the U-10 mcp_resource function of this environment.
  devai_mcp_allowed_arn = "arn:aws:lambda:${var.aws_region}:${var.aws_account_id}:function:${local.u10_lambda_functions.mcp_resource}"
  # An explicit input wins; the precondition below still requires it to equal the approved ARN.
  devai_mcp_fn_arn = var.devai_mcp_function_arn != "" ? var.devai_mcp_function_arn : local.devai_mcp_allowed_arn
}

# Certificate: its own certificate for the MCP host only (no SAN). Validation records are an output only.
resource "aws_acm_certificate" "devai_mcp" {
  count             = local.devai_mcp_on
  domain_name       = var.devai_mcp_domain_name
  validation_method = "DNS"

  lifecycle {
    create_before_destroy = true
    precondition {
      condition     = var.devai_mcp_domain_name != var.devai_api_domain_name && var.devai_mcp_domain_name != var.devai_oauth_domain_name
      error_message = "devai_mcp_domain_name must differ from devai_api_domain_name and devai_oauth_domain_name."
    }
  }
}

# New HTTP API, separate from the Wake API and from the DevAI api/oauth APIs. The default execute-api endpoint is disabled.
resource "aws_apigatewayv2_api" "devai_mcp" {
  count                        = local.devai_mcp_on
  name                         = "${var.name_prefix}-devai-mcp-domains"
  protocol_type                = "HTTP"
  description                  = "DevAI MCP entry point (mcp host only). RPL-521."
  disable_execute_api_endpoint = true
  # No cors_configuration: the MCP server answers its own responses; API-wide CORS would change the request contract.
}

# Route-level throttling on the default stage (same limits as the DevAI API, shared variables).
resource "aws_apigatewayv2_stage" "devai_mcp_default" {
  count       = local.devai_mcp_on
  api_id      = aws_apigatewayv2_api.devai_mcp[0].id
  name        = "$default"
  auto_deploy = true

  default_route_settings {
    throttling_burst_limit = var.devai_throttle_burst_limit
    throttling_rate_limit  = var.devai_throttle_rate_limit
  }

  # RPL-450: off by default (no block). The field set is fixed in devai-mcp-access-log.tf.
  dynamic "access_log_settings" {
    for_each = local.devai_mcp_access_on == 1 ? [1] : []
    content {
      destination_arn = aws_cloudwatch_log_group.devai_mcp_access[0].arn
      format          = local.devai_mcp_access_format
    }
  }
}

resource "aws_apigatewayv2_integration" "devai_mcp" {
  count            = local.devai_mcp_route_on
  api_id           = aws_apigatewayv2_api.devai_mcp[0].id
  integration_type = "AWS_PROXY"
  # RPL-647: $LATEST by default; alias live when devai_mcp_live_route_enabled (devai-live-alias.tf).
  integration_uri        = format(local.devai_mcp_lambda_uri, local.devai_mcp_target_arn)
  payload_format_version = "2.0"
  timeout_milliseconds   = 29000
  # The :live permission exists before the URI moves; the old permission is removed only after the URI moved (destroy order).
  depends_on = [aws_lambda_permission.devai_mcp, aws_lambda_permission.devai_mcp_live, aws_lambda_permission.devai_mcp_verify, aws_lambda_permission.devai_mcp_verify_live]

  lifecycle {
    precondition {
      condition     = local.devai_mcp_fn_arn == local.devai_mcp_allowed_arn
      error_message = "devai_mcp_function_arn must exactly match the approved MCP function (<env>-platform-mcp-resource). Other functions are refused."
    }
  }
}

resource "aws_apigatewayv2_route" "devai_mcp" {
  count     = local.devai_mcp_route_on
  api_id    = aws_apigatewayv2_api.devai_mcp[0].id
  route_key = "ANY /mcp"
  target    = "integrations/${aws_apigatewayv2_integration.devai_mcp[0].id}"
}

# Scoped to this API, any stage, any method, the /mcp path only.
resource "aws_lambda_permission" "devai_mcp" {
  # RPL-647 step 3: false by default (count unchanged). true removes this unqualified ($LATEST) permission (devai-live-alias.tf).
  count         = var.devai_mcp_legacy_permission_removed ? 0 : local.devai_mcp_route_on
  statement_id  = "AllowDevaiMcpApi"
  action        = "lambda:InvokeFunction"
  function_name = local.devai_mcp_fn_arn
  principal     = "apigateway.amazonaws.com"
  source_arn    = "${aws_apigatewayv2_api.devai_mcp[0].execution_arn}/*/*/mcp"
}

# Custom domain and mapping: created only after the certificate is ISSUED (devai_mcp_certificate_issued).
resource "aws_apigatewayv2_domain_name" "devai_mcp" {
  count       = local.devai_mcp_domains_on
  domain_name = var.devai_mcp_domain_name

  domain_name_configuration {
    certificate_arn = aws_acm_certificate.devai_mcp[0].arn
    endpoint_type   = "REGIONAL"
    security_policy = "TLS_1_2"
  }
}

resource "aws_apigatewayv2_api_mapping" "devai_mcp" {
  count       = local.devai_mcp_domains_on
  api_id      = aws_apigatewayv2_api.devai_mcp[0].id
  domain_name = aws_apigatewayv2_domain_name.devai_mcp[0].id
  stage       = aws_apigatewayv2_stage.devai_mcp_default[0].id
}

output "devai_mcp_domain_validation_records" {
  description = "ACM DNS validation record for the MCP host, to register in Cloudflare (Owner Gate). Terraform does not create it. Null while disabled."
  value       = one(aws_acm_certificate.devai_mcp[*].domain_validation_options)
}

output "devai_mcp_domain_target" {
  description = "Regional target for the mcp CNAME after the certificate is issued (Owner Gate). Null until devai_mcp_certificate_issued is true."
  value       = local.devai_mcp_domains_on == 0 ? null : aws_apigatewayv2_domain_name.devai_mcp[0].domain_name_configuration[0].target_domain_name
}
