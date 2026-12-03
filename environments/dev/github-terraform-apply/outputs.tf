output "apply_role_arn" {
  description = "Value for the GitHub repository variable DEV_TERRAFORM_APPLY_ROLE_ARN."
  value       = aws_iam_role.apply.arn
}

output "pr_plan_role_arn" {
  description = "Value for the GitHub repository variable DEV_TERRAFORM_PR_PLAN_ROLE_ARN."
  value       = aws_iam_role.pr_plan.arn
}

output "push_plan_role_arn" {
  description = "Value for the GitHub repository variable DEV_TERRAFORM_PUSH_PLAN_ROLE_ARN."
  value       = aws_iam_role.push_plan.arn
}

output "apply_trust_subject" {
  value = local.apply_subject
}

output "pr_plan_trust_subject" {
  description = "Exact sub of the PR plan role (environment dev-plan-pr)."
  value       = local.pr_plan_subject
}

output "push_plan_trust_subject" {
  description = "Exact sub of the push plan role (environment dev-plan, main only)."
  value       = local.push_plan_subject
}

output "trust_audience" {
  value = local.trust_audience
}
