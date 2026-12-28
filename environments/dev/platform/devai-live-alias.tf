# RPL-647: live alias for the two public DevAI Lambdas (devai-api-domains.tf OAuth, devai-mcp-domain.tf MCP).
# Today the public API integrations call the unqualified function ($LATEST) and no alias exists, so any code upload is
# public at once. Three switches, each default false (the default plan is the same as before this file existed):
#
#   Step 1  devai_<product>_live_alias_version = <published version number>   creates alias `live` only. No public change.
#   Step 2  devai_<product>_live_route_enabled = true                        public route (and, for oauth, the scheduled
#                                                                            revoke-retry drain) calls alias `live`.
#                                                                            A new permission for :live is created first.
#   Step 3  devai_<product>_legacy_permission_removed = true                 removes the old unqualified ($LATEST)
#                                                                            permission. Only after step 2 is stable.
#
# Steps 1, 2 and 3 are three separate applies (Owner approval each). Procedure and rollback: docs/runbooks/dev-oauth-mcp-live-alias.md.
# The function itself is created and deployed outside Terraform (oh-my-ai and the release tool), so the function name is
# the existing allow-listed local (u10_lambda_functions). Terraform never publishes a version: the version number is an input.
#
# No $LATEST caller is left unswitched: the API integrations, their permissions and the revoke-retry scheduler (target,
# its role policy and the async retry config) follow the same switches (revoke-retry-schedule.tf). The alarms count by
# FunctionName, which covers every alias and version, so they need no change.

variable "devai_oauth_live_alias_version" {
  description = "RPL-647 step 1: published version number (positive integer) of the OAuth function for alias live. Null = no alias. $LATEST is refused by the number type. Terraform never moves the alias afterwards (function_version is ignored), the release tool does. This number is used only when the alias is created: if the alias is deleted outside Terraform, the next apply re-creates it at this number (check the release tool's current alias first)."
  type        = number
  default     = null
  validation {
    condition     = can(regex("^[1-9][0-9]*$", tostring(var.devai_oauth_live_alias_version))) || var.devai_oauth_live_alias_version == null
    error_message = "devai_oauth_live_alias_version must be null or a positive integer published version (never $LATEST)."
  }
}

variable "devai_mcp_live_alias_version" {
  description = "RPL-647 step 1: published version number (positive integer) of the MCP function for alias live. Null = no alias. $LATEST is refused by the number type. Terraform never moves the alias afterwards (function_version is ignored), the release tool does. This number is used only when the alias is created: if the alias is deleted outside Terraform, the next apply re-creates it at this number (check the release tool's current alias first)."
  type        = number
  default     = null
  validation {
    condition     = can(regex("^[1-9][0-9]*$", tostring(var.devai_mcp_live_alias_version))) || var.devai_mcp_live_alias_version == null
    error_message = "devai_mcp_live_alias_version must be null or a positive integer published version (never $LATEST)."
  }
}

variable "devai_oauth_live_route_enabled" {
  description = "RPL-647 step 2: true points the OAuth API integration and the scheduled revoke-retry drain at alias live (URI ...function:<name>:live). Needs devai_oauth_live_alias_version already applied in an earlier apply (the alias must exist; removing it while live is refused) and the OAuth route. Default false: nothing changes."
  type        = bool
  default     = false
  nullable    = false
  validation {
    condition     = !var.devai_oauth_live_route_enabled || var.devai_oauth_live_alias_version != null
    error_message = "devai_oauth_live_route_enabled needs devai_oauth_live_alias_version (step 1 first). A route to a missing alias, or removing the alias while the route uses it, is refused."
  }
  validation {
    condition     = !var.devai_oauth_live_route_enabled || (var.devai_api_domains_enabled && (var.devai_oauth_route_enabled || var.devai_oauth_function_arn != ""))
    error_message = "devai_oauth_live_route_enabled needs devai_api_domains_enabled and the OAuth route (devai_oauth_route_enabled or devai_oauth_function_arn)."
  }
}

variable "devai_mcp_live_route_enabled" {
  description = "RPL-647 step 2: true points the MCP API integration at alias live (URI ...function:<name>:live). Needs devai_mcp_live_alias_version already applied in an earlier apply and the MCP route. Default false: nothing changes."
  type        = bool
  default     = false
  nullable    = false
  validation {
    condition     = !var.devai_mcp_live_route_enabled || var.devai_mcp_live_alias_version != null
    error_message = "devai_mcp_live_route_enabled needs devai_mcp_live_alias_version (step 1 first). A route to a missing alias, or removing the alias while the route uses it, is refused."
  }
  validation {
    condition     = !var.devai_mcp_live_route_enabled || (var.devai_mcp_domains_enabled && (var.devai_mcp_route_enabled || var.devai_mcp_function_arn != ""))
    error_message = "devai_mcp_live_route_enabled needs devai_mcp_domains_enabled and the MCP route (devai_mcp_route_enabled or devai_mcp_function_arn)."
  }
}

variable "devai_oauth_legacy_permission_removed" {
  description = "RPL-647 step 3 (later apply): true removes the old unqualified API permission and the scheduler's right to invoke $LATEST. Needs devai_oauth_live_route_enabled = true. Rollback to the old route is possible only while this is false."
  type        = bool
  default     = false
  nullable    = false
  validation {
    condition     = !var.devai_oauth_legacy_permission_removed || var.devai_oauth_live_route_enabled
    error_message = "devai_oauth_legacy_permission_removed needs devai_oauth_live_route_enabled = true (step 2 first). Removing the old permission while the route calls $LATEST would cut the public route."
  }
}

variable "devai_mcp_legacy_permission_removed" {
  description = "RPL-647 step 3 (later apply): true removes the old unqualified API permission of the MCP route. Needs devai_mcp_live_route_enabled = true. Rollback to the old route is possible only while this is false."
  type        = bool
  default     = false
  nullable    = false
  validation {
    condition     = !var.devai_mcp_legacy_permission_removed || var.devai_mcp_live_route_enabled
    error_message = "devai_mcp_legacy_permission_removed needs devai_mcp_live_route_enabled = true (step 2 first). Removing the old permission while the route calls $LATEST would cut the public route."
  }
}

locals {
  devai_oauth_alias_on = var.devai_oauth_live_alias_version == null ? 0 : 1
  devai_mcp_alias_on   = var.devai_mcp_live_alias_version == null ? 0 : 1
  devai_oauth_live_on  = var.devai_oauth_live_route_enabled ? 1 : 0
  devai_mcp_live_on    = var.devai_mcp_live_route_enabled ? 1 : 0

  # Qualified function ARNs. The ARN base is the approved name from devai-api-domains.tf and devai-mcp-domain.tf.
  devai_oauth_live_arn = "${local.devai_oauth_fn_arn}:live"
  devai_mcp_live_arn   = "${local.devai_mcp_fn_arn}:live"

  # What the integration URI points at. Default: the old unqualified ARN, exactly as before.
  devai_oauth_target_arn = var.devai_oauth_live_route_enabled ? local.devai_oauth_live_arn : local.devai_oauth_fn_arn
  devai_mcp_target_arn   = var.devai_mcp_live_route_enabled ? local.devai_mcp_live_arn : local.devai_mcp_fn_arn
}

# Step 1: the alias. function_version is moved by the release tool (docs/dev-lambda-release.md 12.5), so Terraform ignores it
# afterwards. Its absence in the default plan is the reason the count is 0.
resource "aws_lambda_alias" "devai_oauth_live" {
  count            = local.devai_oauth_alias_on
  name             = "live"
  description      = "RPL-647: public release alias. Moved by the release tool only."
  function_name    = local.u10_lambda_functions.oauth
  function_version = var.devai_oauth_live_alias_version

  lifecycle {
    ignore_changes = [function_version]
  }
}

resource "aws_lambda_alias" "devai_mcp_live" {
  count            = local.devai_mcp_alias_on
  name             = "live"
  description      = "RPL-647: public release alias. Moved by the release tool only."
  function_name    = local.u10_lambda_functions.mcp_resource
  function_version = var.devai_mcp_live_alias_version

  lifecycle {
    ignore_changes = [function_version]
  }
}

# Two-at-once guard: when the route switch is on, the alias must already exist in AWS at plan time. No depends_on on
# purpose: a dependency would defer this read to apply, and the alias created in the same run would pass the check.
# Off = count 0 = no AWS call.
data "aws_lambda_alias" "devai_oauth_live_exists" {
  count         = local.devai_oauth_live_on
  function_name = local.u10_lambda_functions.oauth
  name          = "live"
}

data "aws_lambda_alias" "devai_mcp_live_exists" {
  count         = local.devai_mcp_live_on
  function_name = local.u10_lambda_functions.mcp_resource
  name          = "live"
}

# Step 2: the new permission for the qualified ARN. Created before the integration changes its URI (depends_on in
# devai-api-domains.tf and devai-mcp-domain.tf). Same source_arn scope as the old permission.
resource "aws_lambda_permission" "devai_oauth_live" {
  count         = local.devai_oauth_live_on
  statement_id  = "AllowDevaiOauthApiLive"
  action        = "lambda:InvokeFunction"
  function_name = local.devai_oauth_fn_arn
  qualifier     = "live"
  principal     = "apigateway.amazonaws.com"
  source_arn    = "${aws_apigatewayv2_api.devai_oauth[0].execution_arn}/*/*"
  depends_on    = [aws_lambda_alias.devai_oauth_live, data.aws_lambda_alias.devai_oauth_live_exists]
}

resource "aws_lambda_permission" "devai_mcp_live" {
  count         = local.devai_mcp_live_on
  statement_id  = "AllowDevaiMcpApiLive"
  action        = "lambda:InvokeFunction"
  function_name = local.devai_mcp_fn_arn
  qualifier     = "live"
  principal     = "apigateway.amazonaws.com"
  source_arn    = "${aws_apigatewayv2_api.devai_mcp[0].execution_arn}/*/*/mcp"
  depends_on    = [aws_lambda_alias.devai_mcp_live, data.aws_lambda_alias.devai_mcp_live_exists]
}
