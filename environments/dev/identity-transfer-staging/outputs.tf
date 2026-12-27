output "identity_table_name" {
  value = one(aws_dynamodb_table.identity[*].name)
}

output "account_status_table_name" {
  value = one(aws_dynamodb_table.account_status[*].name)
}

output "transfer_run_table_name" {
  value = one(aws_dynamodb_table.transfer_run[*].name)
}

output "load_role_arn" {
  description = "Load role (check, recompare, status, load, unlock). Use it only through the operator role, for the rehearsal."
  value       = one(aws_iam_role.load[*].arn)
}

output "rollback_role_arn" {
  description = "Rollback role (rollback, status, unlock). Use it only through the operator role, for the rehearsal."
  value       = one(aws_iam_role.rollback[*].arn)
}
