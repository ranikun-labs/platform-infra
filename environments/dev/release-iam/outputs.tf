output "artifact_bucket_name" {
  description = "Name of the artifact bucket. Set as DEV_LAMBDA_ARTIFACT_BUCKET in each calling repository. Null while artifact_bucket_enabled is false."
  value       = one(aws_s3_bucket.artifacts[*].bucket)
}

output "artifact_bucket_arn" {
  description = "ARN of the artifact bucket. Null while artifact_bucket_enabled is false."
  value       = one(aws_s3_bucket.artifacts[*].arn)
}

output "release_role_arns" {
  description = "Release role ARN per enabled product (information). The calling workflow builds the same ARN from DEV_AWS_ACCOUNT_ID and the product name, so nothing has to be copied. Empty while no role is enabled."
  value       = { for product, role in aws_iam_role.release : product => role.arn }
}
