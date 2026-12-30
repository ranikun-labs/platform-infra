# One-time administrator bootstrap. Never applied by CI. See README.md.

variable "aws_region" {
  type    = string
  default = "ap-northeast-2"
}

variable "aws_account_id" {
  description = "12-digit DEV account ID."
  type        = string
  validation {
    condition     = can(regex("^[0-9]{12}$", var.aws_account_id))
    error_message = "aws_account_id must be a 12-digit DEV account ID."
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

# Immutable IDs for the ID-bearing OIDC subject. Observed repository metadata (owner 211108135, repository 1416285118),
# matching the shared-plan token recorded in environments/dev/release/README.md. Input only so a fork or rename fails
# validation instead of silently widening trust.
variable "github_repository_owner_id" {
  description = "Observed immutable GitHub owner ID of ranikun-labs."
  type        = string
  default     = "211108135"
  validation {
    condition     = can(regex("^[0-9]+$", var.github_repository_owner_id))
    error_message = "Supply the observed numeric GitHub repository owner ID."
  }
}

variable "github_repository_id" {
  description = "Observed immutable GitHub repository ID of ranikun-labs/platform-infra."
  type        = string
  default     = "1416285118"
  validation {
    condition     = can(regex("^[0-9]+$", var.github_repository_id))
    error_message = "Supply the observed numeric GitHub repository ID."
  }
}

variable "ci_role_name" {
  description = "The single DEV Terraform CI role (main-push plan, approved apply). Value for DEV_TERRAFORM_CI_ROLE_ARN."
  type        = string
  default     = "ranikun-dev-terraform-ci"
  validation {
    condition     = can(regex("^ranikun-dev-[a-z0-9-]+$", var.ci_role_name))
    error_message = "ci_role_name must start with ranikun-dev-."
  }
}

variable "manage_plan_prefix_lifecycle" {
  description = "Manage the state bucket's lifecycle configuration in this root. Off by default. Enabling it REPLACES the bucket's whole lifecycle configuration: check existing rules first (README)."
  type        = bool
  default     = false
}

variable "github_settings_role_name" {
  description = "OIDC role for the GitHub repo settings state (dev-github-settings environment). Value for the environment variable GH_SETTINGS_AWS_ROLE_ARN."
  type        = string
  default     = "ranikun-dev-github-settings-state"
  validation {
    condition     = can(regex("^ranikun-dev-[a-z0-9-]+$", var.github_settings_role_name))
    error_message = "github_settings_role_name must start with ranikun-dev-."
  }
}

variable "plan_role_name" {
  description = "DEV Terraform plan-only role (RPL-499): main-push plan job only. DEV only, never PROD. Value for DEV_PLAN_ROLE_ARN after the workflow switch."
  type        = string
  default     = "ranikun-dev-terraform-plan"
  validation {
    condition     = can(regex("^ranikun-dev-[a-z0-9-]+$", var.plan_role_name))
    error_message = "plan_role_name must start with ranikun-dev-."
  }
}

# Off by default (RPL-499 step 3). Turn on only after the plan jobs run with the plan role (DEV_PLAN_ROLE_ARN). Turning it on
# earlier makes the plan job fail with AssumeRole denied. See README "Plan-only role" for the order.
variable "plan_role_split_enabled" {
  description = "When true, the admin CI role trust drops the dev-plan subject, so the plan job can no longer get admin rights. Default false."
  type        = bool
  default     = false
}

# ---- RPL-400: oh-my-ai remote-harness Lambda pilot deploy role (moved from CloudFormation, DEC-085) -----------------------
variable "omai_deploy_role_name" {
  description = "Existing IAM role name of the oh-my-ai GitHub OIDC deploy role (CloudFormation-generated name, imported as is; never renamed). Its ARN is the oh-my-ai environment variable AWS_DEPLOY_ROLE_ARN."
  type        = string
  default     = "oh-my-ai-remote-harness-github-deploy-DeployRole-SQTaWcYCBqrm"
  validation {
    condition     = can(regex("^oh-my-ai-remote-harness-github-deploy-DeployRole-[A-Za-z0-9]+$", var.omai_deploy_role_name))
    error_message = "omai_deploy_role_name must be the existing CloudFormation-generated deploy role name."
  }
}

# Observed immutable GitHub repository ID of ranikun-labs/oh-my-ai (same value as the CloudFormation parameter GitHubOidcSubject).
variable "omai_github_repository_id" {
  description = "Observed immutable GitHub repository ID of ranikun-labs/oh-my-ai."
  type        = string
  default     = "1253020391"
  validation {
    condition     = can(regex("^[0-9]+$", var.omai_github_repository_id))
    error_message = "Supply the observed numeric GitHub repository ID."
  }
}

variable "omai_function_name" {
  description = "Lambda function name of the remote-harness pilot (same as lambda-pilot.sh --name)."
  type        = string
  default     = "ranikun-remote-harness-pilot"
  validation {
    condition     = can(regex("^[A-Za-z0-9][A-Za-z0-9-]{0,39}$", var.omai_function_name))
    error_message = "omai_function_name must match the Lambda pilot function name pattern."
  }
}

# RPL-393: oh-my-ai-fe main 배포 역할(Cloudflare 배포 토큰 읽기 전용). 기본 꺼짐: 켜기 전에는 역할·정책을 만들지 않는다.
variable "devai_web_deploy_enabled" {
  description = "Create the oh-my-ai-fe main deploy read role (RPL-393). Off by default: nothing is created. Needs devai_web_github_repository_id."
  type        = bool
  default     = false
}

variable "devai_web_deploy_role_name" {
  description = "IAM role name of the oh-my-ai-fe main deploy read role (RPL-393)."
  type        = string
  default     = "dev-devai-web-deploy"
  validation {
    condition     = can(regex("^dev-devai-web-[a-z0-9-]{1,40}$", var.devai_web_deploy_role_name))
    error_message = "devai_web_deploy_role_name must start with dev-devai-web- and use lowercase letters, digits or hyphens."
  }
}

# Not in code: the immutable repository ID is observed in GitHub and supplied per run. Required when the role is enabled.
variable "devai_web_github_repository_id" {
  description = "Observed immutable GitHub repository ID of ranikun-labs/oh-my-ai-fe. Required when devai_web_deploy_enabled is true."
  type        = string
  default     = null
  validation {
    condition     = var.devai_web_github_repository_id == null || can(regex("^[0-9]+$", var.devai_web_github_repository_id))
    error_message = "Supply the numeric GitHub repository ID of oh-my-ai-fe or leave it null."
  }
}
