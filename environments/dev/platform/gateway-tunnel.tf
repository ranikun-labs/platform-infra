variable "gateway_cloudflared" {
  description = "Optional DEV Tunnel connector config. In Cloudflare map the API hostname to http://localhost:8080. Provide an ARN for the token."
  type = object({
    image              = string
    ecr_repository_arn = string
    token_secret_arn   = string
  })
  default = null
  validation {
    condition     = var.enable_alb || var.gateway_cloudflared != null || length(var.gateway_additional_containers) > 0
    error_message = "A Tunnel connector is required when ALB is disabled: gateway_cloudflared or gateway_additional_containers."
  }
  validation {
    condition     = length(var.gateway_additional_containers) == 0 || var.gateway_cloudflared == null
    error_message = "Use gateway_additional_containers or gateway_cloudflared for the Tunnel sidecar, not both."
  }
}

# Alternative Tunnel path that keeps a live 2-container Gateway shape (app + cloudflared) when the sidecar is not the
# module's cloudflared input. Raw ECS container definitions, appended after the app. Empty keeps the default.
variable "gateway_additional_containers" {
  description = "Raw ECS container definitions beside the Gateway app (for example a cloudflared sidecar copied from the live task). Use instead of gateway_cloudflared, not with it."
  type        = list(any)
  default     = []
  validation {
    condition     = alltrue([for c in var.gateway_additional_containers : can(regex("@sha256:[0-9a-f]{64}$", try(c.image, "")))])
    error_message = "Every gateway_additional_containers image must be digest pinned (repo@sha256:<64 hex>)."
  }
  # Quick Tunnel guard (rollback safety). Quick Tunnel publishes a random public URL with no access control; live Gateway
  # revisions :2 and :3 carry it. Deny-list tokens apply to every container; they also cover option spellings and env
  # names (-url covers --url, TUNNEL_URL sets the URL without a flag, hello-world starts a public demo tunnel).
  validation {
    condition     = alltrue([for c in var.gateway_additional_containers : !can(regex("(?i)(cloudflared-quick|trycloudflare|-url|TUNNEL_URL|hello-world)", jsonencode(c)))])
    error_message = "Quick Tunnel forms are forbidden in the Gateway task (cloudflared-quick, trycloudflare, -url/--url, TUNNEL_URL, hello-world). Use the named Tunnel form."
  }
  # Allow-list for Tunnel sidecars: any container that names or runs a cloudflared image must use exactly
  # `tunnel --no-autoupdate run` with the TUNNEL_TOKEN secret. Anything else that looks like cloudflared is rejected.
  validation {
    condition = alltrue([for c in var.gateway_additional_containers : (
      !can(regex("(?i)cloudflared", join(" ", [try(c.name, ""), try(c.image, "")]))) ||
      (
        try(c.command, []) == ["tunnel", "--no-autoupdate", "run"] &&
        contains([for sec in try(c.secrets, []) : sec.name], "TUNNEL_TOKEN")
      )
    )])
    error_message = "A cloudflared sidecar must use exactly command [tunnel, --no-autoupdate, run] and the TUNNEL_TOKEN secret (named Tunnel)."
  }
}

variable "gateway_additional_ecr_repository_arns" {
  description = "ECR repositories the Gateway execution role may pull for gateway_additional_containers images."
  type        = set(string)
  default     = []
}
