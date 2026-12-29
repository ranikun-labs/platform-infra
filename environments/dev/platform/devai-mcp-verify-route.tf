# RPL-605: ChatGPT domain verification path on the MCP API (mcp.devai). Off by default: nothing is created.
#
# One exact GET route on the existing MCP integration (the same integration as ANY /mcp, so the same target alias or
# function), and one permission per target that allows only this path (source ARN: stage any, GET, this path).
# ANY /mcp, its permission and the integration are not changed. The token value is NOT in this repository: the MCP server
# reads it from its own configuration (see the server README). With no token configured the server answers 404.
#
# Enabling order (runbook, README "MCP domain"): 1) server code deployed, 2) token set in server configuration,
# 3) devai_mcp_verify_route_enabled = true, 4) GET https://<mcp host>/.well-known/openai-apps-challenge returns the token.
# With both permissions present (unqualified and :live), the route plus the two permissions give add/remove counts of 3, not 2.
# After live switching, a new version publish and the live alias move are needed so the server configuration reaches the public path.
# Turning it off needs a separate Owner approval.

variable "devai_mcp_verify_route_enabled" {
  description = "RPL-605: GET /.well-known/openai-apps-challenge route on the MCP API, one path only. Default false. Needs the MCP route (devai_mcp_route_enabled or devai_mcp_function_arn) and devai_mcp_domains_enabled."
  type        = bool
  default     = false
  validation {
    condition     = !var.devai_mcp_verify_route_enabled || (var.devai_mcp_domains_enabled && (var.devai_mcp_route_enabled || var.devai_mcp_function_arn != ""))
    error_message = "devai_mcp_verify_route_enabled needs devai_mcp_domains_enabled and the MCP route (devai_mcp_route_enabled or devai_mcp_function_arn)."
  }
}

locals {
  devai_mcp_verify_path = "/.well-known/openai-apps-challenge"
  devai_mcp_verify_on   = var.devai_mcp_verify_route_enabled && local.devai_mcp_route_on == 1 ? 1 : 0
  # One source ARN for both verify permissions: stage any, GET, this path only.
  # null when the switch is off: the permissions are not created then, so no API index is read.
  # Never use "" here: an empty source_arn is dropped by the AWS provider and the permission would allow every path.
  devai_mcp_verify_source_arn = local.devai_mcp_verify_on == 1 ? "${aws_apigatewayv2_api.devai_mcp[0].execution_arn}/*/GET${local.devai_mcp_verify_path}" : null
}

resource "aws_apigatewayv2_route" "devai_mcp_verify" {
  count     = local.devai_mcp_verify_on
  api_id    = aws_apigatewayv2_api.devai_mcp[0].id
  route_key = "GET ${local.devai_mcp_verify_path}"
  target    = "integrations/${aws_apigatewayv2_integration.devai_mcp[0].id}"
}

# Unqualified permission, same lifecycle as AllowDevaiMcpApi: removed with it when the legacy permission is removed (step 3).
resource "aws_lambda_permission" "devai_mcp_verify" {
  count         = local.devai_mcp_verify_on == 1 && !var.devai_mcp_legacy_permission_removed ? 1 : 0
  statement_id  = "AllowDevaiMcpVerify"
  action        = "lambda:InvokeFunction"
  function_name = local.devai_mcp_fn_arn
  principal     = "apigateway.amazonaws.com"
  source_arn    = local.devai_mcp_verify_source_arn

  lifecycle {
    precondition {
      condition     = local.devai_mcp_verify_source_arn != null
      error_message = "The verify permission needs its exact GET source ARN; an empty source would allow every path."
    }
  }
}

# Qualified permission for alias live, created with the live route (same rule as AllowDevaiMcpApiLive).
resource "aws_lambda_permission" "devai_mcp_verify_live" {
  count         = local.devai_mcp_verify_on == 1 && local.devai_mcp_live_on == 1 ? 1 : 0
  statement_id  = "AllowDevaiMcpVerifyLive"
  action        = "lambda:InvokeFunction"
  function_name = local.devai_mcp_fn_arn
  qualifier     = "live"
  principal     = "apigateway.amazonaws.com"
  source_arn    = local.devai_mcp_verify_source_arn

  lifecycle {
    precondition {
      condition     = local.devai_mcp_verify_source_arn != null
      error_message = "The verify permission needs its exact GET source ARN; an empty source would allow every path."
    }
  }
  depends_on = [aws_lambda_alias.devai_mcp_live, data.aws_lambda_alias.devai_mcp_live_exists]
}
