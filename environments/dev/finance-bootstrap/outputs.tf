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
