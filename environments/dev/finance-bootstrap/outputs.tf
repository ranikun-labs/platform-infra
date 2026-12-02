output "boundary_arns" {
  description = "Boundary ARNs for the Finance protected inputs (preserve.*_permissions_boundary_arn). Null while disabled."
  value = var.enabled ? {
    execution = aws_iam_policy.boundary_execution[0].arn
    task      = aws_iam_policy.boundary_task[0].arn
  } : null
}

output "apply_role_arn" {
  value = var.enabled ? aws_iam_role.apply[0].arn : null
}

output "finance_roles" {
  description = "Role ARNs for the Finance root input finance_roles (copy into the protected tfvars). Null while disabled."
  value = var.enabled ? {
    execution_role_arn = aws_iam_role.finance_execution[0].arn
    task_role_arn      = aws_iam_role.finance_task[0].arn
  } : null
}

output "finance_discovery_service_arn" {
  description = "Administrator-owned Finance Cloud Map service ARN for the Finance root."
  value       = var.enabled ? aws_service_discovery_service.finance[0].arn : null
}
