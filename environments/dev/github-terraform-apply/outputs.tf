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

output "plan_trust_subject" {
  description = "Shared by pr_plan and push_plan (environment dev-plan)."
  value       = local.plan_subject
}

output "pr_plan_trust_ref" {
  value = local.pr_plan_ref
}

output "push_plan_trust_ref" {
  value = local.push_plan_ref
}

output "trust_audience" {
  value = local.trust_audience
}
