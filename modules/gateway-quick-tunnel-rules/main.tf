# Quick Tunnel rules for Gateway sidecar containers. Pure expressions, no resources.
# Same verdict as the release workflow filter (.github/workflows/dev-ecs-release.yml, quick_tunnel_filter); the shared
# fixture scripts/tests/fixtures/quick-tunnel/cases.json is run through both (tests/matrix.tftest.hcl and
# scripts/tests/test_quick_tunnel_equivalence.py). Keep the two in sync and change the fixture with them.
#
# Rules per container c:
#   deny  (every container):
#     - name or image contains cloudflared-quick
#     - any command or entryPoint element matches (^|\s)--?(url|hello-world)(=|\s|$)   (case-insensitive)
#     - any environment name is TUNNEL_URL or TUNNEL_HELLO_WORLD                        (case-insensitive)
#     - the container JSON contains trycloudflare
#   allow-list (containers whose name or image contains cloudflared):
#     - entryPoint null or empty
#     - command: [tunnel, --no-autoupdate, (--loglevel|--metrics|--protocol <value>)*, run], every element a token
#       without whitespace, option values limited to [A-Za-z0-9._:-]+
#     - secrets contain TUNNEL_TOKEN, and no environment entry is named TUNNEL_TOKEN (any case)

variable "containers" {
  description = "Container definitions keyed by a stable id (the fixture case id or the list index)."
  type        = any
  default     = {}
}

locals {
  verdicts = {
    for k, c in var.containers : k => (
      # deny rules, every container
      !(
        can(regex("(?i)cloudflared-quick", join(" ", [try(c.name, ""), try(c.image, "")]))) ||
        anytrue([for x in concat(try(c.command, null) == null ? [] : c.command, try(c.entryPoint, null) == null ? [] : c.entryPoint) :
        can(regex("(?i)(^|\\s)--?(url|hello-world)(=|\\s|$)", tostring(x)))]) ||
        anytrue([for e in(try(c.environment, null) == null ? [] : c.environment) :
        can(regex("(?i)^TUNNEL_(URL|HELLO_WORLD)$", tostring(try(e.name, ""))))]) ||
        can(regex("(?i)trycloudflare", jsonencode(c)))
      )
      &&
      # allow-list for cloudflared sidecars
      (
        !can(regex("(?i)cloudflared", join(" ", [try(c.name, ""), try(c.image, "")]))) ||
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
          contains([for s in(try(c.secrets, null) == null ? [] : c.secrets) : tostring(try(s.name, ""))], "TUNNEL_TOKEN") &&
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
