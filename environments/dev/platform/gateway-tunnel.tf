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
  # revisions :2 and :3 carry it. Structural checks per container, not substring checks over the whole definition: an
  # app env such as SPRING_APPLICATION_JSON may legitimately contain "-url" (CORS handler key). Same rules as the
  # release workflow filter (.github/workflows/dev-ecs-release.yml), tested by scripts/tests.
  validation {
    condition = alltrue([for c in var.gateway_additional_containers : !anytrue([
      can(regex("(?i)cloudflared-quick", join(" ", [try(c.name, ""), try(c.image, "")]))),
      anytrue([for x in concat(try(c.command, []), try(c.entryPoint, [])) : can(regex("(?i)^--?(url|hello-world)(=|$)", tostring(x)))]),
      anytrue([for e in try(c.environment, []) : contains(["TUNNEL_URL", "TUNNEL_HELLO_WORLD"], try(e.name, ""))]),
      can(regex("(?i)trycloudflare", jsonencode(c))),
    ])])
    error_message = "Quick Tunnel forms are forbidden in the Gateway task (cloudflared-quick, --url/-url/--hello-world in command or entryPoint, TUNNEL_URL or TUNNEL_HELLO_WORLD env, trycloudflare). Use the named Tunnel form."
  }
  # Allow-list for Tunnel sidecars: a container that names or runs a cloudflared image must be
  # `tunnel --no-autoupdate ... run` with the TUNNEL_TOKEN secret. Extra options are allowed (for example --loglevel),
  # but never Quick Tunnel flags.
  validation {
    condition = alltrue([for c in var.gateway_additional_containers : (
      !can(regex("(?i)cloudflared", join(" ", [try(c.name, ""), try(c.image, "")]))) ||
      (
        length(try(c.command, [])) >= 3 &&
        try(c.command[0], "") == "tunnel" &&
        try(c.command[1], "") == "--no-autoupdate" &&
        try(c.command[length(try(c.command, [])) - 1], "") == "run" &&
        !anytrue([for x in try(c.command, []) : can(regex("(?i)^--?(url|hello-world)(=|$)", tostring(x)))]) &&
        contains([for sec in try(c.secrets, []) : sec.name], "TUNNEL_TOKEN")
      )
    )])
    error_message = "A cloudflared sidecar must be a named Tunnel: command starts with [tunnel, --no-autoupdate] and ends with run, with no --url or --hello-world, and the TUNNEL_TOKEN secret."
  }
}

variable "gateway_additional_ecr_repository_arns" {
  description = "ECR repositories the Gateway execution role may pull for gateway_additional_containers images."
  type        = set(string)
  default     = []
}
