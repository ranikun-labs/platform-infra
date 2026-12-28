output "policy_json" {
  description = "Policy document (JSON) for this product. The release role and its boundary both use it."
  value       = local.policy_json
}

output "route_check_scope" {
  description = "True when the policy grants the public route check (apigateway:GET and GetFunctionUrlConfig)."
  value       = local.route_on
}
