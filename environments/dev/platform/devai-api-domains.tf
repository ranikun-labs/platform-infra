# DevAI public entry points: api.devai.<domain> and oauth.devai.<domain> (RPL-523). Off by default: the master switch
# devai_api_domains_enabled = false creates nothing.
#
# Shape: one NEW regional HTTP API (not the ranikun-dev-availability Wake API, which is untouched) with two custom domains.
# - Beta: 3 exact POST routes plus 3 exact OPTIONS routes (CORS preflight, answered by the Lambda) onto 2 AWS_PROXY Lambdas (devai_beta_function_arns, keyed apply and invite_accept; both or none):
#   POST /beta/apply, POST /beta/invite, POST /beta/invite/accept. signup-link has no public route yet.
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

variable "devai_beta_function_arns" {
  description = "Public beta Lambda function ARNs (no qualifier), keyed apply and invite_accept. Routes: POST /beta/apply (apply), POST /beta/invite and POST /beta/invite/accept (invite_accept). Both keys must be set and non-empty, or the map must be empty (default: no beta routes). A partial map is refused. signup_link is refused until its public route is decided. Replaces the single devai_beta_function_arn (RPL-523)."
  type        = map(string)
  default     = {}
  validation {
    condition     = !contains(keys(var.devai_beta_function_arns), "signup_link")
    error_message = "signup-link 공개 경로는 #112 계약 기반 별도 PR에서 확정 전까지 열지 않는다 (devai_beta_function_arns must not contain signup_link)."
  }
  validation {
    condition     = alltrue([for k in keys(var.devai_beta_function_arns) : contains(["apply", "invite_accept"], k)])
    error_message = "devai_beta_function_arns keys must be among apply, invite_accept."
  }
  validation {
    condition     = length(var.devai_beta_function_arns) == 0 || (alltrue([for k in ["apply", "invite_accept"] : contains(keys(var.devai_beta_function_arns), k)]) && alltrue([for v in values(var.devai_beta_function_arns) : v != ""]))
    error_message = "devai_beta_function_arns must be empty (no beta routes) or set both apply and invite_accept, non-empty. Partial activation is refused."
  }
  validation {
    condition     = alltrue([for v in values(var.devai_beta_function_arns) : v == "" || can(regex("^arn:aws:lambda:[a-z0-9-]+:[0-9]{12}:function:[A-Za-z0-9-_]+$", v))])
    error_message = "devai_beta_function_arns values must be empty or unqualified Lambda function ARNs."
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
  description = "Lambda function ARN of the OAuth function (DEV name <env>-platform-oauth). Empty creates no OAuth route."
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
  devai_gateway_route_on  = var.devai_api_domains_enabled && var.devai_gateway_origin_host != "" ? 1 : 0
  devai_oauth_route_on    = var.devai_api_domains_enabled && var.devai_oauth_function_arn != "" ? 1 : 0
  devai_domains_on        = var.devai_api_domains_enabled && var.devai_certificate_issued ? 1 : 0
  devai_operator_grant_on = var.devai_api_domains_enabled && var.devai_operator_function_arn != "" && var.devai_owner_principal_arn != "" ? 1 : 0
  devai_lambda_invoke_uri = "arn:aws:apigateway:${var.aws_region}:lambda:path/2015-03-31/functions/%s/invocations"

  # RPL-523 #85 Delta 85-01 / INF85-M01: exact-name allow-lists, no pattern matching. The operator name is not in either list.
  # Beta: the three public beta functions of this environment. OAuth: the one DEV OAuth function, <env>-platform-oauth
  # (local.u10_lambda_functions.oauth in lambda-dynamodb-iam.tf, the function whose role this root manages).
  # Beta: route table (route id -> function key). Exact POST routes, no {proxy+}, no ANY. Paths follow oh-my-ai #475
  # server/beta/http-handlers.mjs (all POST, JSON body). signup-link (function dev-platform-devai-beta-signup-link) gets no route here.
  devai_beta_routes = {
    apply         = { fn_key = "apply", method = "POST", path = "/beta/apply", statement_id = "AllowDevaiApiBetaApply" }
    invite        = { fn_key = "invite_accept", method = "POST", path = "/beta/invite", statement_id = "AllowDevaiApiBetaInvite" }
    invite_accept = { fn_key = "invite_accept", method = "POST", path = "/beta/invite/accept", statement_id = "AllowDevaiApiBetaInviteAccept" }
  }
  # Function key -> approved function name. The operator is in no entry.
  devai_beta_function_names = { apply = "apply", invite_accept = "invite-accept" }
  # Empty map or master switch off: nothing. A non-empty map is validated to hold both keys.
  devai_beta_active        = var.devai_api_domains_enabled ? { for k, v in var.devai_beta_function_arns : k => v if contains(keys(local.devai_beta_function_names), k) } : {}
  devai_beta_routes_active = length(local.devai_beta_active) > 0 ? local.devai_beta_routes : {}
  devai_beta_allowed_arn = { for k, n in local.devai_beta_function_names :
    k => "arn:aws:lambda:${var.aws_region}:${var.aws_account_id}:function:${local.platform_table_env}-platform-devai-beta-${n}"
  }
  devai_oauth_allowed_arn = "arn:aws:lambda:${var.aws_region}:${var.aws_account_id}:function:${local.u10_lambda_functions.oauth}"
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
  # No cors_configuration on purpose (RPL-523 plan B): API-wide CORS would override Core per-path CORS (platform-services #98).
  # Beta CORS is answered by the beta Lambda behind the exact OPTIONS routes below.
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

# Beta: one Lambda proxy integration, route and permission per public function (apply, invite-accept): 2 integrations, 3 routes, 3 permissions.
resource "aws_apigatewayv2_integration" "devai_beta" {
  for_each               = local.devai_beta_active
  api_id                 = aws_apigatewayv2_api.devai[0].id
  integration_type       = "AWS_PROXY"
  integration_uri        = format(local.devai_lambda_invoke_uri, each.value)
  payload_format_version = "2.0"
  timeout_milliseconds   = 29000

  lifecycle {
    # Owner decision: the operator function never sits behind an API route or Function URL.
    precondition {
      condition     = each.value != var.devai_operator_function_arn
      error_message = "devai_beta_function_arns must not contain the beta operator function. Operator has no API Gateway route."
    }
    precondition {
      condition     = each.value == local.devai_beta_allowed_arn[each.key]
      error_message = "devai_beta_function_arns[key] must exactly equal that key's approved function (<env>-platform-devai-beta-apply for apply, -invite-accept for invite_accept, -signup-link for signup_link)."
    }
  }
}

resource "aws_apigatewayv2_route" "devai_beta" {
  for_each  = local.devai_beta_routes_active
  api_id    = aws_apigatewayv2_api.devai[0].id
  route_key = "${each.value.method} ${each.value.path}"
  target    = "integrations/${aws_apigatewayv2_integration.devai_beta[each.value.fn_key].id}"
}

# CORS preflight (plan B): exact OPTIONS routes for the same 3 beta paths, same integration as the POST route, no authorizer.
# The beta Lambda answers the preflight and does no data access. No OPTIONS for any other path.
resource "aws_apigatewayv2_route" "devai_beta_options" {
  for_each  = local.devai_beta_routes_active
  api_id    = aws_apigatewayv2_api.devai[0].id
  route_key = "OPTIONS ${each.value.path}"
  target    = "integrations/${aws_apigatewayv2_integration.devai_beta[each.value.fn_key].id}"
}

resource "aws_lambda_permission" "devai_beta_options" {
  for_each      = local.devai_beta_routes_active
  statement_id  = "${each.value.statement_id}Options"
  action        = "lambda:InvokeFunction"
  function_name = local.devai_beta_active[each.value.fn_key]
  principal     = "apigateway.amazonaws.com"
  source_arn    = "${aws_apigatewayv2_api.devai[0].execution_arn}/*/OPTIONS${each.value.path}"
}

# One permission per route, each scoped to that route's method and path only (a function is not invokable by another route).
resource "aws_lambda_permission" "devai_beta" {
  for_each      = local.devai_beta_routes_active
  statement_id  = each.value.statement_id
  action        = "lambda:InvokeFunction"
  function_name = local.devai_beta_active[each.value.fn_key]
  principal     = "apigateway.amazonaws.com"
  source_arn    = "${aws_apigatewayv2_api.devai[0].execution_arn}/*/${each.value.method}${each.value.path}"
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
      error_message = "devai_oauth_function_arn must exactly match the approved OAuth function (<env>-platform-oauth). The operator is never allowed."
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

# MCP host (RPL-523): mcp.devai.<domain> -> its own HTTP API, $default -> AWS_PROXY MCP resource Lambda. Same shape as the
# oauth host. Off unless devai_api_domains_enabled = true AND devai_mcp_function_arn is set.
# ACM: a separate certificate, not a SAN on aws_acm_certificate.devai_api. Changing subject_alternative_names forces a
# replacement of that certificate (new ARN), which would also update the api/oauth domain names. A separate certificate
# leaves the existing api/oauth resources untouched.

variable "devai_mcp_domain_name" {
  description = "Custom domain for the DevAI MCP Lambda ($default route). Must be a different host from the api and oauth hosts."
  type        = string
  default     = "mcp.devai.ranikunlabs.com"
  validation {
    condition     = can(regex("^[a-z0-9]([a-z0-9-]*[a-z0-9])?(\\.[a-z0-9]([a-z0-9-]*[a-z0-9])?)+$", var.devai_mcp_domain_name))
    error_message = "devai_mcp_domain_name must be a lowercase hostname without scheme or path."
  }
}

variable "devai_mcp_function_arn" {
  description = "Lambda function ARN of the MCP resource function (DEV name <env>-platform-mcp-resource). Empty creates no MCP API, certificate, domain or permission."
  type        = string
  default     = ""
  validation {
    condition     = var.devai_mcp_function_arn == "" || can(regex("^arn:aws:lambda:[a-z0-9-]+:[0-9]{12}:function:[A-Za-z0-9-_]+$", var.devai_mcp_function_arn))
    error_message = "devai_mcp_function_arn must be empty or an unqualified Lambda function ARN."
  }
}

variable "devai_mcp_certificate_issued" {
  description = "Set true only after the MCP ACM certificate is ISSUED (DNS validation registered in Cloudflare). Adds the MCP custom domain name and API mapping."
  type        = bool
  default     = false
}

locals {
  devai_mcp_on          = var.devai_api_domains_enabled && var.devai_mcp_function_arn != "" ? 1 : 0
  devai_mcp_domain_on   = local.devai_mcp_on == 1 && var.devai_mcp_certificate_issued ? 1 : 0
  devai_mcp_allowed_arn = "arn:aws:lambda:${var.aws_region}:${var.aws_account_id}:function:${local.u10_lambda_functions.mcp_resource}"
}

resource "aws_acm_certificate" "devai_mcp" {
  count             = local.devai_mcp_on
  domain_name       = var.devai_mcp_domain_name
  validation_method = "DNS"

  lifecycle {
    create_before_destroy = true
  }
}

resource "aws_apigatewayv2_api" "devai_mcp" {
  count                        = local.devai_mcp_on
  name                         = "${var.name_prefix}-devai-mcp-domains"
  protocol_type                = "HTTP"
  description                  = "DevAI MCP entry point (mcp host only). RPL-523."
  disable_execute_api_endpoint = true
}

resource "aws_apigatewayv2_stage" "devai_mcp_default" {
  count       = local.devai_mcp_on
  api_id      = aws_apigatewayv2_api.devai_mcp[0].id
  name        = "$default"
  auto_deploy = true

  default_route_settings {
    throttling_burst_limit = var.devai_throttle_burst_limit
    throttling_rate_limit  = var.devai_throttle_rate_limit
  }
}

resource "aws_apigatewayv2_integration" "devai_mcp" {
  count                  = local.devai_mcp_on
  api_id                 = aws_apigatewayv2_api.devai_mcp[0].id
  integration_type       = "AWS_PROXY"
  integration_uri        = format(local.devai_lambda_invoke_uri, var.devai_mcp_function_arn)
  payload_format_version = "2.0"
  timeout_milliseconds   = 29000

  lifecycle {
    precondition {
      condition     = var.devai_mcp_function_arn != var.devai_operator_function_arn
      error_message = "devai_mcp_function_arn must not be the beta operator function. Operator has no API Gateway route."
    }
    precondition {
      condition     = var.devai_mcp_function_arn == local.devai_mcp_allowed_arn
      error_message = "devai_mcp_function_arn must exactly match the approved MCP function (<env>-platform-mcp-resource)."
    }
  }
}

resource "aws_apigatewayv2_route" "devai_mcp" {
  count     = local.devai_mcp_on
  api_id    = aws_apigatewayv2_api.devai_mcp[0].id
  route_key = "$default"
  target    = "integrations/${aws_apigatewayv2_integration.devai_mcp[0].id}"
}

resource "aws_lambda_permission" "devai_mcp" {
  count         = local.devai_mcp_on
  statement_id  = "AllowDevaiMcpApi"
  action        = "lambda:InvokeFunction"
  function_name = var.devai_mcp_function_arn
  principal     = "apigateway.amazonaws.com"
  # Scoped to the MCP API only.
  source_arn = "${aws_apigatewayv2_api.devai_mcp[0].execution_arn}/*/*"
}

resource "aws_apigatewayv2_domain_name" "devai_mcp" {
  count       = local.devai_mcp_domain_on
  domain_name = var.devai_mcp_domain_name

  domain_name_configuration {
    certificate_arn = aws_acm_certificate.devai_mcp[0].arn
    endpoint_type   = "REGIONAL"
    security_policy = "TLS_1_2"
  }
}

resource "aws_apigatewayv2_api_mapping" "devai_mcp" {
  count       = local.devai_mcp_domain_on
  api_id      = aws_apigatewayv2_api.devai_mcp[0].id
  domain_name = aws_apigatewayv2_domain_name.devai_mcp[0].id
  stage       = aws_apigatewayv2_stage.devai_mcp_default[0].id
}

output "devai_mcp_domain_validation_records" {
  description = "ACM DNS validation records for the MCP host (Owner Gate, Cloudflare). Null while MCP is off."
  value       = one(aws_acm_certificate.devai_mcp[*].domain_validation_options)
}

output "devai_mcp_domain_target" {
  description = "Regional target for the MCP CNAME (Owner Gate). Null until devai_mcp_certificate_issued is true."
  value       = local.devai_mcp_domain_on == 0 ? null : aws_apigatewayv2_domain_name.devai_mcp[0].domain_name_configuration[0].target_domain_name
}
