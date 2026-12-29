# Mocked contract tests for the DEV Lambda release storage and roles (RPL-647). No AWS call: mock provider only.
# The script contract (run "script_contract_*") reads scripts/dev-lambda-release/*.sh from the repository and fails when a
# command the script calls has no matching action in the role policy, or the other way round.

mock_provider "aws" {}

variables {
  aws_account_id   = "111122223333"
  aws_region       = "ap-northeast-2"
  job_workflow_ref = "ranikun-labs/platform-infra/.github/workflows/dev-lambda-release.yml@0123456789abcdef0123456789abcdef01234567"
  github_ids = {
    identity     = { owner_id = "900000001", repo_id = "200000001" }
    devai-oauth  = { owner_id = "900000001", repo_id = "200000002" }
    devai-mcp    = { owner_id = "900000001", repo_id = "200000002" }
    document-hub = { owner_id = "900000001", repo_id = "200000004" }
  }
  route_targets = {
    identity    = { api_id = "idapi0001", integration_ids = ["intid01", "intid02"] }
    devai-oauth = { api_id = "oauthapi01", integration_ids = ["intoauth1"] }
    devai-mcp   = { api_id = "mcpapi0001", integration_ids = ["intmcp001"] }
  }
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
    error_message = "Versioning must be enabled (release.sh stops without a VersionId)."
  }

  assert {
    # rule is a set block: read it with a for expression, not an index.
    condition     = [for r in aws_s3_bucket_server_side_encryption_configuration.artifacts[0].rule : r.apply_server_side_encryption_by_default[0].sse_algorithm][0] == "AES256"
    error_message = "Default encryption must be SSE-S3 (AES256), not KMS."
  }

  assert {
    # SSE-C must stay blocked. The server returns this value, so it is pinned in code (RPL-633).
    condition     = [for r in aws_s3_bucket_server_side_encryption_configuration.artifacts[0].rule : r.blocked_encryption_types][0] == tolist(["SSE-C"])
    error_message = "blocked_encryption_types must be exactly [\"SSE-C\"] (SSE-C blocked)."
  }

  assert {
    condition     = [for r in aws_s3_bucket_server_side_encryption_configuration.artifacts[0].rule : r.bucket_key_enabled][0] == false
    error_message = "bucket_key_enabled must be false (matches the live value)."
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
    condition     = aws_iam_role.release["identity"].permissions_boundary == "arn:aws:iam::111122223333:policy/dev-boundary/dev-lambda-release-identity"
    error_message = "The role boundary must be the identity release boundary by name (not a variable)."
  }

  assert {
    condition = (
      strcontains(aws_iam_role.release["identity"].assume_role_policy, "\"StringEquals\"") &&
      length(regexall("StringLike", aws_iam_role.release["identity"].assume_role_policy)) == 0 &&
      strcontains(aws_iam_role.release["identity"].assume_role_policy, "repo:ranikun-labs@900000001/platform-services@200000001:environment:dev-lambda\"") &&
      strcontains(aws_iam_role.release["identity"].assume_role_policy, "token.actions.githubusercontent.com:repository\"") &&
      strcontains(aws_iam_role.release["identity"].assume_role_policy, "ranikun-labs/platform-services") &&
      strcontains(aws_iam_role.release["identity"].assume_role_policy, "token.actions.githubusercontent.com:repository_id") &&
      strcontains(aws_iam_role.release["identity"].assume_role_policy, "200000001") &&
      strcontains(aws_iam_role.release["identity"].assume_role_policy, "token.actions.githubusercontent.com:repository_owner_id") &&
      strcontains(aws_iam_role.release["identity"].assume_role_policy, "900000001") &&
      strcontains(aws_iam_role.release["identity"].assume_role_policy, "token.actions.githubusercontent.com:ref") &&
      strcontains(aws_iam_role.release["identity"].assume_role_policy, "refs/heads/dev") &&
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
      length(regexall("dev-lambda/identity/\\*\"", aws_iam_role_policy.release["identity"].policy)) >= 1
    )
    error_message = "identity policy must target its own function, its live alias and its own S3 prefix."
  }

  assert {
    condition = (
      length(regexall("document-hub", aws_iam_role_policy.release["identity"].policy)) == 0 &&
      length(regexall("dev-platform-oauth", aws_iam_role_policy.release["identity"].policy)) == 0 &&
      length(regexall("dev-platform-mcp-resource", aws_iam_role_policy.release["identity"].policy)) == 0 &&
      length(regexall("dev-lambda/devai-", aws_iam_role_policy.release["identity"].policy)) == 0 &&
      length(regexall("oauthapi01|mcpapi0001", aws_iam_role_policy.release["identity"].policy)) == 0
    )
    error_message = "identity role must not reach another product's function, alias, prefix or API (no cross access)."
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
    condition = alltrue([
      for k, role in aws_iam_role.release : role.permissions_boundary == "arn:aws:iam::111122223333:policy/dev-boundary/dev-lambda-release-${k}"
    ])
    error_message = "Every role must carry the boundary of its own product name."
  }

  assert {
    condition = (
      strcontains(aws_iam_role.release["devai-oauth"].assume_role_policy, "repo:ranikun-labs@900000001/oh-my-ai@200000002:environment:dev-lambda\"") &&
      strcontains(aws_iam_role.release["devai-mcp"].assume_role_policy, "repo:ranikun-labs@900000001/oh-my-ai@200000002:environment:dev-lambda\"") &&
      strcontains(aws_iam_role.release["document-hub"].assume_role_policy, "repo:ranikun-labs@900000001/platform-services@200000004:environment:dev-lambda\"")
    )
    error_message = "Each product's sub must name its own calling repository and environment."
  }

  assert {
    condition = (
      strcontains(aws_iam_role_policy.release["document-hub"].policy, "function:dev-platform-document-hub:web") &&
      strcontains(aws_iam_role_policy.release["document-hub"].policy, "function:dev-platform-document-hub:mcp") &&
      length(regexall("ranikun-platform-dev-identity", aws_iam_role_policy.release["document-hub"].policy)) == 0 &&
      length(regexall("dev-lambda/identity/", aws_iam_role_policy.release["document-hub"].policy)) == 0 &&
      length(regexall("apigateway", aws_iam_role_policy.release["document-hub"].policy)) == 0
    )
    error_message = "document-hub moves only its web and mcp aliases, touches no other function or prefix, and has no route check."
  }

  assert {
    condition = (
      length(regexall("dev-platform-document-hub:(web|mcp)", aws_iam_role_policy.release["identity"].policy)) == 0 &&
      length(regexall("dev-platform-mcp-resource", aws_iam_role_policy.release["devai-oauth"].policy)) == 0 &&
      length(regexall("dev-platform-oauth", aws_iam_role_policy.release["devai-mcp"].policy)) == 0 &&
      length(regexall("idapi0001", aws_iam_role_policy.release["devai-mcp"].policy)) == 0
    )
    error_message = "No product role may reach another product's function, alias or API."
  }
}

# ---- Script contract. Commands the scripts call vs actions the roles hold.

run "script_contract_commands_match_actions" {
  command = plan

  variables {
    artifact_bucket_enabled = true
    release_roles_enabled   = ["identity", "devai-oauth", "devai-mcp", "document-hub"]
  }

  # Every AWS command literal in the three scripts must be in the list below, and every entry must still occur in them.
  assert {
    condition = length(aws_iam_role_policy.release) >= 0 && length(setsubtract(
      toset(distinct(concat(
        [for m in regexall("aws (lambda|s3api|apigatewayv2|ssm) ([a-z0-9-]+)", join("\n", [file("../../../scripts/dev-lambda-release/lib.sh"), file("../../../scripts/dev-lambda-release/release.sh"), file("../../../scripts/dev-lambda-release/rollback.sh")])) : "${m[0]} ${m[1]}"],
        [for m in regexall("api_items ([a-z-]+)", join("\n", [file("../../../scripts/dev-lambda-release/lib.sh")])) : "apigatewayv2 ${m[0]}"],
      ))),
      toset([
        "lambda get-alias", "lambda update-alias", "lambda get-function-configuration", "lambda update-function-code",
        "lambda publish-version", "lambda wait", "lambda get-function-url-config", "lambda invoke",
        "s3api head-object", "s3api put-object",
        "apigatewayv2 get-integration", "apigatewayv2 get-api-mappings", "apigatewayv2 get-routes",
        "ssm get-parameter",
      ])
    )) == 0
    error_message = "A command the release scripts call is missing from the contract list. Add it with its action, or the role is wrong."
  }

  assert {
    condition = length(aws_iam_role_policy.release) >= 0 && length(setsubtract(
      toset([
        "lambda get-alias", "lambda update-alias", "lambda get-function-configuration", "lambda update-function-code",
        "lambda publish-version", "lambda wait", "lambda get-function-url-config", "lambda invoke",
        "s3api head-object", "s3api put-object",
        "apigatewayv2 get-integration", "apigatewayv2 get-api-mappings", "apigatewayv2 get-routes",
        "ssm get-parameter",
      ]),
      toset(distinct(concat(
        [for m in regexall("aws (lambda|s3api|apigatewayv2|ssm) ([a-z0-9-]+)", join("\n", [file("../../../scripts/dev-lambda-release/lib.sh"), file("../../../scripts/dev-lambda-release/release.sh"), file("../../../scripts/dev-lambda-release/rollback.sh")])) : "${m[0]} ${m[1]}"],
        [for m in regexall("api_items ([a-z-]+)", join("\n", [file("../../../scripts/dev-lambda-release/lib.sh")])) : "apigatewayv2 ${m[0]}"],
      )))
    )) == 0
    error_message = "The contract list names a command that the scripts no longer call. Remove it and its action."
  }

  # Per product: the actions the role holds must be exactly the actions of the commands its product calls.
  # Core (all four): alias read and move, configuration reads (versions, aliases), code update, publish, function wait, S3 put/head.
  # Route check (identity, devai-oauth, devai-mcp only): API mapping, routes, exact integrations, function URL config.
  assert {
    condition = alltrue([
      for k, p in aws_iam_role_policy.release : length(setsubtract(
        toset(distinct(flatten([for s in jsondecode(p.policy).Statement : s.Action]))),
        toset(concat(
          [
            "lambda:GetAlias", "lambda:UpdateAlias", "lambda:GetFunctionConfiguration", "lambda:UpdateFunctionCode",
            "lambda:PublishVersion", "lambda:GetFunction", "s3:GetObject", "s3:GetObjectVersion", "s3:ListBucket", "s3:PutObject",
          ],
          contains(["identity", "devai-oauth", "devai-mcp"], k) ? ["apigateway:GET", "lambda:GetFunctionUrlConfig"] : [],
          # RPL-647: the hub's web-alias check calls lambda invoke. Allowed for the hub only. Not required (see the next assert).
          k == "document-hub" ? ["lambda:InvokeFunction"] : [],
        ))
      )) == 0
    ])
    error_message = "A role holds an action its product's scripts do not call, or lacks one they call."
  }

  assert {
    condition = alltrue([
      for k, p in aws_iam_role_policy.release : length(setsubtract(
        toset(concat(
          [
            "lambda:GetAlias", "lambda:UpdateAlias", "lambda:GetFunctionConfiguration", "lambda:UpdateFunctionCode",
            "lambda:PublishVersion", "lambda:GetFunction", "s3:GetObject", "s3:GetObjectVersion", "s3:ListBucket", "s3:PutObject",
          ],
          contains(["identity", "devai-oauth", "devai-mcp"], k) ? ["apigateway:GET", "lambda:GetFunctionUrlConfig"] : [],
        )),
        toset(distinct(flatten([for s in jsondecode(p.policy).Statement : s.Action])))
      )) == 0
    ])
    error_message = "A product role is missing an action its scripts call (the reverse of the previous check)."
  }

  assert {
    condition = alltrue([
      for k, p in aws_iam_role_policy.release : alltrue([
        for s in jsondecode(p.policy).Statement : !(
          anytrue([for a in s.Action : contains(["lambda:UpdateFunctionCode", "lambda:PublishVersion", "lambda:UpdateAlias", "s3:PutObject"], a)]) &&
          anytrue([for r in s.Resource : endswith(r, ":*")])
        )
      ])
    ])
    error_message = "Write actions (UpdateFunctionCode, PublishVersion, UpdateAlias, PutObject) must not use a ':*' qualifier resource."
  }

  assert {
    condition = alltrue([
      for k, p in aws_iam_role_policy.release : (
        length(regexall("\"StringLike\"", p.policy)) == 0 &&
        strcontains(p.policy, "\"StringLikeIfExists\"")
      )
    ])
    error_message = "ListBucket must use StringLikeIfExists: a HeadObject request carries no s3:prefix, so a plain StringLike would turn a missing key into 403 instead of 404."
  }

  assert {
    condition = alltrue([
      for k, p in aws_iam_role_policy.release : alltrue([
        for s in jsondecode(p.policy).Statement : (
          contains(s.Action, "s3:GetObject") ? alltrue([for r in s.Resource : endswith(r, "/dev-lambda/${k}/*")]) : true
        )
      ])
    ])
    error_message = "Reading object content must stay on the role's own prefix dev-lambda/<product>/ only."
  }

  assert {
    condition = alltrue([
      for k, p in aws_iam_role_policy.release : alltrue([
        for s in jsondecode(p.policy).Statement : (
          anytrue([for r in s.Resource : endswith(r, ":*")]) ? alltrue([for a in s.Action : startswith(a, "lambda:Get")]) : true
        )
      ])
    ])
    error_message = "The ':*' qualifier resource may appear only with read actions (GetFunction, GetFunctionConfiguration)."
  }

  assert {
    condition = alltrue([
      for k, p in aws_iam_role_policy.release : alltrue([
        for s in jsondecode(p.policy).Statement : alltrue([
          for r in s.Resource : r != "*" && !(startswith(r, "arn:aws:apigateway") && endswith(r, "*") && !endswith(r, "/integrations/*"))
        ])
      ])
    ])
    error_message = "No wildcard resource: no bare '*', and no API wildcard beyond the exact paths."
  }

  assert {
    condition = alltrue([
      for k, p in aws_iam_role_policy.release : length(regexall("Delete|Remove|Terminate", p.policy)) == 0
    ])
    error_message = "No role may hold a delete, remove or terminate action."
  }
}

run "script_contract_optional_ssm_only_when_named" {
  command = plan

  variables {
    artifact_bucket_enabled = true
    release_roles_enabled   = ["identity", "devai-oauth"]
    ssm_parameter_arns = {
      identity = "arn:aws:ssm:ap-northeast-2:111122223333:parameter/dev/platform/identity/applied-sha"
    }
  }

  assert {
    condition     = strcontains(aws_iam_role_policy.release["identity"].policy, "\"ssm:GetParameter\"") && strcontains(aws_iam_role_policy.release["identity"].policy, "arn:aws:ssm:ap-northeast-2:111122223333:parameter/dev/platform/identity/applied-sha")
    error_message = "identity: the named parameter must be granted, exactly."
  }

  assert {
    condition     = length(regexall("ssm:", aws_iam_role_policy.release["devai-oauth"].policy)) == 0
    error_message = "devai-oauth: no SSM grant unless a parameter ARN is named."
  }
}

run "route_scope_is_exact" {
  command = plan

  variables {
    artifact_bucket_enabled = true
    release_roles_enabled   = ["identity"]
  }

  assert {
    condition = (
      strcontains(aws_iam_role_policy.release["identity"].policy, "arn:aws:apigateway:ap-northeast-2::/apis/idapi0001/routes") &&
      strcontains(aws_iam_role_policy.release["identity"].policy, "arn:aws:apigateway:ap-northeast-2::/apis/idapi0001/integrations/intid01") &&
      strcontains(aws_iam_role_policy.release["identity"].policy, "arn:aws:apigateway:ap-northeast-2::/apis/idapi0001/integrations/intid02") &&
      strcontains(aws_iam_role_policy.release["identity"].policy, "arn:aws:apigateway:ap-northeast-2::/domainnames/api.devai.ranikunlabs.com/apimappings")
    )
    error_message = "The route check must read exactly this API's routes, its listed integrations, and this domain's mappings."
  }

  assert {
    condition     = length(regexall("apis/\\*", aws_iam_role_policy.release["identity"].policy)) == 0 && length(regexall("integrations/\\*", aws_iam_role_policy.release["identity"].policy)) == 0
    error_message = "No API or integration wildcard."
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

run "bad_by_product_key_rejected" {
  command = plan

  variables {
    job_workflow_ref_by_product = {
      "finance" = "ranikun-labs/platform-infra/.github/workflows/dev-lambda-release.yml@0123456789abcdef0123456789abcdef01234567"
    }
  }

  expect_failures = [var.job_workflow_ref_by_product]
}

run "bad_job_workflow_ref_wrong_file_rejected" {
  command = plan

  variables {
    job_workflow_ref = "ranikun-labs/platform-infra/.github/workflows/dev-ecs-release.yml@0123456789abcdef0123456789abcdef01234567"
  }

  expect_failures = [var.job_workflow_ref]
}

# RPL-647 (C안): one product's ref can be raised without touching another product's trust.
run "job_workflow_ref_override_changes_only_its_product" {
  command = plan

  variables {
    artifact_bucket_enabled = true
    release_roles_enabled   = ["identity", "document-hub"]
    job_workflow_ref_by_product = {
      document-hub = "ranikun-labs/platform-infra/.github/workflows/dev-lambda-release.yml@1111111111111111111111111111111111111111"
    }
  }

  assert {
    condition = (
      strcontains(aws_iam_role.release["document-hub"].assume_role_policy, "dev-lambda-release.yml@1111111111111111111111111111111111111111") &&
      !strcontains(aws_iam_role.release["identity"].assume_role_policy, "1111111111111111111111111111111111111111") &&
      strcontains(aws_iam_role.release["identity"].assume_role_policy, "dev-lambda-release.yml@0123456789abcdef0123456789abcdef01234567")
    )
    error_message = "The override must change document-hub's job_workflow_ref only; identity keeps job_workflow_ref."
  }
}

run "bad_job_workflow_ref_override_rejected" {
  command = plan

  variables {
    job_workflow_ref_by_product = {
      document-hub = "ranikun-labs/platform-infra/.github/workflows/dev-lambda-release.yml@main"
    }
  }

  expect_failures = [var.job_workflow_ref_by_product]
}

run "role_without_bucket_rejected" {
  command = plan

  variables {
    artifact_bucket_enabled = false
    release_roles_enabled   = ["document-hub"]
  }

  expect_failures = [aws_iam_role.release]
}

run "role_without_job_workflow_ref_rejected" {
  command = plan

  variables {
    artifact_bucket_enabled = true
    release_roles_enabled   = ["document-hub"]
    job_workflow_ref        = null
  }

  expect_failures = [aws_iam_role.release]
}

run "route_product_without_api_id_rejected" {
  command = plan

  variables {
    artifact_bucket_enabled = true
    release_roles_enabled   = ["identity"]
    route_targets           = {}
  }

  expect_failures = [aws_iam_role.release]
}

run "route_product_without_integrations_rejected" {
  command = plan

  variables {
    artifact_bucket_enabled = true
    release_roles_enabled   = ["devai-mcp"]
    route_targets = {
      devai-mcp = { api_id = "mcpapi0001", integration_ids = [] }
    }
  }

  expect_failures = [aws_iam_role.release]
}

run "api_id_with_path_rejected" {
  command = plan

  variables {
    route_targets = {
      identity = { api_id = "idapi0001/routes", integration_ids = ["intid01"] }
    }
  }

  expect_failures = [var.route_targets]
}

run "api_id_wildcard_rejected" {
  command = plan

  variables {
    route_targets = {
      identity = { api_id = "*", integration_ids = ["intid01"] }
    }
  }

  expect_failures = [var.route_targets]
}

run "document_hub_has_no_route_target_rejected" {
  command = plan

  variables {
    route_targets = {
      document-hub = { api_id = "dochubapi01", integration_ids = ["intdoc001"] }
    }
  }

  expect_failures = [var.route_targets]
}

run "unknown_product_rejected" {
  command = plan

  variables {
    artifact_bucket_enabled = true
    release_roles_enabled   = ["finance"]
  }

  expect_failures = [var.release_roles_enabled]
}

run "ssm_wildcard_rejected" {
  command = plan

  variables {
    ssm_parameter_arns = {
      identity = "arn:aws:ssm:ap-northeast-2:111122223333:parameter/dev/*"
    }
  }

  expect_failures = [var.ssm_parameter_arns]
}

run "github_ids_missing_rejected" {
  command = plan

  variables {
    artifact_bucket_enabled = true
    release_roles_enabled   = ["identity"]
    github_ids              = {}
  }

  expect_failures = [aws_iam_role.release]
}

run "github_owner_id_not_numeric_rejected" {
  command = plan

  variables {
    github_ids = {
      identity = { owner_id = "ranikun-labs", repo_id = "200000001" }
    }
  }

  expect_failures = [var.github_ids]
}

# RPL-647: the web-alias invoke is off by default. Off = no invoke grant anywhere and no guard resource (no plan change).
run "hub_invoke_off_adds_no_grant_and_no_resource" {
  command = plan

  variables {
    artifact_bucket_enabled = true
    release_roles_enabled   = ["identity", "devai-oauth", "devai-mcp", "document-hub"]
  }

  assert {
    condition = alltrue([
      for k, p in aws_iam_role_policy.release : !anytrue([
        for s in jsondecode(p.policy).Statement : contains(s.Action, "lambda:InvokeFunction")
      ])
    ])
    error_message = "With document_hub_invoke_web_alias off, no role may hold lambda:InvokeFunction."
  }

  # The guard resource itself is checked in modules/dev-lambda-release-policy/tests (module resources are not visible here).
  assert {
    condition     = !strcontains(module.policy["document-hub"].policy_json, "InvokeWebAliasAuthCheck")
    error_message = "With the switch off the hub policy must not contain the invoke statement."
  }
}

# RPL-647: on for the hub only. The grant is exactly the web alias ARN, and no other role gets it.
run "hub_invoke_on_grants_only_the_web_alias_to_the_hub" {
  command = plan

  variables {
    artifact_bucket_enabled       = true
    release_roles_enabled         = ["identity", "devai-oauth", "devai-mcp", "document-hub"]
    document_hub_invoke_web_alias = true
  }

  assert {
    condition = alltrue([
      for k, p in aws_iam_role_policy.release : k == "document-hub" ? anytrue([
        for s in jsondecode(p.policy).Statement : s.Action == ["lambda:InvokeFunction"] && s.Resource == ["arn:aws:lambda:ap-northeast-2:111122223333:function:dev-platform-document-hub:web"]
        ]) : !anytrue([
        for s in jsondecode(p.policy).Statement : contains(s.Action, "lambda:InvokeFunction")
      ])
    ])
    error_message = "The invoke grant must be the document-hub web alias ARN only, and no other role may hold it."
  }
}
