output "table_name" {
  value = one(aws_dynamodb_table.document_hub[*].name)
}

output "function_name" {
  value = one(aws_lambda_function.document_hub[*].function_name)
}

output "role_arn" {
  value = one(aws_iam_role.document_hub[*].arn)
}

# web and mcp. Empty while the function is off. Callers must use the alias ARN, never the bare function ARN.
output "alias_arns" {
  value = { for key, alias in aws_lambda_alias.document_hub : key => alias.arn }
}
