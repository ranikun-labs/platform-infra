# One policy document per product for the DEV Lambda release (RPL-647). Used by BOTH the release role (environments/dev/release-iam)
# and its permissions boundary (environments/dev/release-boundaries), so the boundary and the role can never drift apart.
# Action list = what scripts/dev-lambda-release/*.sh calls (checked by environments/dev/release-iam/tests).
# Read-only version-number reads (GetFunction, GetFunctionConfiguration) also cover the function's own ":*" qualifiers.
# Writes (UpdateFunctionCode, PublishVersion, UpdateAlias, PutObject) use exact resources only. No delete action.

locals {
  # Function and aliases from scripts/dev-lambda-release/lib.sh resolve_product. route_domain = the public domain the script checks.
  products = {
    identity = {
      function              = "ranikun-platform-dev-identity"
      aliases               = ["live"]
      route_domain          = "api.devai.ranikunlabs.com"
      alias_by_function_arn = false # identity's function also holds document-hub's alias (12.7): never the wider grant.
    }
    devai-oauth = {
      function              = "dev-platform-oauth"
      aliases               = ["live"]
      route_domain          = "oauth.devai.ranikunlabs.com"
      alias_by_function_arn = false
    }
    devai-mcp = {
      function              = "dev-platform-mcp-resource"
      aliases               = ["live"]
      route_domain          = "mcp.devai.ranikunlabs.com"
      alias_by_function_arn = false
    }
    # RPL-633: GetAlias and UpdateAlias take the alias NAME. AWS reference material lists the function as the target, so an
    # alias-only grant may be refused (not confirmed against real AWS). Only the hub gets the function ARN added (its alias
    # ARNs stay). Only the hub: other products keep the alias ARNs alone. Review this value again before a new alias is
    # created on the hub.
    document-hub = {
      function              = "dev-platform-document-hub"
      aliases               = ["web", "mcp"]
      route_domain          = null
      alias_by_function_arn = true
    }
  }

  p          = local.products[var.product]
  fn_arn     = "arn:aws:lambda:${var.aws_region}:${var.aws_account_id}:function:${local.p.function}"
  alias_arns = [for a in local.p.aliases : "${local.fn_arn}:${a}"]

  # Resource list for GetAlias/UpdateAlias. Other products: exactly the alias ARNs as before (policy JSON unchanged).
  alias_resources = local.p.alias_by_function_arn ? concat(local.alias_arns, [local.fn_arn]) : local.alias_arns

  bucket_arn = "arn:aws:s3:::${var.bucket_name}"
  prefix_arn = "${local.bucket_arn}/dev-lambda/${var.product}/*"

  # The route check runs for the three products that have a public domain. Its API ID comes from a variable and is checked by format.
  route_on = local.p.route_domain != null && var.api_id != ""
  api_arn  = "arn:aws:apigateway:${var.aws_region}::/apis/${var.api_id}"

  statements = concat(
    [
      {
        Sid      = "LambdaReadVersionsAndState"
        Effect   = "Allow"
        Action   = ["lambda:GetFunction", "lambda:GetFunctionConfiguration"]
        Resource = [local.fn_arn, "${local.fn_arn}:*"]
      },
      {
        Sid      = "LambdaUpdateCodeAndPublish"
        Effect   = "Allow"
        Action   = ["lambda:UpdateFunctionCode", "lambda:PublishVersion"]
        Resource = [local.fn_arn]
      },
      {
        # Only this product's release aliases. identity's document-hub alias is never listed (12.7).
        Sid      = "LambdaMoveOwnAliases"
        Effect   = "Allow"
        Action   = ["lambda:GetAlias", "lambda:UpdateAlias"]
        Resource = local.alias_resources
      },
      {
        Sid      = "ArtifactWriteOwnPrefix"
        Effect   = "Allow"
        Action   = ["s3:PutObject"]
        Resource = [local.prefix_arn]
      },
      {
        Sid      = "ArtifactReadOwnPrefix"
        Effect   = "Allow"
        Action   = ["s3:GetObject", "s3:GetObjectVersion"]
        Resource = [local.prefix_arn]
      },
      {
        # head-object on a missing key needs ListBucket to answer 404 instead of 403. Listing is limited to this prefix.
        Sid      = "ArtifactListOwnPrefix"
        Effect   = "Allow"
        Action   = ["s3:ListBucket"]
        Resource = [local.bucket_arn]
        # StringLikeIfExists: a HeadObject request carries no s3:prefix. With a plain StringLike the missing key would answer 403,
        # not 404, and the first upload would fail. The trade-off: a list call WITHOUT a prefix (not made by the scripts) can list
        # key names of the bucket (hash names of other products). Reading content stays on the own prefix (GetObject resource).
        Condition = { StringLikeIfExists = { "s3:prefix" = ["dev-lambda/${var.product}/*"] } }
      },
    ],
    var.invoke_web_alias ? [
      {
        # RPL-647: the post-switch check calls the web alias once (unauthenticated, expects 401 UNAUTHENTICATED).
        # Exact alias ARN only. Not the version number and not mcp: the check proves nothing about mcp.
        Sid      = "InvokeWebAliasAuthCheck"
        Effect   = "Allow"
        Action   = ["lambda:InvokeFunction"]
        Resource = ["${local.fn_arn}:web"]
      },
    ] : [],
    local.route_on ? [
      {
        # apigatewayv2 get-api-mappings (domain), get-routes (API), get-integration (exact integration IDs only).
        Sid    = "PublicRouteCheckRead"
        Effect = "Allow"
        Action = ["apigateway:GET"]
        Resource = concat(
          ["arn:aws:apigateway:${var.aws_region}::/domainnames/${local.p.route_domain}/apimappings", "${local.api_arn}/routes"],
          [for i in var.integration_ids : "${local.api_arn}/integrations/${i}"],
        )
      },
      {
        # The route check refuses a function URL without a qualifier. Read only, on this function.
        Sid      = "FunctionUrlConfigRead"
        Effect   = "Allow"
        Action   = ["lambda:GetFunctionUrlConfig"]
        Resource = [local.fn_arn]
      },
    ] : [],
    var.ssm_parameter_arn == null ? [] : [
      {
        # DB applied-SHA parameter, only when the release input names it. Read without decryption: must be a plain String parameter.
        Sid      = "DbAppliedShaRead"
        Effect   = "Allow"
        Action   = ["ssm:GetParameter"]
        Resource = [var.ssm_parameter_arn]
      },
    ],
  )

  policy_json = jsonencode({
    Version   = "2012-10-17"
    Statement = local.statements
  })
}
