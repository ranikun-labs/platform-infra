output "function_name" {
  value = one(aws_lambda_function.identity[*].function_name)
}

output "alias_arn" {
  value = one(aws_lambda_alias.live[*].arn)
}

output "execution_role_arn" {
  value = one(aws_iam_role.identity[*].arn)
}

output "secret_names" {
  description = "Secret shells to fill out-of-band by the Owner."
  value       = concat(aws_secretsmanager_secret.devai_signing[*].name, aws_secretsmanager_secret.devai_email_hmac[*].name, aws_secretsmanager_secret.upstash[*].name)
}

output "frontend_origins" {
  description = "Approved FE origins for the CORS step (API owner and app config). Not applied by this root."
  value       = var.frontend_origins
}

output "route_keys" {
  description = "Effective exact API route keys (api_route_keys plus the routes added by disconnect_enabled, dev_ai_google.enabled and dev_ai_password_reset.enabled)."
  value       = var.identity_lambda_enabled ? sort(tolist(local.route_keys)) : []
}

output "document_hub_alias_arn" {
  description = "The only Identity ARN the document hub may invoke. Null while document_hub_account_check_enabled is false."
  value       = one(aws_lambda_alias.document_hub[*].arn)
}
