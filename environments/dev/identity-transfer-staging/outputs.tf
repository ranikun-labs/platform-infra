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

# Enabled with an input missing must fail the plan, not plan zero resources. Outputs carry the precondition
# because a check block only warns. With the switch off this always passes and nothing is created.
output "rehearsal_inputs_complete" {
  description = "True when the switch is on and every input needed to create the rehearsal resources is set."
  value       = local.create
  precondition {
    condition     = !var.identity_transfer_staging_enabled || local.create
    error_message = "identity_transfer_staging_enabled is true, but rehearsal_number, operator_role_arn or permissions_boundary_arn is missing. Set all three, or switch off."
  }
}
