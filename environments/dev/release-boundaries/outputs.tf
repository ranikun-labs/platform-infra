output "migrate_execution_boundary_arn" {
  description = "ARN of the carelog migrate execution role boundary (RPL-387). Set as migrate.execution_permissions_boundary_arn in release/carelog tfvars in a separate apply."
  value       = aws_iam_policy.migrate_execution.arn
}

output "release_boundary_arns" {
  description = "Exact boundary ARNs per release service and phase. The release roots (environments/dev/release/*) take these as permissions_boundaries."
  value = {
    for k, s in local.services : k => {
      publish = aws_iam_policy.publish[k].arn
      deploy  = aws_iam_policy.deploy[k].arn
    }
  }
}
