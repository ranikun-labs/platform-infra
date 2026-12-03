# Trust contract for the DEV apply role. Plan-only with a mock provider: no AWS calls, no credentials.
# The trust must match exactly: no wildcard, no other environment, no other audience.

# The mock returns a valid placeholder for the policy document data source (the role needs valid JSON). The assertions
# do not read that placeholder: they read the outputs trust_subject and trust_audience, which are the same locals the real
# document is built from.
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

run "trust_is_exactly_the_dev_infra_apply_environment" {
  command = plan

  assert {
    condition     = output.trust_subject == "repo:ranikun-labs/platform-infra:environment:dev-infra-apply"
    error_message = "The OIDC sub must match exactly the dev-infra-apply environment of ranikun-labs/platform-infra."
  }

  assert {
    condition     = output.trust_audience == "sts.amazonaws.com"
    error_message = "The OIDC aud must be sts.amazonaws.com."
  }

  assert {
    condition     = !strcontains(output.trust_subject, "*")
    error_message = "The OIDC sub must not contain a wildcard."
  }
}

run "other_subjects_are_rejected_at_the_variable" {
  command = plan

  variables {
    github_subject = "repo:ranikun-labs/platform-infra:ref:refs/heads/main"
  }

  expect_failures = [var.github_subject]
}
