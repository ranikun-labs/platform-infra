output "release_boundary_arns" {
  description = "Exact boundary ARNs per release service and phase. The release roots (environments/dev/release/*) take these as permissions_boundaries."
  value = {
    for k, s in local.services : k => {
      publish = aws_iam_policy.publish[k].arn
      deploy  = aws_iam_policy.deploy[k].arn
    }
  }
}
