# Bootstrap root: Finance permission boundaries and the infra apply role. Applied once by an administrator with its own
# state key (dev/finance-bootstrap). The Finance infra root (dev/finance) must NOT contain these resources, so the
# apply role cannot change its own trust or its boundaries. Nothing is created while enabled = false.

variable "enabled" {
  description = "Create the boundaries and the apply role. Off by default. Owner approval is required before an administrator sets it to true."
  type        = bool
  default     = false
}

variable "region" {
  type    = string
  default = "ap-northeast-2"
}

variable "aws_account_id" {
  type = string
  validation {
    condition     = can(regex("^[0-9]{12}$", var.aws_account_id))
    error_message = "Supply a 12-digit AWS account ID."
  }
}

variable "shared" {
  description = "Shared-root outputs used to pin resource ARNs (cluster, VPC, Cloud Map namespace)."
  type = object({
    vpc_id       = string
    cluster_arn  = string
    namespace_id = string
  })
}

variable "finance_ecr_repository_arn" {
  description = "Finance API image repository (the execution boundary allows pulls from this repository only)."
  type        = string
  validation {
    condition     = can(regex("^arn:aws:ecr:[^:]+:[0-9]{12}:repository/.+$", var.finance_ecr_repository_arn))
    error_message = "finance_ecr_repository_arn must be an ECR repository ARN."
  }
}

variable "execution_secret_arns" {
  description = "Exact Secrets Manager ARNs the Finance execution role may read (no wildcards). Empty keeps the boundary closed; Owner fills it from the reviewed runtime secrets."
  type        = set(string)
  default     = []
  validation {
    condition     = alltrue([for a in var.execution_secret_arns : can(regex("^arn:aws:secretsmanager:[^:*]+:[0-9]{12}:secret:[^*]+$", a))])
    error_message = "Each execution secret must be an exact Secrets Manager secret ARN without wildcards."
  }
}


variable "github_oidc_provider_arn" {
  description = "The account's existing GitHub OIDC provider. Must match exactly."
  type        = string
  validation {
    condition     = var.github_oidc_provider_arn == "arn:aws:iam::${var.aws_account_id}:oidc-provider/token.actions.githubusercontent.com"
    error_message = "github_oidc_provider_arn must be the account's token.actions.githubusercontent.com provider."
  }
}

variable "apply_oidc_subject" {
  description = "Exact immutable GitHub OIDC subject of the apply environment, in the live immutable form: repo:<owner>@<owner-id>/<repo>@<repo-id>:environment:<name>."
  type        = string
  validation {
    condition     = can(regex("^repo:[A-Za-z0-9_.-]+@[0-9]+/[A-Za-z0-9_.-]+@[0-9]+:environment:[A-Za-z0-9_.-]+$", var.apply_oidc_subject))
    error_message = "apply_oidc_subject must use the immutable form repo:<owner>@<owner-id>/<repo>@<repo-id>:environment:<name>. Name-only subjects and wildcards are rejected."
  }
}

variable "execution_ssm_parameter_arns" {
  description = "Exact SSM parameter ARNs the Finance execution role may read with ssm:GetParameters (RPL-636). Empty keeps the boundary unchanged. Only ranikun/dev/finance/<key> and ranikun/dev/shared/<key> in this account and region. Adding names is an IAM change: Owner approval required."
  type        = set(string)
  default     = []
  validation {
    condition     = alltrue([for a in var.execution_ssm_parameter_arns : can(regex("^arn:aws:ssm:[a-z0-9-]+:[0-9]{12}:parameter/ranikun/dev/(finance|shared)/[A-Za-z0-9_.-]+(/[A-Za-z0-9_.-]+)*$", a)) && !strcontains(a, "..")])
    error_message = "Each execution SSM parameter must be an exact parameter ARN under ranikun/dev/finance/ or ranikun/dev/shared/ (no wildcards, no .., no other service or environment)."
  }
}
