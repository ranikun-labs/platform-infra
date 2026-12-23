output "function_name" {
  value = one(aws_lambda_function.this[*].function_name)
}

output "published_version" {
  value = one(aws_lambda_function.this[*].version)
}

output "alias_name" {
  value = one(aws_lambda_alias.live[*].name)
}

output "alias_arn" {
  value = one(aws_lambda_alias.live[*].arn)
}

output "role_arn" {
  value = one(aws_iam_role.this[*].arn)
}

output "log_group_name" {
  value = one(aws_cloudwatch_log_group.this[*].name)
}

output "api_id" {
  value = one(aws_apigatewayv2_api.this[*].id)
}

output "api_endpoint" {
  description = "Default execute-api address. Every route requires SigV4 (AWS_IAM), so a plain request gets 403."
  value       = one(aws_apigatewayv2_api.this[*].api_endpoint)
}

# Invoke policy for the Gateway role. Output only: attaching it is a separate, later change.
output "gateway_invoke_policy_json" {
  value = local.gateway_invoke_policy
}

output "gateway_role_arn" {
  value = var.gateway_role_arn
}
