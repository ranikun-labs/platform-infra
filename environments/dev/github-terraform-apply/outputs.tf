output "role_arn" {
  description = "Value for the GitHub repository variable DEV_TERRAFORM_CI_ROLE_ARN (used by every DEV Terraform CI job)."
  value       = aws_iam_role.ci.arn
}

output "trust_subjects" {
  description = "Exact OIDC subjects allowed to assume the role (the one DEV CI role, for this repository's two DEV environments only: dev-plan, dev-infra-apply)."
  value       = local.ci_subjects
}

output "trust_audience" {
  value = local.trust_audience
}

output "omai_deploy_role_arn" {
  description = "oh-my-ai remote-harness deploy role ARN (RPL-400). Must stay identical to the oh-my-ai environment variable AWS_DEPLOY_ROLE_ARN."
  value       = aws_iam_role.omai_deploy.arn
}

output "omai_deploy_trust_subjects" {
  description = "Exact OIDC subject allowed to assume the oh-my-ai deploy role (environment lambda-pilot only)."
  value       = [local.omai_sub]
}

output "omai_deploy_role_name" {
  value = aws_iam_role.omai_deploy.name
}

output "devai_web_deploy_trust_subjects" {
  description = "Exact OIDC subject allowed to assume the oh-my-ai-fe main deploy read role (environment devai-web only). Empty when the role is off."
  value       = local.devai_web_enabled == 1 ? [local.devai_web_sub] : []
}

output "devai_web_deploy_role_name" {
  description = "oh-my-ai-fe main deploy read role name. Null when the role is off."
  value       = local.devai_web_enabled == 1 ? aws_iam_role.devai_web_deploy[0].name : null
}
