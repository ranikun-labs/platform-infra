# Test helper only (terraform test). No provider and no resource. It evaluates one IAM policy document against requests.json,
# the request list of the DEVAI grant operator CLI (RPL-537). The role test (environments/dev/platform) and the boundary test
# (environments/dev/release-boundaries) use the same list. An action works only when both documents allow it, so "both pass"
# covers the intersection.
#
# Supported subset: Allow, Deny, * and ? in Action and Resource, and three conditions:
# dynamodb:LeadingKeys with ForAllValues:StringLike, dynamodb:LeadingKeys with Null, dynamodb:Attributes with ForAllValues:StringEquals.
# Any other condition operator or key fails the plan. This is not a replacement for the IAM policy simulator.

variable "policy_json" {
  description = "IAM policy document to evaluate."
  type        = string
  validation {
    condition = alltrue(flatten([for s in jsondecode(var.policy_json).Statement : [
      for op, block in try(s.Condition, {}) : contains([
        "ForAllValues:StringLike dynamodb:LeadingKeys",
        "ForAllValues:StringEquals dynamodb:Attributes",
        "Null dynamodb:LeadingKeys",
      ], "${op} ${join(",", keys(block))}")
    ]]))
    error_message = "This test helper supports only dynamodb:LeadingKeys (ForAllValues:StringLike, Null) and dynamodb:Attributes (ForAllValues:StringEquals)."
  }
}

locals {
  requests = jsondecode(file("${path.module}/requests.json"))

  # Glob to anchored regex. ARNs, action names and key prefixes carry no other regex metacharacter than the dot.
  statements = [for s in jsondecode(var.policy_json).Statement : {
    effect    = s.Effect
    actions   = [for a in flatten([s.Action]) : "^${replace(replace(replace(a, ".", "\\."), "*", ".*"), "?", ".")}$"]
    resources = [for r in flatten([s.Resource]) : "^${replace(replace(replace(r, ".", "\\."), "*", ".*"), "?", ".")}$"]
    keys      = [for k in flatten([try(s.Condition["ForAllValues:StringLike"]["dynamodb:LeadingKeys"], [])]) : "^${replace(k, "*", ".*")}$"]
    attrs     = flatten([try(s.Condition["ForAllValues:StringEquals"]["dynamodb:Attributes"], [])])
    needs_key = try(s.Condition["Null"]["dynamodb:LeadingKeys"], "") == "false"
  }]

  # attributes lists the attribute names of the request (item and expressions). Requests without the field do not test them.
  # key is null when the request carries no partition key. ForAllValues is true without a key, so Null has to refuse it.
  matches = { for q in local.requests : q.name => [
    for s in local.statements : s.effect if alltrue([
      anytrue([for a in s.actions : can(regex(a, q.action))]),
      anytrue([for r in s.resources : can(regex(r, q.resource))]),
      length(s.keys) == 0 || q.key == null || anytrue([for k in s.keys : can(regex(k, q.key))]),
      !(s.needs_key && q.key == null),
      length(s.attrs) == 0 || alltrue([for a in try(q.attributes, []) : contains(s.attrs, a)]),
    ])
  ] }

  allowed = { for name, effects in local.matches : name => contains(effects, "Allow") && !contains(effects, "Deny") }
}

output "wrongly_denied" {
  description = "Requests the CLI makes that this document does not allow."
  value       = [for q in local.requests : q.name if q.allow && !local.allowed[q.name]]
}

output "wrongly_allowed" {
  description = "Requests outside the CLI that this document allows."
  value       = [for q in local.requests : q.name if !q.allow && local.allowed[q.name]]
}
