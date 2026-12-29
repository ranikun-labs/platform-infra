# DEV Lambda release storage (S3) and per-product release roles (RPL-647). Both switches are off by default: nothing is created.
# Storage first: release_roles_enabled needs artifact_bucket_enabled = true (precondition on the roles).
# Administrator local apply only. This root is NOT a CI plan or apply target.

variable "aws_account_id" {
  type        = string
  description = "12-digit DEV account ID. Supplied per run, never written in code."
  validation {
    condition     = can(regex("^[0-9]{12}$", var.aws_account_id))
    error_message = "Supply the 12-digit DEV account ID."
  }
}

variable "aws_region" {
  type        = string
  description = "Region of the DEV account. Same region as the Lambda functions."
  validation {
    condition     = can(regex("^[a-z]{2}(-gov)?-[a-z]+-[0-9]+$", var.aws_region)) && !startswith(var.aws_region, "us-gov-")
    error_message = "Supply a commercial AWS region."
  }
}

variable "artifact_bucket_enabled" {
  description = "Create the artifact bucket (versioning, public access block, SSE-S3, HTTPS only). Off by default. Once created, turning it off fails the plan (prevent_destroy)."
  type        = bool
  default     = false
}

variable "release_roles_enabled" {
  description = "Products that get a release role (dev-lambda-release-<product>). Add one product at a time. Needs artifact_bucket_enabled, job_workflow_ref, github_ids, and the product's route_targets entry where the product runs the route check. Its boundary (dev-boundary/dev-lambda-release-<product>) must already exist (release-boundaries)."
  type        = set(string)
  default     = []
  validation {
    condition     = length(setsubtract(var.release_roles_enabled, toset([for k, p in jsondecode(file("${path.module}/../../../config/dev-lambda-products.json")).products : k if try(p.dev_lambda_release, false)]))) == 0
    error_message = "release_roles_enabled may contain only: identity, devai-oauth, devai-mcp, document-hub."
  }
  validation {
    # The first term only makes this block refer to var.release_roles_enabled (Terraform requires it); it is always true.
    condition     = length(var.release_roles_enabled) >= 0 && length(distinct([for p in jsondecode(file("${path.module}/../../../config/dev-lambda-products.json")).products : p.function_name])) == length(keys(jsondecode(file("${path.module}/../../../config/dev-lambda-products.json")).products))
    error_message = "config/dev-lambda-products.json: two products share one function_name."
  }
}

variable "job_workflow_ref" {
  description = "Exact job_workflow_ref claim of the release workflow, pinned to a full 40-character commit SHA of ranikun-labs/platform-infra. Null is allowed only while no role is enabled."
  type        = string
  default     = null
  validation {
    condition     = var.job_workflow_ref == null ? true : can(regex("^ranikun-labs/platform-infra/\\.github/workflows/dev-lambda-release\\.yml@[0-9a-f]{40}$", var.job_workflow_ref))
    error_message = "job_workflow_ref must be ranikun-labs/platform-infra/.github/workflows/dev-lambda-release.yml@<40-character lowercase commit SHA>. No branch names or wildcards."
  }
}

# RPL-647 (C안): optional per-product override of job_workflow_ref. Raising the reusable workflow for one function must not
# change another function's role, so each product may name its own pinned ref. Empty = every product uses job_workflow_ref.
variable "job_workflow_ref_by_product" {
  description = "Optional product -> job_workflow_ref override (same format and 40-character SHA rule). Products not listed use job_workflow_ref."
  type        = map(string)
  default     = {}
  validation {
    condition     = length(setsubtract(keys(var.job_workflow_ref_by_product), toset([for k, p in jsondecode(file("${path.module}/../../../config/dev-lambda-products.json")).products : k if try(p.dev_lambda_release, false)]))) == 0
    error_message = "job_workflow_ref_by_product may contain only the four product keys."
  }
  validation {
    condition = alltrue([
      for v in values(var.job_workflow_ref_by_product) :
      can(regex("^ranikun-labs/platform-infra/\\.github/workflows/dev-lambda-release\\.yml@[0-9a-f]{40}$", v))
    ])
    error_message = "Each job_workflow_ref_by_product value must be ranikun-labs/platform-infra/.github/workflows/dev-lambda-release.yml@<40-character lowercase commit SHA>. No branch names or wildcards."
  }
}

# The boundary of each role is fixed by name: /dev-boundary/dev-lambda-release-<product>, created by environments/dev/release-boundaries
# (administrator apply, before this root). It is not a variable, so a role can only ever get its own product's ceiling.

# Immutable GitHub IDs in the subject (repo:<owner>@<owner_id>/<repo>@<repo_id>:environment:<name>), as this organization issues them.
# Read the values of each caller repository with .github/scripts/oidc_claim_diagnostics.py before enabling its role (runbook 7절).
# Empty for a product = its role cannot be enabled (precondition). The owner name is fixed in main.tf (ranikun-labs).
variable "github_ids" {
  description = "Per product: the numeric owner ID and repository ID of the caller repository. Required to enable that product's role."
  type = map(object({
    owner_id = string
    repo_id  = string
  }))
  default = {}
  validation {
    condition     = length(setsubtract(keys(var.github_ids), toset([for k, p in jsondecode(file("${path.module}/../../../config/dev-lambda-products.json")).products : k if try(p.dev_lambda_release, false)]))) == 0
    error_message = "github_ids may contain only the four product keys."
  }
  validation {
    condition     = alltrue([for g in values(var.github_ids) : can(regex("^[0-9]+$", g.owner_id)) && can(regex("^[0-9]+$", g.repo_id))])
    error_message = "owner_id and repo_id must be numeric GitHub IDs (no names, no wildcards)."
  }
}

variable "route_targets" {
  description = "Per route product (identity, devai-oauth, devai-mcp): the API ID behind its public domain and the exact integration IDs the route check reads. Required to enable that product's role. Values are not secrets."
  type = map(object({
    api_id          = string
    integration_ids = list(string)
  }))
  default = {}
  validation {
    condition     = length(setsubtract(keys(var.route_targets), toset([for k, p in jsondecode(file("${path.module}/../../../config/dev-lambda-products.json")).products : k if try(p.dev_lambda_release, false) && p.public_host != null]))) == 0
    error_message = "route_targets may contain only identity, devai-oauth, devai-mcp (document-hub has no public route check)."
  }
  validation {
    condition     = alltrue([for t in values(var.route_targets) : can(regex("^[a-z0-9]+$", t.api_id)) && alltrue([for i in t.integration_ids : can(regex("^[a-z0-9]+$", i))])])
    error_message = "api_id and every integration ID must be lowercase letters and digits only (no wildcard, no path)."
  }
}

variable "ssm_parameter_arns" {
  description = "Optional per product: the exact ARN of the one plain String parameter that holds the applied DB SHA. Absent = no SSM grant (the release then needs db_applied_sha as input)."
  type        = map(string)
  default     = {}
  validation {
    condition     = length(setsubtract(keys(var.ssm_parameter_arns), toset([for k, p in jsondecode(file("${path.module}/../../../config/dev-lambda-products.json")).products : k if try(p.dev_lambda_release, false)]))) == 0
    error_message = "ssm_parameter_arns may contain only the four product keys."
  }
  validation {
    condition     = alltrue([for a in values(var.ssm_parameter_arns) : can(regex("^arn:aws:ssm:[a-z0-9-]+:[0-9]{12}:parameter/[A-Za-z0-9_./-]+$", a))])
    error_message = "Each value must be one exact SSM parameter ARN (no wildcard)."
  }
}
