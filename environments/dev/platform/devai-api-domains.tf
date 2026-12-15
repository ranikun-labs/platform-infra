# DevAI public entry points: api.devai.<domain> and oauth.devai.<domain> (RPL-523). Off by default: the master switch
# devai_api_domains_enabled = false creates nothing.
#
# Shape: one NEW regional HTTP API (not the ranikun-dev-availability Wake API, which is untouched) with two custom domains.
# - /beta/{proxy+}            -> AWS_PROXY Lambda (devai_beta_function_arn). Created only when that ARN is set.
# - /api/v1/auth/{proxy+}     -> HTTP_PROXY to the Gateway origin (devai_gateway_origin_host). Created only when set.
# - oauth host, separate API  -> $default AWS_PROXY Lambda (devai_oauth_function_arn). Own API; the api host has no $default.
#
# Two-step enablement (ACM DNS validation sits between the steps, and the regional domain name needs an ISSUED cert):
#   1. enabled = true, devai_certificate_issued = false: API, certificate, stage, routes and permissions. Read the
#      validation records from the output and register them in Cloudflare (Owner Gate, not in this repo).
#   2. After the certificate is ISSUED: devai_certificate_issued = true adds the two domain names and API mappings.
#      Then register the target_domain_name outputs as CNAMEs (Owner Gate).
# Terraform never creates the DNS validation record and has no aws_acm_certificate_validation (it would hang on DNS).
#
# Gateway bypass: see README "DevAI API domains". No parameter mapping is added here, because a secret header value
# would sit in Terraform state or code. Enforcement is out of scope for this change (TODO in README).

variable "devai_api_domains_enabled" {
  description = "DevAI public entry points (api/oauth). Default false creates nothing. Enabling needs the Owner Gate (README 'DevAI API domains')."
  type        = bool
  default     = false
}

variable "devai_api_domain_name" {
  description = "Custom domain for the DevAI API (the Beta and Gateway auth routes)."
  type        = string
  default     = "api.devai.ranikunlabs.com"
  validation {
    condition     = can(regex("^[a-z0-9]([a-z0-9-]*[a-z0-9])?(\\.[a-z0-9]([a-z0-9-]*[a-z0-9])?)+$", var.devai_api_domain_name))
    error_message = "devai_api_domain_name must be a lowercase hostname without scheme or path."
  }
}

variable "devai_oauth_domain_name" {
  description = "Custom domain for the DevAI OAuth Lambda ($default route). Must be a different host from devai_api_domain_name."
  type        = string
  default     = "oauth.devai.ranikunlabs.com"
  validation {
    condition     = can(regex("^[a-z0-9]([a-z0-9-]*[a-z0-9])?(\\.[a-z0-9]([a-z0-9-]*[a-z0-9])?)+$", var.devai_oauth_domain_name))
    error_message = "devai_oauth_domain_name must be a lowercase hostname without scheme or path."
  }
}

variable "devai_certificate_issued" {
  description = "Set true only after the ACM certificate for the two DevAI domains is ISSUED (DNS validation registered in Cloudflare). Adds the custom domain names and API mappings, which fail on a pending certificate."
  type        = bool
  default     = false
}

variable "devai_beta_function_arn" {
  description = "Lambda function ARN (no qualifier) that receives /beta/{proxy+}. Empty (default) creates no Beta route. The four beta functions share one route in this change; the per-path split is an open decision (README)."
  type        = string
  default     = ""
  validation {
    condition     = var.devai_beta_function_arn == "" || can(regex("^arn:aws:lambda:[a-z0-9-]+:[0-9]{12}:function:[A-Za-z0-9-_]+$", var.devai_beta_function_arn))
    error_message = "devai_beta_function_arn must be empty or an unqualified Lambda function ARN."
  }
}

variable "devai_operator_function_arn" {
  description = "ARN of the beta operator Lambda (dev-platform-devai-beta-operator). It gets NO API Gateway route and no Function URL. Set only to grant the Owner direct invoke below."
  type        = string
  default     = ""
  validation {
    condition     = var.devai_operator_function_arn == "" || can(regex("^arn:aws:lambda:[a-z0-9-]+:[0-9]{12}:function:[A-Za-z0-9-_]+$", var.devai_operator_function_arn))
    error_message = "devai_operator_function_arn must be empty or an unqualified Lambda function ARN."
  }
}

variable "devai_owner_principal_arn" {
  description = "IAM principal ARN (Owner) allowed lambda:InvokeFunction on the operator function. Empty creates no permission. Not a secret, but do not commit a real account ARN to the repo: keep it in the private tfvars."
  type        = string
  default     = ""
  validation {
    condition     = var.devai_owner_principal_arn == "" || can(regex("^arn:aws:iam::[0-9]{12}:(user|role)/[^*]+$", var.devai_owner_principal_arn))
    error_message = "devai_owner_principal_arn must be empty or one IAM user or role ARN without wildcards."
  }
}

variable "devai_oauth_function_arn" {
  description = "Lambda function ARN of the OAuth function (created by oh-my-ai server/deploy/oauth-lambda-deploy.sh; default name ranikun-remote-harness-pilot-oauth). Empty creates no OAuth route."
  type        = string
  default     = ""
  validation {
    condition     = var.devai_oauth_function_arn == "" || can(regex("^arn:aws:lambda:[a-z0-9-]+:[0-9]{12}:function:[A-Za-z0-9-_]+$", var.devai_oauth_function_arn))
    error_message = "devai_oauth_function_arn must be empty or an unqualified Lambda function ARN."
  }
}

variable "devai_gateway_origin_host" {
  description = "Hostname only (no scheme, no path) of the Gateway origin reached through the Cloudflare named Tunnel. Empty creates no Gateway auth route. Tunnel ingress must allow only /api/v1/auth/* (README checklist)."
  type        = string
  default     = ""
  validation {
    condition     = var.devai_gateway_origin_host == "" || can(regex("^[a-z0-9]([a-z0-9-]*[a-z0-9])?(\\.[a-z0-9]([a-z0-9-]*[a-z0-9])?)+$", var.devai_gateway_origin_host))
    error_message = "devai_gateway_origin_host must be a bare hostname: no scheme, port or path."
  }
}

variable "devai_throttle_burst_limit" {
  description = "Default stage burst limit (requests) for the DevAI API. Applies to every route of the API."
  type        = number
  default     = 20
  validation {
    condition     = var.devai_throttle_burst_limit >= 1 && var.devai_throttle_burst_limit <= 5000
    error_message = "devai_throttle_burst_limit must be between 1 and 5000."
  }
}

variable "devai_throttle_rate_limit" {
  description = "Default stage steady rate limit (requests per second) for the DevAI API."
  type        = number
  default     = 10
  validation {
    condition     = var.devai_throttle_rate_limit >= 1 && var.devai_throttle_rate_limit <= 10000
    error_message = "devai_throttle_rate_limit must be between 1 and 10000."
  }
}

locals {
  devai_on                = var.devai_api_domains_enabled ? 1 : 0
  devai_beta_route_on     = var.devai_api_domains_enabled && var.devai_beta_function_arn != "" ? 1 : 0
  devai_gateway_route_on  = var.devai_api_domains_enabled && var.devai_gateway_origin_host != "" ? 1 : 0
  devai_oauth_route_on    = var.devai_api_domains_enabled && var.devai_oauth_function_arn != "" ? 1 : 0
  devai_domains_on        = var.devai_api_domains_enabled && var.devai_certificate_issued ? 1 : 0
  devai_operator_grant_on = var.devai_api_domains_enabled && var.devai_operator_function_arn != "" && var.devai_owner_principal_arn != "" ? 1 : 0
  devai_lambda_invoke_uri = "arn:aws:apigateway:${var.aws_region}:lambda:path/2015-03-31/functions/%s/invocations"

  # RPL-523 #85 Delta 85-01 / INF85-M01: exact-name allow-lists, no pattern matching. The operator name is not in either list.
  # Beta: the three public beta functions of this environment. OAuth: the one OAuth function (name set by
  # oh-my-ai server/deploy/oauth-lambda-deploy.sh, default ranikun-remote-harness-pilot-oauth).
  devai_beta_allowed_arns = [for n in ["apply", "invite-accept", "signup-link"] :
    "arn:aws:lambda:${var.aws_region}:${var.aws_account_id}:function:${local.platform_table_env}-platform-devai-beta-${n}"
  ]
  devai_oauth_allowed_arn = "arn:aws:lambda:${var.aws_region}:${var.aws_account_id}:function:ranikun-remote-harness-pilot-oauth"
}

# Certificate: one ACM certificate for both names, DNS validation. The validation records are an output only.
resource "aws_acm_certificate" "devai_api" {
  count                     = local.devai_on
  domain_name               = var.devai_api_domain_name
  subject_alternative_names = [var.devai_oauth_domain_name]
  validation_method         = "DNS"

  lifecycle {
    create_before_destroy = true
  }
}

# New HTTP API, separate from the Wake API. The default execute-api endpoint is disabled so the only entry is the
# custom domain.
resource "aws_apigatewayv2_api" "devai" {
  count                        = local.devai_on
  name                         = "${var.name_prefix}-devai-api-domains"
  protocol_type                = "HTTP"
  description                  = "DevAI public entry points (api and oauth). RPL-523."
  disable_execute_api_endpoint = true
}

# Route-level throttling on the default stage: caps a runaway client or a flood on the Gateway proxy route.
resource "aws_apigatewayv2_stage" "devai_default" {
  count       = local.devai_on
  api_id      = aws_apigatewayv2_api.devai[0].id
  name        = "$default"
  auto_deploy = true

  default_route_settings {
    throttling_burst_limit = var.devai_throttle_burst_limit
    throttling_rate_limit  = var.devai_throttle_rate_limit
  }
}

# Beta: one Lambda proxy route for /beta/*.
resource "aws_apigatewayv2_integration" "devai_beta" {
  count                  = local.devai_beta_route_on
  api_id                 = aws_apigatewayv2_api.devai[0].id
  integration_type       = "AWS_PROXY"
  integration_uri        = format(local.devai_lambda_invoke_uri, var.devai_beta_function_arn)
  payload_format_version = "2.0"
  timeout_milliseconds   = 29000

  lifecycle {
    # Owner decision: the operator function never sits behind an API route or Function URL.
    precondition {
      condition     = var.devai_beta_function_arn != var.devai_operator_function_arn
      error_message = "devai_beta_function_arn must not be the beta operator function. Operator has no API Gateway route."
    }
    precondition {
      condition     = contains(local.devai_beta_allowed_arns, var.devai_beta_function_arn)
      error_message = "devai_beta_function_arn must exactly match an approved public beta function (<env>-platform-devai-beta-apply, -invite-accept or -signup-link). The operator is never allowed."
    }
  }
}

resource "aws_apigatewayv2_route" "devai_beta" {
  count     = local.devai_beta_route_on
  api_id    = aws_apigatewayv2_api.devai[0].id
  route_key = "ANY /beta/{proxy+}"
  target    = "integrations/${aws_apigatewayv2_integration.devai_beta[0].id}"
}

resource "aws_lambda_permission" "devai_beta" {
  count         = local.devai_beta_route_on
  statement_id  = "AllowDevaiApiBeta"
  action        = "lambda:InvokeFunction"
  function_name = var.devai_beta_function_arn
  principal     = "apigateway.amazonaws.com"
  # Scoped to this HTTP API only (any stage, any route of this API). Other APIs cannot invoke the function.
  source_arn = "${aws_apigatewayv2_api.devai[0].execution_arn}/*/*"
}

# Gateway auth: HTTP_PROXY to the Tunnel hostname. The Gateway origin is reached only through the Tunnel. Expected 0-task
# status codes are UNKNOWN until verified in DEV (README).
resource "aws_apigatewayv2_integration" "devai_gateway_auth" {
  count                  = local.devai_gateway_route_on
  api_id                 = aws_apigatewayv2_api.devai[0].id
  integration_type       = "HTTP_PROXY"
  integration_method     = "ANY"
  integration_uri        = "https://${var.devai_gateway_origin_host}/api/v1/auth/{proxy}"
  payload_format_version = "1.0"
  timeout_milliseconds   = 29000
}

resource "aws_apigatewayv2_route" "devai_gateway_auth" {
  count     = local.devai_gateway_route_on
  api_id    = aws_apigatewayv2_api.devai[0].id
  route_key = "ANY /api/v1/auth/{proxy+}"
  target    = "integrations/${aws_apigatewayv2_integration.devai_gateway_auth[0].id}"
}

# OAuth: its own HTTP API (Owner decision, RPL-523 #85). The only route is $default -> OAuth Lambda, reached only from the
# oauth host. The api host's API has no $default route, so an unmatched api path gets API Gateway's default 404 and never
# reaches the OAuth function.
resource "aws_apigatewayv2_api" "devai_oauth" {
  count                        = local.devai_on
  name                         = "${var.name_prefix}-devai-oauth-domains"
  protocol_type                = "HTTP"
  description                  = "DevAI OAuth entry point (oauth host only). RPL-523."
  disable_execute_api_endpoint = true
}

resource "aws_apigatewayv2_stage" "devai_oauth_default" {
  count       = local.devai_on
  api_id      = aws_apigatewayv2_api.devai_oauth[0].id
  name        = "$default"
  auto_deploy = true

  default_route_settings {
    throttling_burst_limit = var.devai_throttle_burst_limit
    throttling_rate_limit  = var.devai_throttle_rate_limit
  }
}

resource "aws_apigatewayv2_integration" "devai_oauth" {
  count                  = local.devai_oauth_route_on
  api_id                 = aws_apigatewayv2_api.devai_oauth[0].id
  integration_type       = "AWS_PROXY"
  integration_uri        = format(local.devai_lambda_invoke_uri, var.devai_oauth_function_arn)
  payload_format_version = "2.0"
  timeout_milliseconds   = 29000

  lifecycle {
    precondition {
      condition     = var.devai_oauth_function_arn != var.devai_operator_function_arn
      error_message = "devai_oauth_function_arn must not be the beta operator function. Operator has no API Gateway route."
    }
    precondition {
      condition     = var.devai_oauth_function_arn == local.devai_oauth_allowed_arn
      error_message = "devai_oauth_function_arn must exactly match the approved OAuth function (ranikun-remote-harness-pilot-oauth). The operator is never allowed."
    }
  }
}

resource "aws_apigatewayv2_route" "devai_oauth" {
  count     = local.devai_oauth_route_on
  api_id    = aws_apigatewayv2_api.devai_oauth[0].id
  route_key = "$default"
  target    = "integrations/${aws_apigatewayv2_integration.devai_oauth[0].id}"
}

resource "aws_lambda_permission" "devai_oauth" {
  count         = local.devai_oauth_route_on
  statement_id  = "AllowDevaiOauthApi"
  action        = "lambda:InvokeFunction"
  function_name = var.devai_oauth_function_arn
  principal     = "apigateway.amazonaws.com"
  # Scoped to the OAuth API only, not the api host's API.
  source_arn = "${aws_apigatewayv2_api.devai_oauth[0].execution_arn}/*/*"
}

# Owner direct invoke of the beta operator function. IAM principal only: no API Gateway integration, no Function URL.
resource "aws_lambda_permission" "devai_operator_owner" {
  count         = local.devai_operator_grant_on
  statement_id  = "AllowOwnerInvokeDevaiOperator"
  action        = "lambda:InvokeFunction"
  function_name = var.devai_operator_function_arn
  principal     = var.devai_owner_principal_arn
}

# Custom domains: created only after the certificate is ISSUED (devai_certificate_issued).
resource "aws_apigatewayv2_domain_name" "devai_api" {
  count       = local.devai_domains_on
  domain_name = var.devai_api_domain_name

  domain_name_configuration {
    certificate_arn = aws_acm_certificate.devai_api[0].arn
    endpoint_type   = "REGIONAL"
    security_policy = "TLS_1_2"
  }
}

resource "aws_apigatewayv2_domain_name" "devai_oauth" {
  count       = local.devai_domains_on
  domain_name = var.devai_oauth_domain_name

  domain_name_configuration {
    certificate_arn = aws_acm_certificate.devai_api[0].arn
    endpoint_type   = "REGIONAL"
    security_policy = "TLS_1_2"
  }
}

resource "aws_apigatewayv2_api_mapping" "devai_api" {
  count       = local.devai_domains_on
  api_id      = aws_apigatewayv2_api.devai[0].id
  domain_name = aws_apigatewayv2_domain_name.devai_api[0].id
  stage       = aws_apigatewayv2_stage.devai_default[0].id
}

resource "aws_apigatewayv2_api_mapping" "devai_oauth" {
  count       = local.devai_domains_on
  api_id      = aws_apigatewayv2_api.devai_oauth[0].id
  domain_name = aws_apigatewayv2_domain_name.devai_oauth[0].id
  stage       = aws_apigatewayv2_stage.devai_oauth_default[0].id
}

output "devai_api_domain_validation_records" {
  description = "ACM DNS validation records to register in Cloudflare (Owner Gate). Terraform does not create them. Null while disabled."
  value       = one(aws_acm_certificate.devai_api[*].domain_validation_options)
}

output "devai_api_domain_targets" {
  description = "Regional targets for the CNAMEs after the certificate is issued (Owner Gate). Null until devai_certificate_issued is true."
  value = local.devai_domains_on == 0 ? null : {
    api   = aws_apigatewayv2_domain_name.devai_api[0].domain_name_configuration[0].target_domain_name
    oauth = aws_apigatewayv2_domain_name.devai_oauth[0].domain_name_configuration[0].target_domain_name
  }
}
