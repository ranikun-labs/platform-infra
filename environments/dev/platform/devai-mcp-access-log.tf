# RPL-450: access log for the MCP HTTP API only (off by default). Purpose: measure how often the MCP per-request limit
# answers 429. The OAuth and document-hub APIs are not touched.
#
# Recorded fields are fixed: request time, status, route key, integration status and response latency.
# Not recorded: IP, account, token, query string, real path, User-Agent, requestId, identity, authorizer data.
# 429 counts come from Logs Insights (docs/runbooks/dev-devai-mcp-access-log.md), not a metric filter: a filter would
# create a billed custom metric. Off: no log group and no change on the stage (the stage attribute is an empty block list).

variable "devai_mcp_access_log_enabled" {
  description = "Access log for the MCP HTTP API (RPL-450). Default false: no log group and no stage change. Needs devai_mcp_domains_enabled. Field set is fixed in this file and checked by tests/devai-mcp-access-log.tftest.hcl."
  type        = bool
  default     = false
  nullable    = false
}

locals {
  devai_mcp_access_on = var.devai_mcp_domains_enabled && var.devai_mcp_access_log_enabled ? 1 : 0

  # Fixed field set. Adding any other $context variable is a privacy change: update the runbook and the tests together.
  devai_mcp_access_format = jsonencode({
    requestTime       = "$context.requestTime"
    status            = "$context.status"
    routeKey          = "$context.routeKey"
    integrationStatus = "$context.integrationStatus"
    responseLatency   = "$context.responseLatency"
  })
}

# Name follows the AWS convention /aws/apigateway/<API name>; the API name is <name_prefix>-devai-mcp-domains.
# 14 days is the DEV retention used by this root's other log groups. Created by Terraform, not by the service.
resource "aws_cloudwatch_log_group" "devai_mcp_access" {
  count             = local.devai_mcp_access_on
  name              = "/aws/apigateway/${var.name_prefix}-devai-mcp-domains"
  retention_in_days = 14
  tags              = var.tags
}
