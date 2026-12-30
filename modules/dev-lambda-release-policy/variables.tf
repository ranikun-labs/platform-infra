variable "product" {
  description = "Product key: identity, devai-oauth, devai-mcp or document-hub. A key not in main.tf fails the plan."
  type        = string
}

variable "aws_account_id" {
  type = string
  validation {
    condition     = can(regex("^[0-9]{12}$", var.aws_account_id))
    error_message = "Supply the 12-digit DEV account ID."
  }
}

variable "aws_region" {
  type = string
}

variable "bucket_name" {
  description = "Artifact bucket name (ranikun-dev-lambda-artifacts-<account>)."
  type        = string
}

variable "api_id" {
  description = "API ID of the public domain (identity, devai-oauth, devai-mcp). Empty = no route check scope; the caller must refuse to enable the role then."
  type        = string
  default     = ""
  validation {
    condition     = var.api_id == "" || can(regex("^[a-z0-9]+$", var.api_id))
    error_message = "api_id must be the API ID only: lowercase letters and digits."
  }
}

variable "integration_ids" {
  description = "Exact integration IDs of that API that the route check reads. A route to an integration not listed here fails closed."
  type        = list(string)
  default     = []
  validation {
    condition     = alltrue([for i in var.integration_ids : can(regex("^[a-z0-9]+$", i))])
    error_message = "Each integration ID must be lowercase letters and digits."
  }
}

variable "ssm_parameter_arn" {
  description = "Exact ARN of the one plain String parameter that holds the applied DB SHA, or null. Null = no SSM grant."
  type        = string
  default     = null
  validation {
    condition     = var.ssm_parameter_arn == null ? true : can(regex("^arn:aws:ssm:[a-z0-9-]+:[0-9]{12}:parameter/[A-Za-z0-9_./-]+$", var.ssm_parameter_arn))
    error_message = "ssm_parameter_arn must be one exact parameter ARN (no wildcard)."
  }
}

variable "invoke_web_alias" {
  description = "document-hub only (RPL-647). Default false. true adds lambda:InvokeFunction on the web alias ARN only, for the unauthenticated 401 check after the switch. Any other product with true is refused at plan. The permissions boundary (release-boundaries) must get the same value, or it blocks this grant."
  type        = bool
  default     = false
}

variable "products" {
  description = "Release products from config/dev-lambda-products.json (dev_lambda_release = true), passed by the root. A product key not in this map fails the plan."
  type = map(object({
    function_name         = string
    aliases               = list(string)
    public_host           = optional(string)
    alias_by_function_arn = optional(bool, false)
  }))
}
