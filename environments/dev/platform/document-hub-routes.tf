# Document hub web routes (RPL-633) on the existing DevAI HTTP API (devai-api-domains.tf). Off by default: nothing is created.
#
# Eleven exact routes and one exact OPTIONS route per path, all to the web alias of the document hub Lambda. No {proxy+}, no ANY, no
# $default, no authorizer: the hub checks the login token itself. The mcp alias and the bare function get no route and no permission.
# CORS: the API has no cors_configuration on purpose (see devai-api-domains.tf), so the hub answers the preflight and its CORS headers.
# Throttling: the default_route_settings of the API's stage apply to each of these routes, like every other route of that API.
# The function and its alias live in the document-hub root and must exist before this switch is turned on.

variable "document_hub_web_routes_enabled" {
  description = "Public document hub web routes on the DevAI API (RPL-633). Off by default. Needs devai_api_domains_enabled and the existing web alias of the document hub Lambda; without the DevAI API nothing is created."
  type        = bool
  default     = false
}

locals {
  document_hub_routes_on = var.devai_api_domains_enabled && var.document_hub_web_routes_enabled
  document_hub_base_path = "/api/v1/document-hub"
  # The name is fixed in the document-hub root.
  document_hub_function_arn = "arn:aws:lambda:${var.aws_region}:${var.aws_account_id}:function:${local.platform_table_env}-platform-document-hub"

  # Path id -> path. Same paths as DocumentHubController in platform-services.
  document_hub_paths = {
    Categories = "${local.document_hub_base_path}/categories"
    Category   = "${local.document_hub_base_path}/categories/{categoryId}"
    Documents  = "${local.document_hub_base_path}/documents"
    Document   = "${local.document_hub_base_path}/documents/{documentId}"
    Download   = "${local.document_hub_base_path}/documents/{documentId}/download"
    Usage      = "${local.document_hub_base_path}/usage"
  }
  document_hub_methods = {
    Categories = ["GET", "POST"]
    Category   = ["PATCH", "DELETE"]
    Documents  = ["GET", "POST"]
    Document   = ["GET", "PATCH", "DELETE"]
    Download   = ["GET"]
    Usage      = ["GET"]
  }
  # Route id (also the permission statement id suffix) -> method and path. OPTIONS is added once per path.
  document_hub_routes = merge([
    for id, path in local.document_hub_paths : {
      for method in concat(local.document_hub_methods[id], ["OPTIONS"]) : "${title(lower(method))}${id}" => { method = method, path = path }
    }
  ]...)
  document_hub_routes_active = { for id, route in local.document_hub_routes : id => route if local.document_hub_routes_on }

  # Part of the source ARN after the API: any stage, this method, this path. A path parameter is matched by its literal {name},
  # which is how an HTTP API names the resource.
  document_hub_source_suffixes = { for id, route in local.document_hub_routes : id => "/*/${route.method}${route.path}" }
}

# Payload 1.0: the hub uses the AwsProxyRequest handler, like the Identity Lambda.
resource "aws_apigatewayv2_integration" "document_hub" {
  count                  = local.document_hub_routes_on ? 1 : 0
  api_id                 = aws_apigatewayv2_api.devai[0].id
  integration_type       = "AWS_PROXY"
  integration_method     = "POST"
  integration_uri        = format(local.devai_lambda_invoke_uri, "${local.document_hub_function_arn}:web")
  payload_format_version = "1.0"
  timeout_milliseconds   = 29000
}

resource "aws_apigatewayv2_route" "document_hub" {
  for_each  = local.document_hub_routes_active
  api_id    = aws_apigatewayv2_api.devai[0].id
  route_key = "${each.value.method} ${each.value.path}"
  target    = "integrations/${aws_apigatewayv2_integration.document_hub[0].id}"
}

# One permission per route, on the web alias only.
resource "aws_lambda_permission" "document_hub" {
  for_each      = local.document_hub_routes_active
  statement_id  = "AllowDevaiApiDocumentHub${each.key}"
  action        = "lambda:InvokeFunction"
  function_name = local.document_hub_function_arn
  qualifier     = "web"
  principal     = "apigateway.amazonaws.com"
  source_arn    = "${aws_apigatewayv2_api.devai[0].execution_arn}${local.document_hub_source_suffixes[each.key]}"
}

# RPL-633 web origin. The one allowed browser origin of the web routes. It must match PLATFORM_DOCUMENT_HUB_CORS_ALLOWED_ORIGINS in
# environments/dev/document-hub (the function answers CORS; the API has no cors_configuration). Empty is allowed only while the
# web routes are off.
variable "document_hub_web_cors_origin" {
  description = "The exact https origin the web routes accept (RPL-633). Required while document_hub_web_routes_enabled is true. Must equal the document hub's PLATFORM_DOCUMENT_HUB_CORS_ALLOWED_ORIGINS."
  type        = string
  default     = ""
  nullable    = false
}

locals {
  document_hub_web_approved_origin = "https://devai.ranikunlabs.com"
}

# Plan-time guard. It exists only while the web routes are on, so the off plan is unchanged. Empty, a wildcard, http, a
# trailing slash, several addresses or any other value refuse the plan. The value is a public web address.
resource "terraform_data" "document_hub_web_origin" {
  count = local.document_hub_routes_on ? 1 : 0
  input = var.document_hub_web_cors_origin

  lifecycle {
    precondition {
      condition     = var.document_hub_web_cors_origin == local.document_hub_web_approved_origin
      error_message = "The document hub web routes need document_hub_web_cors_origin to be exactly the approved https origin (no wildcard, no http, no trailing slash, one address only). Set it, then plan again."
    }
  }
}
