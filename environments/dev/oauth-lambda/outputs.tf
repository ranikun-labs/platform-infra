output "execution_role_arn" {
  description = "Role the deploy script passes to the function (dev-platform-oauth-exec)."
  value       = one(aws_iam_role.oauth[*].arn)
}

output "function_name_expected" {
  description = "Function name the deploy script pins. Not created by this root."
  value       = local.function_name
}

output "oauth_state_table_name" {
  value = var.oauth_state_table_name
}

output "oauth_consent_table_name" {
  value = local.consent_table_name
}

output "ssm_parameter_names" {
  description = "Parameters the Owner must create (SecureString). Names only."
  value       = compact([var.oauth_provider_jwk_param_name, var.oauth_cookie_keys_param_name])
}
