# Mocked contract tests for the DEV Lambda release storage and roles (RPL-647). No AWS call: mock provider only.

mock_provider "aws" {}

variables {
  aws_account_id           = "111122223333"
  aws_region               = "ap-northeast-2"
  job_workflow_ref         = "ranikun-labs/platform-infra/.github/workflows/dev-lambda-release.yml@0123456789abcdef0123456789abcdef01234567"
  permissions_boundary_arn = "arn:aws:iam::111122223333:policy/dev-boundary/dev-lambda-release-test"
}

run "default_all_off_creates_nothing" {
  command = plan

  assert {
    condition     = length(aws_s3_bucket.artifacts) == 0 && length(aws_s3_bucket_policy.artifacts) == 0
    error_message = "With both switches off the bucket and its policy must not be created."
  }

  assert {
    condition     = length(aws_iam_role.release) == 0 && length(aws_iam_role_policy.release) == 0
    error_message = "With both switches off no release role or policy may be created."
  }
}

run "storage_only_hardened" {
  command = plan

  variables {
    artifact_bucket_enabled = true
  }

  assert {
    condition     = length(aws_s3_bucket.artifacts) == 1
    error_message = "artifact_bucket_enabled = true must create exactly one bucket."
  }

  assert {
    condition = (
      aws_s3_bucket_public_access_block.artifacts[0].block_public_acls &&
      aws_s3_bucket_public_access_block.artifacts[0].block_public_policy &&
      aws_s3_bucket_public_access_block.artifacts[0].ignore_public_acls &&
      aws_s3_bucket_public_access_block.artifacts[0].restrict_public_buckets
    )
    error_message = "All four public access block options must be true."
  }

  assert {
    condition     = aws_s3_bucket_versioning.artifacts[0].versioning_configuration[0].status == "Enabled"
    error_message = "Versioning must be enabled (5.2)."
  }

  assert {
    # rule is a set block: read it with a for expression, not an index.
    condition     = [for r in aws_s3_bucket_server_side_encryption_configuration.artifacts[0].rule : r.apply_server_side_encryption_by_default[0].sse_algorithm][0] == "AES256"
    error_message = "Default encryption must be SSE-S3 (AES256), not KMS."
  }

  assert {
    condition     = [for r in aws_s3_bucket_ownership_controls.artifacts[0].rule : r.object_ownership][0] == "BucketOwnerEnforced"
    error_message = "Object ownership must be BucketOwnerEnforced (ACLs off)."
  }

  assert {
    condition     = length(regexall("aws:SecureTransport", aws_s3_bucket_policy.artifacts[0].policy)) == 1 && length(regexall("\"Deny\"", aws_s3_bucket_policy.artifacts[0].policy)) == 1
    error_message = "The bucket policy must deny non-TLS requests and nothing else."
  }

  assert {
    condition     = length(aws_iam_role.release) == 0
    error_message = "Storage only: no release role may be created yet."
  }
}

run "one_product_identity" {
  command = plan

  variables {
    artifact_bucket_enabled = true
    release_roles_enabled   = ["identity"]
  }

  assert {
    condition     = length(aws_iam_role.release) == 1 && contains(keys(aws_iam_role.release), "identity")
    error_message = "Exactly one role, for identity, must be created."
  }

  assert {
    condition     = aws_iam_role.release["identity"].name == "dev-lambda-release-identity"
    error_message = "Role name must be dev-lambda-release-identity."
  }

  assert {
    condition = (
      strcontains(aws_iam_role.release["identity"].assume_role_policy, "\"StringEquals\"") &&
      length(regexall("StringLike", aws_iam_role.release["identity"].assume_role_policy)) == 0 &&
      strcontains(aws_iam_role.release["identity"].assume_role_policy, "repo:ranikun-labs/platform-services:environment:dev-lambda-identity") &&
      strcontains(aws_iam_role.release["identity"].assume_role_policy, "token.actions.githubusercontent.com:aud") &&
      strcontains(aws_iam_role.release["identity"].assume_role_policy, "sts.amazonaws.com") &&
      strcontains(aws_iam_role.release["identity"].assume_role_policy, "token.actions.githubusercontent.com:job_workflow_ref") &&
      strcontains(aws_iam_role.release["identity"].assume_role_policy, "dev-lambda-release.yml@0123456789abcdef0123456789abcdef01234567")
    )
    error_message = "Trust must pin exact sub (environment), aud and job_workflow_ref with StringEquals and no wildcard."
  }

  assert {
    condition = (
      strcontains(aws_iam_role_policy.release["identity"].policy, "function:ranikun-platform-dev-identity") &&
      strcontains(aws_iam_role_policy.release["identity"].policy, "function:ranikun-platform-dev-identity:live") &&
      strcontains(aws_iam_role_policy.release["identity"].policy, "dev-lambda/identity/*") &&
      length(regexall("dev-lambda/identity/\\*\"", aws_iam_role_policy.release["identity"].policy)) >= 1
    )
    error_message = "identity policy must target its own function, its live alias and its own S3 prefix."
  }

  assert {
    condition = (
      length(regexall("document-hub", aws_iam_role_policy.release["identity"].policy)) == 0 &&
      length(regexall("dev-platform-oauth", aws_iam_role_policy.release["identity"].policy)) == 0 &&
      length(regexall("dev-platform-mcp-resource", aws_iam_role_policy.release["identity"].policy)) == 0 &&
      length(regexall("dev-lambda/devai-", aws_iam_role_policy.release["identity"].policy)) == 0
    )
    error_message = "identity role must not reach another product's function, alias or prefix (no cross access)."
  }
}

run "all_products_on" {
  command = plan

  variables {
    artifact_bucket_enabled = true
    release_roles_enabled   = ["identity", "devai-oauth", "devai-mcp", "document-hub"]
  }

  assert {
    condition     = length(aws_iam_role.release) == 4 && length(aws_iam_role_policy.release) == 4
    error_message = "All four product roles and their policies must be created."
  }

  assert {
    condition = (
      strcontains(aws_iam_role.release["devai-oauth"].assume_role_policy, "repo:ranikun-labs/oh-my-ai:environment:dev-lambda-devai-oauth") &&
      strcontains(aws_iam_role.release["devai-mcp"].assume_role_policy, "repo:ranikun-labs/oh-my-ai:environment:dev-lambda-devai-mcp") &&
      strcontains(aws_iam_role.release["document-hub"].assume_role_policy, "repo:ranikun-labs/platform-services:environment:dev-lambda-document-hub")
    )
    error_message = "Each product's sub must name its own calling repository and environment."
  }

  assert {
    condition = (
      strcontains(aws_iam_role_policy.release["document-hub"].policy, "function:dev-platform-document-hub:web") &&
      strcontains(aws_iam_role_policy.release["document-hub"].policy, "function:dev-platform-document-hub:mcp") &&
      length(regexall("ranikun-platform-dev-identity", aws_iam_role_policy.release["document-hub"].policy)) == 0 &&
      length(regexall("dev-lambda/identity/", aws_iam_role_policy.release["document-hub"].policy)) == 0
    )
    error_message = "document-hub must move only its web and mcp aliases and must not touch the identity function or prefix."
  }

  assert {
    condition = (
      length(regexall("dev-platform-document-hub:(web|mcp)", aws_iam_role_policy.release["identity"].policy)) == 0 &&
      length(regexall("dev-platform-mcp-resource", aws_iam_role_policy.release["devai-oauth"].policy)) == 0 &&
      length(regexall("dev-platform-oauth", aws_iam_role_policy.release["devai-mcp"].policy)) == 0
    )
    error_message = "No product role may reach another product's function or alias."
  }

  assert {
    condition = alltrue([
      for k, p in aws_iam_role_policy.release : (
        length(regexall("Delete", p.policy)) == 0 &&
        length(regexall("\"\\*\"", p.policy)) == 0 &&
        length(regexall(":\\*\"", p.policy)) == 0 &&
        length(regexall("s3:Delete|lambda:Delete|DeleteFunction|DeleteAlias", p.policy)) == 0
      )
    ])
    error_message = "No role may hold a delete action or a wildcard resource."
  }

  assert {
    condition = alltrue([
      for k, p in aws_iam_role_policy.release : (
        length(regexall("\"s3:(ListBucket)\"", p.policy)) == 1 &&
        length(regexall("s3:prefix", p.policy)) == 1
      )
    ])
    error_message = "ListBucket must be the only list action, and it must be limited by the s3:prefix condition."
  }

  assert {
    condition = alltrue([
      for k, role in aws_iam_role.release : (
        role.permissions_boundary == "arn:aws:iam::111122223333:policy/dev-boundary/dev-lambda-release-test"
      )
    ])
    error_message = "Every release role must carry the exact permissions boundary ARN."
  }
}

run "bad_job_workflow_ref_branch_rejected" {
  command = plan

  variables {
    job_workflow_ref = "ranikun-labs/platform-infra/.github/workflows/dev-lambda-release.yml@main"
  }

  expect_failures = [var.job_workflow_ref]
}

run "bad_job_workflow_ref_wildcard_rejected" {
  command = plan

  variables {
    job_workflow_ref = "ranikun-labs/platform-infra/.github/workflows/dev-lambda-release.yml@*"
  }

  expect_failures = [var.job_workflow_ref]
}

run "bad_job_workflow_ref_wrong_file_rejected" {
  command = plan

  variables {
    job_workflow_ref = "ranikun-labs/platform-infra/.github/workflows/dev-ecs-release.yml@0123456789abcdef0123456789abcdef01234567"
  }

  expect_failures = [var.job_workflow_ref]
}

run "role_without_bucket_rejected" {
  command = plan

  variables {
    artifact_bucket_enabled = false
    release_roles_enabled   = ["identity"]
  }

  expect_failures = [aws_iam_role.release]
}

run "role_without_job_workflow_ref_rejected" {
  command = plan

  variables {
    artifact_bucket_enabled = true
    release_roles_enabled   = ["identity"]
    job_workflow_ref        = null
  }

  expect_failures = [aws_iam_role.release]
}

run "role_without_boundary_rejected" {
  command = plan

  variables {
    artifact_bucket_enabled  = true
    release_roles_enabled    = ["identity"]
    permissions_boundary_arn = null
  }

  expect_failures = [aws_iam_role.release]
}

run "unknown_product_rejected" {
  command = plan

  variables {
    artifact_bucket_enabled = true
    release_roles_enabled   = ["finance"]
  }

  expect_failures = [var.release_roles_enabled]
}

run "wildcard_boundary_rejected" {
  command = plan

  variables {
    permissions_boundary_arn = "arn:aws:iam::111122223333:policy/dev-boundary/*"
  }

  expect_failures = [var.permissions_boundary_arn]
}
