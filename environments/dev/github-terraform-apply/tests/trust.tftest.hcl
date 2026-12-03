# Trust contract for the three DEV OIDC roles. Plan-only with a mock provider: no AWS calls, no credentials.
# The mock returns a valid placeholder for policy document data sources (the roles need valid JSON). The assertions do
# not read that placeholder. They read outputs built from the same locals the real trust documents use.
# Rendered trust/policy JSON was checked separately from a backend-free plan copy (see README).

mock_provider "aws" {
  mock_data "aws_iam_policy_document" {
    defaults = {
      json = "{\"Version\":\"2012-10-17\",\"Statement\":[{\"Effect\":\"Allow\",\"Action\":\"sts:AssumeRoleWithWebIdentity\",\"Principal\":{\"Federated\":\"arn:aws:iam::124495093425:oidc-provider/token.actions.githubusercontent.com\"}}]}"
    }
  }
}

variables {
  aws_account_id           = "124495093425"
  github_oidc_provider_arn = "arn:aws:iam::124495093425:oidc-provider/token.actions.githubusercontent.com"
}

run "subjects_use_the_issued_id_format" {
  command = plan

  assert {
    condition     = output.apply_trust_subject == "repo:ranikun-labs@211108135/platform-infra@1416285118:environment:dev-infra-apply"
    error_message = "The apply sub must be the ID-bearing dev-infra-apply environment subject, exactly."
  }

  assert {
    condition     = output.plan_trust_subject == "repo:ranikun-labs@211108135/platform-infra@1416285118:environment:dev-plan"
    error_message = "The plan sub must be the ID-bearing dev-plan environment subject, exactly."
  }

  assert {
    condition     = output.trust_audience == "sts.amazonaws.com"
    error_message = "The aud must be sts.amazonaws.com."
  }

  assert {
    condition     = !strcontains(output.apply_trust_subject, "*") && !strcontains(output.plan_trust_subject, "*")
    error_message = "No subject may contain a wildcard."
  }
}

run "pr_and_push_plan_are_separated_by_ref" {
  command = plan

  assert {
    condition     = output.pr_plan_trust_ref == "refs/pull/*/merge"
    error_message = "The PR plan role trusts pull request refs only."
  }

  assert {
    condition     = output.push_plan_trust_ref == "refs/heads/main"
    error_message = "The push plan role trusts refs/heads/main exactly."
  }
}

run "owner_and_repo_ids_must_be_numeric" {
  command = plan

  variables {
    github_repository_id = "platform-infra"
  }

  expect_failures = [var.github_repository_id]
}
