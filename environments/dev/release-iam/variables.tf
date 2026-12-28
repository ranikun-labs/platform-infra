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
  description = "Products that get a release role (dev-lambda-release-<product>). Add one product at a time. Needs artifact_bucket_enabled, job_workflow_ref and permissions_boundary_arn."
  type        = set(string)
  default     = []
  validation {
    condition     = length(setsubtract(var.release_roles_enabled, toset(["identity", "devai-oauth", "devai-mcp", "document-hub"]))) == 0
    error_message = "release_roles_enabled may contain only: identity, devai-oauth, devai-mcp, document-hub."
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

variable "permissions_boundary_arn" {
  description = "Exact policy/dev-boundary/<name> ARN that caps each release role. Required to enable a role. The boundary is created by the administrator path, never here."
  type        = string
  default     = null
  validation {
    condition     = var.permissions_boundary_arn == null ? true : can(regex("^arn:aws:iam::[0-9]{12}:policy/dev-boundary/[A-Za-z0-9+=,.@_-]+$", var.permissions_boundary_arn))
    error_message = "permissions_boundary_arn must be an exact policy/dev-boundary/<name> ARN (no wildcards)."
  }
}
