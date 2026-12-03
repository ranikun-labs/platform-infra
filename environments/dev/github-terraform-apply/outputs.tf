output "apply_role_arn" {
  description = "Value for the GitHub repository variable DEV_TERRAFORM_APPLY_ROLE_ARN."
  value       = aws_iam_role.apply.arn
}

output "trust_subject" {
  description = "Exact OIDC sub the role trusts (checked by tests/trust.tftest.hcl)."
  value       = local.trust_subject
}

output "trust_audience" {
  description = "Exact OIDC aud the role trusts (checked by tests/trust.tftest.hcl)."
  value       = local.trust_audience
}
