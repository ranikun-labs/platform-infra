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

output "core_task_boundary_arn" {
  description = "ARN of the Core ECS task permissions boundary (U-10). Set as core_task_permissions_boundary_arn in the platform root (dev) after this root is applied."
  value       = aws_iam_policy.core_task.arn
}

output "beta_lambda_boundary_arn" {
  description = "ARN of the DevAI beta Lambda permissions boundary (dev-platform-beta-lambda). Set as beta_permissions_boundary_arn in the platform root (dev) after an administrator applies this root (Owner Gate)."
  value       = aws_iam_policy.beta_lambda.arn
}

output "lambda_boundary_arn" {
  description = "ARN of the U-10 Lambda permissions boundary (dev-platform-lambda). Set as lambda_permissions_boundary_arn in the platform root (dev) after this root is applied."
  value       = aws_iam_policy.lambda.arn
}

output "identity_lambda_boundary_arn" {
  description = "ARN of the Identity Lambda permissions boundary (dev-platform-identity-lambda, RPL-550). Set as the Identity Lambda permissions_boundary_arn in environments/dev/identity-lambda after an administrator applies this root (Owner Gate)."
  value       = aws_iam_policy.identity_lambda.arn
}

output "devai_grant_operator_boundary_arn" {
  description = "ARN of the DEVAI grant operator role boundary (dev-platform-devai-grant-operator, RPL-537). Set as devai_grant_operator_permissions_boundary_arn in the platform root (dev) after an administrator applies this root (Owner Gate)."
  value       = aws_iam_policy.devai_grant_operator.arn
}

output "devai_grant_operator_boundary_policy_json" {
  description = "Policy document of the DEVAI grant operator boundary, for review and for the shared access test (modules/test-iam-eval). Not a secret."
  value       = jsonencode(local.devai_grant_operator_boundary_document)
}
