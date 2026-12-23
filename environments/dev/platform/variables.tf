variable "aws_region" { type = string }
variable "aws_account_id" {
  type = string
  validation {
    condition     = can(regex("^[0-9]{12}$", var.aws_account_id))
    error_message = "aws_account_id must be a 12-digit DEV account ID."
  }
}
variable "name_prefix" {
  type = string
  validation {
    condition     = can(regex("(^|-)dev(-|$)", var.name_prefix))
    error_message = "name_prefix must contain a hyphen-delimited dev segment."
  }
}
variable "vpc_id" { type = string }
variable "public_subnet_ids" { type = list(string) }
variable "private_subnet_ids" { type = list(string) }
variable "cluster_arn" { type = string }
variable "namespace_id" { type = string }
variable "certificate_arn" {
  type        = string
  description = "Issued ACM certificate in the ALB region."
  default     = null
  validation {
    condition     = !var.enable_alb || (var.certificate_arn == null ? false : can(regex("^arn:aws:acm:", var.certificate_arn)))
    error_message = "An ACM certificate ARN is required when ALB is enabled."
  }
}
variable "alb_ingress_cidrs" {
  type        = list(string)
  description = "Approved IPv4 sources for HTTPS; restrict to the verified edge where possible."
  default     = []
  validation {
    condition     = !var.enable_alb || length(var.alb_ingress_cidrs) > 0
    error_message = "ALB requires at least one approved ingress CIDR."
  }
}
variable "namespace_name" {
  type        = string
  description = "Private Cloud Map namespace name matching namespace_id."
}
variable "gateway_first_task_definition_arn" {
  type        = string
  default     = null
  description = "Optional previously registered Gateway revision; null uses the managed baseline. Releases own later revisions."
}
variable "core_first_task_definition_arn" {
  type        = string
  default     = null
  description = "Optional previously registered Core revision; null uses the managed baseline. Releases own later revisions."
}
variable "gateway_desired_count" {
  type    = number
  default = 0
  validation {
    condition     = var.gateway_desired_count >= 0 && floor(var.gateway_desired_count) == var.gateway_desired_count
    error_message = "Desired count must be a non-negative integer."
  }
}
variable "core_desired_count" {
  type    = number
  default = 0
  validation {
    condition     = var.core_desired_count >= 0 && floor(var.core_desired_count) == var.core_desired_count
    error_message = "Desired count must be a non-negative integer."
  }
}
variable "tags" {
  type    = map(string)
  default = {}
}

variable "enable_alb" {
  type    = bool
  default = true
}
variable "workload_public_ip" {
  type    = bool
  default = false
}

# DEV-only dual-auth opt-in: one Core serving Carelog auth and Finance reference auth together. Off by default, so the
# baseline Core/Gateway environment is unchanged. Values are secret ARNs or origins only; never secret values.
variable "carelog_enrollment_origin" {
  type        = string
  default     = null
  description = "Private HTTPS origin of DEV Carelog's enrollment listener (TLS sidecar, port 8443): scheme, host and port only, no path. Core appends /api/v1/... itself. Core rejects non-loopback http for enrollment (platform-services f9adfd3), so https is required. Required when dev_dual_auth.enabled."
  validation {
    condition     = var.carelog_enrollment_origin == null || can(regex("^https://[^/?#@ ]+$", var.carelog_enrollment_origin))
    error_message = "carelog_enrollment_origin must be an https origin without a path, query, fragment or userinfo."
  }
  validation {
    condition     = !var.dev_dual_auth.enabled || var.carelog_enrollment_origin != null
    error_message = "carelog_enrollment_origin is required when dev_dual_auth.enabled is true."
  }
  validation {
    condition     = try(endswith(var.carelog_enrollment_origin, ".${var.namespace_name}:8443"), var.carelog_enrollment_origin == null)
    error_message = "carelog_enrollment_origin must be <service_name>.<namespace_name>:8443, the Carelog output carelog_private_https_origin (same namespace as namespace_name)."
  }
}

variable "carelog_claims_origin" {
  type        = string
  default     = null
  description = "Private HTTPS origin of DEV Carelog for Core product claims: the same TLS listener (port 8443) as enrollment, which serves enrollment PUT and claims GET only. Scheme, host and port only. Required when dev_dual_auth.enabled."
  validation {
    condition     = try(endswith(var.carelog_claims_origin, ".${var.namespace_name}:8443"), var.carelog_claims_origin == null)
    error_message = "carelog_claims_origin must be <service_name>.<namespace_name>:8443, the Carelog output carelog_private_https_origin (same namespace as namespace_name)."
  }
  validation {
    condition     = var.carelog_claims_origin == null || can(regex("^https://[^/?#@ ]+$", var.carelog_claims_origin))
    error_message = "carelog_claims_origin must be an https origin without a path, query, fragment or userinfo."
  }
  validation {
    condition     = !var.dev_dual_auth.enabled || var.carelog_claims_origin != null
    error_message = "carelog_claims_origin is required when dev_dual_auth.enabled is true."
  }
}

# Gateway CORS allow-list for the public Carelog registration route (platform.gateway.carelog-registration-allowed-origins).
# Exact https origins of the Carelog frontend only: no wildcard, path, query, fragment, userinfo or trailing slash. Not a secret.
# Takes effect only through the dev_dual_auth Gateway env, so it is rejected when dual-auth is off (it would be a silent no-op).
variable "carelog_registration_allowed_origins" {
  type        = list(string)
  default     = []
  description = "Exact https origins of the DEV Carelog frontend allowed to call the Gateway registration route (CORS). Empty denies all cross-origin registration. Requires dev_dual_auth.enabled."
  validation {
    condition = alltrue([for o in var.carelog_registration_allowed_origins :
      can(regex("^https://[a-z0-9]([a-z0-9-]*[a-z0-9])?(\\.[a-z0-9]([a-z0-9-]*[a-z0-9])?)*(:[0-9]{1,5})?$", o)) &&
      try(tonumber(regexall(":([0-9]+)$", o)[0][0]) >= 1 && tonumber(regexall(":([0-9]+)$", o)[0][0]) <= 65535, true)
    ])
    error_message = "carelog_registration_allowed_origins entries must be exact https origins: scheme and host, optional port in 1-65535, no path, query, fragment, userinfo, wildcard or trailing slash."
  }
  validation {
    condition     = length(var.carelog_registration_allowed_origins) == 0 || var.dev_dual_auth.enabled
    error_message = "carelog_registration_allowed_origins only applies through dev_dual_auth; enable dev_dual_auth or leave it empty."
  }
}

# RPL-537: exact https origin of the DevAI frontend (CORS and consent). Empty (default) sets nothing.
# Used by Core (DEV_AI_FE_ORIGIN) and Gateway (PLATFORM_GATEWAY_DEV_AI_CORS_ALLOWED_ORIGIN) through dev_dual_auth only.
# The beta Lambda BETA_ALLOWED_ORIGINS is NOT set here; it must equal this value and is set by the deploy script (see README).
variable "devai_fe_origin" {
  type        = string
  default     = ""
  description = "Exact https origin of the DevAI frontend (for example https://devai.example.com). Empty sets no DEV_AI_FE_ORIGIN. Requires dev_dual_auth.enabled."
  validation {
    condition = var.devai_fe_origin == "" || (
      can(regex("^https://[a-z0-9]([a-z0-9-]*[a-z0-9])?(\\.[a-z0-9]([a-z0-9-]*[a-z0-9])?)*(:[0-9]{1,5})?$", var.devai_fe_origin)) &&
      try(tonumber(regexall(":([0-9]+)$", var.devai_fe_origin)[0][0]) >= 1 && tonumber(regexall(":([0-9]+)$", var.devai_fe_origin)[0][0]) <= 65535, true)
    )
    error_message = "devai_fe_origin must be empty or an exact https origin: scheme and host, optional port in 1-65535, no path, query, fragment, userinfo, wildcard or trailing slash."
  }
  validation {
    condition     = var.devai_fe_origin == "" || var.dev_dual_auth.enabled
    error_message = "devai_fe_origin only applies through dev_dual_auth; enable dev_dual_auth or leave it empty."
  }
}

# Core trust for the Carelog enrollment CA. The init image is built FROM the exact Core image digest with the PUBLIC CA
# bundle baked in. It writes a derived truststore (Core default cacerts plus the CA) to the task volume, which Core reads
# read-only through JAVA_TOOL_OPTIONS. Public material only; never a secret.
variable "core_truststore" {
  type = object({
    trust_init_image   = string # repo@sha256:<64 hex>
    ecr_repository_arn = string
  })
  default     = null
  description = "Core trust-init image (digest pinned, built FROM the Core image digest) and its ECR repository. Required when dev_dual_auth.enabled."
  validation {
    condition = var.core_truststore == null || (
      can(regex("^[0-9]{12}\\.dkr\\.ecr\\.[a-z0-9-]+\\.amazonaws\\.com/[a-z0-9._/-]+@sha256:[0-9a-f]{64}$", var.core_truststore.trust_init_image)) &&
      can(regex("^arn:aws:ecr:[a-z0-9-]+:[0-9]{12}:repository/[a-z0-9._/-]+$", var.core_truststore.ecr_repository_arn))
    )
    error_message = "core_truststore needs a digest-pinned private ECR image and an ECR repository ARN."
  }
  validation {
    condition     = !var.dev_dual_auth.enabled || var.core_truststore != null
    error_message = "core_truststore is required when dev_dual_auth.enabled is true; Core must trust the Carelog enrollment CA."
  }
}

variable "dev_dual_auth" {
  type = object({
    enabled = bool
    # Same secret for Core's signing key and Gateway's verification key.
    jwt_signing_key_secret_arn = optional(string)
    # Gateway caller secret. The Finance receiver must reference this same secret (finance root dev_trusted_context).
    finance_trusted_context_secret_arn = optional(string)
    # Must equal Carelog's enrollment credential (Carelog side: CARELOG_IDENTITY_ENROLLMENT_SERVICE_SECRET).
    carelog_enrollment_secret_arn = optional(string)
    # Must equal Carelog's internal identity claims secret (Carelog side: CARELOG_INTERNAL_IDENTITY_CLAIMS_SERVICE_SECRET).
    product_claims_secret_arn = optional(string)
    finance_service_name      = optional(string, "ranikun-finance-dev-api")
    finance_container_port    = optional(number, 8080)
    # Required when enabled (no default). Must match the Valkey endpoint actually in use; true only once managed Valkey TLS is verified end to end (see README).
    redis_tls_enabled = optional(bool)
  })
  default     = { enabled = false }
  description = "DEV-only dual-auth opt-in (Core Carelog + Finance reference, Gateway Finance route). Guards in platform-services reject prod markers."
  validation {
    condition = !var.dev_dual_auth.enabled || alltrue([
      for arn in [
        var.dev_dual_auth.jwt_signing_key_secret_arn,
        var.dev_dual_auth.finance_trusted_context_secret_arn,
        var.dev_dual_auth.carelog_enrollment_secret_arn,
        var.dev_dual_auth.product_claims_secret_arn,
      ] : arn != null && can(regex("^arn:aws:secretsmanager:[^:]+:[0-9]{12}:secret:[^:]+$", arn))
    ])
    error_message = "dev_dual_auth requires Secrets Manager secret ARNs (without JSON-key suffixes) for all four secret fields."
  }
  validation {
    condition     = !var.dev_dual_auth.enabled || var.dev_dual_auth.redis_tls_enabled != null
    error_message = "dev_dual_auth.redis_tls_enabled is required when dev_dual_auth.enabled is true; set it to match the Valkey endpoint in use."
  }
  validation {
    condition     = can(regex("^[a-z0-9-]+$", var.dev_dual_auth.finance_service_name)) && var.dev_dual_auth.finance_container_port > 0 && var.dev_dual_auth.finance_container_port < 65536
    error_message = "finance_service_name must be a Cloud Map DNS label and finance_container_port a valid TCP port."
  }
}

# Live DEV preservation for the Gateway and Core services. Defaults equal the module's previous behavior, so an unset
# input plans as before. Values come from the deployed services (see dev-live-preserve.auto.tfvars.example).
variable "gateway_preserve" {
  description = "Preserved settings of the deployed Gateway service. Public IP without subnet change, IAM boundaries and trust conditions, Cloud Map health check."
  type = object({
    assign_public_ip                      = optional(bool, false)
    execution_permissions_boundary_arn    = optional(string)
    task_permissions_boundary_arn         = optional(string)
    assume_role_source_conditions         = optional(bool, false)
    service_discovery_custom_health_check = optional(bool, true)
  })
  default = {}
  validation {
    condition = alltrue([for a in [
      var.gateway_preserve.execution_permissions_boundary_arn, var.gateway_preserve.task_permissions_boundary_arn,
    ] : a == null || can(regex("^arn:aws:iam::[0-9]{12}:policy/.+$", a))])
    error_message = "Permissions boundaries must be IAM policy ARNs."
  }
}

variable "core_preserve" {
  description = "Preserved settings of the deployed Core service. Same fields as gateway_preserve."
  type = object({
    assign_public_ip                      = optional(bool, false)
    execution_permissions_boundary_arn    = optional(string)
    task_permissions_boundary_arn         = optional(string)
    assume_role_source_conditions         = optional(bool, false)
    service_discovery_custom_health_check = optional(bool, true)
  })
  default = {}
  validation {
    condition = alltrue([for a in [
      var.core_preserve.execution_permissions_boundary_arn, var.core_preserve.task_permissions_boundary_arn,
    ] : a == null || can(regex("^arn:aws:iam::[0-9]{12}:policy/.+$", a))])
    error_message = "Permissions boundaries must be IAM policy ARNs."
  }
}

# Core task permissions boundary (U-10). Created by environments/dev/release-boundaries (apply that root first) and
# passed here by ARN only. No default: a missing value must fail the plan, not silently drop the boundary.
variable "core_task_permissions_boundary_arn" {
  description = "ARN of /dev-boundary/dev-platform-core-task from environments/dev/release-boundaries (output core_task_boundary_arn)."
  type        = string
  validation {
    condition     = can(regex("^arn:aws:iam::[0-9]{12}:policy/dev-boundary/dev-platform-core-task$", var.core_task_permissions_boundary_arn))
    error_message = "core_task_permissions_boundary_arn must be the dev-platform-core-task boundary ARN under /dev-boundary/."
  }
}

# DevAI beta invite SES domain (ses-notify.tf). Off by default: merging creates nothing until the Owner sets it true in the
# tfvars secret and applies. Config value only.
variable "notify_ses_enabled" {
  type        = bool
  default     = false
  description = "Create the notify.ranikunlabs.com SES identity, MAIL FROM, configuration set and CloudWatch event destination for beta invites."
}

# PII: the Reply-To admin mailbox. Set only in DEV_PLATFORM_TFVARS_JSON, never in the repo. Not used by any SES resource
# (SES has no identity-level Reply-To); the app sets Reply-To per send and #73 passes this value to the Lambda env.
variable "beta_reply_to_address" {
  type        = string
  default     = ""
  sensitive   = true
  description = "Reply-To admin email for beta invite mail. Empty until the Owner sets it in the tfvars secret. Sensitive (PII)."
  validation {
    condition     = var.beta_reply_to_address == "" || can(regex("^[^@\\s]+@[^@\\s]+\\.[^@\\s]+$", var.beta_reply_to_address))
    error_message = "beta_reply_to_address must be an email address or empty."
  }
}
variable "gateway_secret_scope" {
  description = "Optional ECS secret scope (modules/ecs-service, RPL-649). Null keeps the current plan. Set only with Owner-approved values."
  type = object({
    account_id        = string
    region            = string
    environment       = string
    service           = string
    shared_exceptions = optional(map(string), {})
  })
  default = null
}


variable "core_secret_scope" {
  description = "Optional ECS secret scope (modules/ecs-service, RPL-649). Null keeps the current plan. Set only with Owner-approved values."
  type = object({
    account_id        = string
    region            = string
    environment       = string
    service           = string
    shared_exceptions = optional(map(string), {})
  })
  default = null
}

