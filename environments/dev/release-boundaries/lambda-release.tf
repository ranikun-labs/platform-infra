# ---- DEV Lambda release permission boundaries (RPL-647, default off). One per product: /dev-boundary/dev-lambda-release-<product>.
# The release role in environments/dev/release-iam uses exactly this name as its boundary, and its policy comes from the same
# module (modules/dev-lambda-release-policy), so the boundary cannot be looser or narrower than the role by construction.
# Inputs below must match environments/dev/release-iam (route_targets, ssm_parameter_arns). Change both together.
# Administrator local apply only. Apply this root BEFORE release-iam (the role needs its boundary to exist).

variable "lambda_release_boundaries_enabled" {
  description = "Products that get a release boundary (RPL-647). Empty creates nothing. Once created, removing a product fails the plan (prevent_destroy)."
  type        = set(string)
  default     = []
  validation {
    condition     = length(setsubtract(var.lambda_release_boundaries_enabled, toset([for k, p in jsondecode(file("${path.module}/../../../config/dev-lambda-products.json")).products : k if try(p.dev_lambda_release, false)]))) == 0
    error_message = "lambda_release_boundaries_enabled may contain only: identity, devai-oauth, devai-mcp, document-hub."
  }
}

variable "release_route_targets" {
  description = "Same as release-iam route_targets: API ID and exact integration IDs per route product. Must match release-iam."
  type = map(object({
    api_id          = string
    integration_ids = list(string)
  }))
  default = {}
  validation {
    condition     = length(setsubtract(keys(var.release_route_targets), toset([for k, p in jsondecode(file("${path.module}/../../../config/dev-lambda-products.json")).products : k if try(p.dev_lambda_release, false) && p.public_host != null]))) == 0
    error_message = "release_route_targets may contain only identity, devai-oauth, devai-mcp."
  }
  validation {
    condition     = alltrue([for t in values(var.release_route_targets) : can(regex("^[a-z0-9]+$", t.api_id)) && alltrue([for i in t.integration_ids : can(regex("^[a-z0-9]+$", i))])])
    error_message = "api_id and every integration ID must be lowercase letters and digits only."
  }
}

variable "release_ssm_parameter_arns" {
  description = "Same as release-iam ssm_parameter_arns. Must match release-iam."
  type        = map(string)
  default     = {}
  validation {
    condition     = alltrue([for a in values(var.release_ssm_parameter_arns) : can(regex("^arn:aws:ssm:[a-z0-9-]+:[0-9]{12}:parameter/[A-Za-z0-9_./-]+$", a))])
    error_message = "Each value must be one exact SSM parameter ARN (no wildcard)."
  }
}

# RPL-647 Owner gate, default false. Must equal environments/dev/release-iam document_hub_invoke_web_alias. true widens this
# boundary for document-hub only (web alias InvokeFunction). Order: turn ON here first, then release-iam. Turn OFF in reverse.
variable "document_hub_invoke_web_alias" {
  description = "RPL-647 Owner gate. Same value as release-iam. true adds the document-hub web-alias InvokeFunction to the boundary. Keep false until approved."
  type        = bool
  default     = false
}

# RPL-647 single list: only products with dev_lambda_release = true get a boundary (config/dev-lambda-products.json).
locals {
  release_catalog = { for k, p in jsondecode(file("${path.module}/../../../config/dev-lambda-products.json")).products : k => p if try(p.dev_lambda_release, false) }
}

module "lambda_release_policy" {
  source   = "../../../modules/dev-lambda-release-policy"
  for_each = var.lambda_release_boundaries_enabled

  product           = each.key
  products          = local.release_catalog
  aws_account_id    = var.aws_account_id
  aws_region        = var.aws_region
  bucket_name       = "ranikun-dev-lambda-artifacts-${var.aws_account_id}"
  api_id            = try(var.release_route_targets[each.key].api_id, "")
  integration_ids   = try(var.release_route_targets[each.key].integration_ids, [])
  ssm_parameter_arn = lookup(var.release_ssm_parameter_arns, each.key, null)
  invoke_web_alias  = each.key == "document-hub" && var.document_hub_invoke_web_alias
}

resource "aws_iam_policy" "lambda_release" {
  for_each = var.lambda_release_boundaries_enabled
  name     = "dev-lambda-release-${each.key}"
  path     = "/dev-boundary/"
  policy   = module.lambda_release_policy[each.key].policy_json

  lifecycle {
    prevent_destroy = true
  }
}

output "lambda_release_boundary_arns" {
  description = "ARN per product of /dev-boundary/dev-lambda-release-<product>. The release-iam role uses this exact name; it is not an input there. Empty while the switch is empty."
  value       = { for product, policy in aws_iam_policy.lambda_release : product => policy.arn }
}
