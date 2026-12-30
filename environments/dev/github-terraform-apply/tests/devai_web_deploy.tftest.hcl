# RPL-393: contract for the oh-my-ai-fe main deploy read role. Plan-only, mock provider: no AWS call, no credentials.
# Off by default: nothing is created. On: one exact environment subject, one parameter, SSM-only decrypt.

mock_provider "aws" {
  mock_data "aws_iam_policy_document" {
    defaults = {
      json = "{\"Version\":\"2012-10-17\",\"Statement\":[{\"Effect\":\"Allow\",\"Action\":\"sts:AssumeRoleWithWebIdentity\",\"Principal\":{\"Federated\":\"arn:aws:iam::123456789012:oidc-provider/token.actions.githubusercontent.com\"}}]}"
    }
  }
}

# imports.tf imports the live omai deploy role and its policy. A mock provider cannot import, so both are overridden here
# (same values as trust.tftest.hcl). The override only lets the plan run offline. It asserts nothing about these two.
override_resource {
  target = aws_iam_role.omai_deploy
  values = {
    arn = "arn:aws:iam::123456789012:role/oh-my-ai-remote-harness-github-deploy-DeployRole-SQTaWcYCBqrm"
    id  = "oh-my-ai-remote-harness-github-deploy-DeployRole-SQTaWcYCBqrm"
  }
}

override_resource {
  target = aws_iam_role_policy.omai_deploy
  values = {
    id = "oh-my-ai-remote-harness-github-deploy-DeployRole-SQTaWcYCBqrm:remote-harness-lambda-pilot-deploy"
  }
}

variables {
  aws_account_id           = "123456789012"
  github_oidc_provider_arn = "arn:aws:iam::123456789012:oidc-provider/token.actions.githubusercontent.com"
}

run "default_off_creates_nothing" {
  command = plan

  assert {
    condition     = length(aws_iam_role.devai_web_deploy) == 0 && length(aws_iam_role_policy.devai_web_deploy) == 0
    error_message = "With devai_web_deploy_enabled false no role or policy may be created."
  }

  assert {
    condition     = length(output.devai_web_deploy_trust_subjects) == 0 && output.devai_web_deploy_role_name == null
    error_message = "With the switch off the outputs must be empty."
  }
}

run "enabled_trusts_only_the_devai_web_environment" {
  command = plan

  variables {
    devai_web_deploy_enabled       = true
    devai_web_github_repository_id = "1234567890"
  }

  assert {
    condition     = length(output.devai_web_deploy_trust_subjects) == 1 && output.devai_web_deploy_trust_subjects[0] == "repo:ranikun-labs@211108135/oh-my-ai-fe@1234567890:environment:devai-web"
    error_message = "The role must trust exactly the devai-web environment subject of ranikun-labs/oh-my-ai-fe (immutable IDs)."
  }

  assert {
    condition     = alltrue([for s in output.devai_web_deploy_trust_subjects : !strcontains(s, "*")])
    error_message = "No wildcard subject."
  }

  assert {
    condition     = output.devai_web_deploy_role_name == "dev-devai-web-deploy"
    error_message = "Default role name must be dev-devai-web-deploy."
  }
}

run "enabled_policy_reads_only_the_one_token_parameter" {
  command = plan

  variables {
    devai_web_deploy_enabled       = true
    devai_web_github_repository_id = "1234567890"
  }

  assert {
    condition     = length(data.aws_iam_policy_document.devai_web_deploy[0].statement) == 2
    error_message = "Exactly two statements: one SSM read and one SSM-scoped decrypt."
  }

  assert {
    condition     = length([for s in data.aws_iam_policy_document.devai_web_deploy[0].statement : s if s.sid == "ReadCloudflareDeployTokenOnly" && toset(s.actions) == toset(["ssm:GetParameter"]) && toset(s.resources) == toset(["arn:aws:ssm:ap-northeast-2:123456789012:parameter/ranikun/dev/devai-web/cloudflare-deploy-token"])]) == 1
    error_message = "The read statement must allow ssm:GetParameter on the one parameter ARN and nothing else."
  }

  assert {
    condition     = length([for s in data.aws_iam_policy_document.devai_web_deploy[0].statement : s if s.sid == "DecryptTokenViaSsmOnly" && toset(s.actions) == toset(["kms:Decrypt"]) && length([for c in s.condition : c.variable if c.variable == "kms:ViaService" && contains(c.values, "ssm.ap-northeast-2.amazonaws.com")]) == 1 && length([for c in s.condition : c.variable if c.variable == "kms:EncryptionContext:PARAMETER_ARN" && contains(c.values, "arn:aws:ssm:ap-northeast-2:123456789012:parameter/ranikun/dev/devai-web/cloudflare-deploy-token")]) == 1]) == 1
    error_message = "The decrypt statement must allow kms:Decrypt only with kms:ViaService=ssm and the parameter ARN encryption context."
  }
}

run "enabled_without_repository_id_is_refused" {
  command = plan

  variables {
    devai_web_deploy_enabled = true
  }

  expect_failures = [aws_iam_role.devai_web_deploy]
}

run "role_name_must_follow_the_devai_web_prefix" {
  command = plan

  variables {
    devai_web_deploy_role_name = "ranikun-dev-web-deploy"
  }

  expect_failures = [var.devai_web_deploy_role_name]
}

run "repository_id_must_be_numeric" {
  command = plan

  variables {
    devai_web_github_repository_id = "oh-my-ai-fe"
  }

  expect_failures = [var.devai_web_github_repository_id]
}

# RPL-393: devai-web-legal(법률 승인 environment)은 AWS 역할을 받을 수 없다. 역할 신뢰는 devai-web 하나뿐이다.
run "legal_environment_cannot_assume_the_deploy_role" {
  command = plan

  variables {
    devai_web_deploy_enabled       = true
    devai_web_github_repository_id = "1234567890"
  }

  assert {
    condition     = length(output.devai_web_deploy_trust_subjects) == 1 && !strcontains(output.devai_web_deploy_trust_subjects[0], "devai-web-legal") && endswith(output.devai_web_deploy_trust_subjects[0], ":environment:devai-web")
    error_message = "The only trusted subject must be the devai-web environment. devai-web-legal must not be trusted."
  }
}
