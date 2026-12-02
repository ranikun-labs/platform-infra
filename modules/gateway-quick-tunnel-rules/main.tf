# Quick Tunnel rules for Gateway containers. Pure expressions, no resources.
# Same verdict as the release workflow filter (.github/workflows/dev-ecs-release.yml, quick_tunnel_filter, which gets the
# app container name as $app). The shared fixture scripts/tests/fixtures/quick-tunnel/cases.json is run through both
# (tests/matrix.tftest.hcl and scripts/tests/test_quick_tunnel_equivalence.py). Change the rules and the fixture together.
#
# Rules per container c (id k):
#   deny (every container, including the app):
#     - name or image contains cloudflared-quick
#     - any command or entryPoint element matches (^|\s)--?(url|hello-world)(=|\s|$)   (case-insensitive)
#     - any environment OR secrets entry is named TUNNEL_URL or TUNNEL_HELLO_WORLD      (case-insensitive)
#     - the container JSON contains trycloudflare
#   allow-list (every container that is NOT the app container, i.e. every sidecar):
#     - entryPoint null or empty
#     - command: [tunnel, --no-autoupdate, (--loglevel|--metrics|--protocol <value>)*, run], every element a token
#       without whitespace, option values limited to [A-Za-z0-9._:-]+
#     - secrets contain the exact name TUNNEL_TOKEN, and no environment entry is named TUNNEL_TOKEN (any case)
#   The app container (name == app_container_name) is checked by the deny rules only. A sidecar cannot take that name
#   because ECS container names are unique within a task.

variable "containers" {
  description = "Container definitions keyed by a stable id (the fixture case id or the list index)."
  type        = any
  default     = {}
}

variable "app_container_name" {
  description = "Name of the Gateway application container (exempt from the sidecar allow-list)."
  type        = string
}

locals {
  verdicts = {
    for k, c in var.containers : k => (
      # deny rules, every container
      !(
        can(regex("(?i)cloudflared-quick", join(" ", [try(c.name, ""), try(c.image, "")]))) ||
        anytrue([for x in concat(try(c.command, null) == null ? [] : c.command, try(c.entryPoint, null) == null ? [] : c.entryPoint) :
        can(regex("(?i)(^|\\s)--?(url|hello-world)(=|\\s|$)", tostring(x)))]) ||
        anytrue([for e in concat(try(c.environment, null) == null ? [] : c.environment, try(c.secrets, null) == null ? [] : c.secrets) :
        can(regex("(?i)^TUNNEL_(URL|HELLO_WORLD)$", tostring(try(e.name, ""))))]) ||
        can(regex("(?i)trycloudflare", jsonencode(c)))
      )
      &&
      # allow-list for every sidecar (every container except the app)
      (
        try(c.name, "") == var.app_container_name ||
        (
          (try(c.entryPoint, null) == null ? 0 : length(c.entryPoint)) == 0 &&
          alltrue([for cmdv in [try(c.command, null) == null ? [] : c.command] : (
            length(cmdv) >= 3 &&
            try(cmdv[0], "") == "tunnel" &&
            try(cmdv[1], "") == "--no-autoupdate" &&
            try(cmdv[length(cmdv) - 1], "") == "run" &&
            alltrue([for x in cmdv : can(regex("^\\S+$", tostring(x)))]) &&
            try(length(slice(cmdv, 2, length(cmdv) - 1)) % 2 == 0, false) &&
            alltrue([for i, x in try(slice(cmdv, 2, length(cmdv) - 1), []) :
            i % 2 == 0 ? contains(["--loglevel", "--metrics", "--protocol"], tostring(x)) : can(regex("^[A-Za-z0-9._:-]+$", tostring(x)))])
          )]) &&
          anytrue([for s in(try(c.secrets, null) == null ? [] : c.secrets) : tostring(try(s.name, "")) == "TUNNEL_TOKEN"]) &&
          !anytrue([for e in(try(c.environment, null) == null ? [] : c.environment) : can(regex("(?i)^TUNNEL_TOKEN$", tostring(try(e.name, ""))))])
        )
      )
    )
  }
}

output "allowed" {
  description = "Per container id: true when the Quick Tunnel rules accept the container."
  value       = local.verdicts
}
