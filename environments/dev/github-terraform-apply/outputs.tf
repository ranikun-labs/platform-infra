output "role_arn" {
  description = "Value for the GitHub repository variable DEV_TERRAFORM_CI_ROLE_ARN (used by every DEV Terraform CI job)."
  value       = aws_iam_role.ci.arn
}

output "trust_subjects" {
  description = "Exact OIDC subjects allowed to assume the role (three DEV environments of this repository only)."
  value       = local.ci_subjects
}

output "trust_audience" {
  value = local.trust_audience
}
