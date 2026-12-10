# Trust contract for the single DEV CI role. Plan-only with a mock provider: no AWS calls, no credentials.
# The mock returns a valid placeholder for policy document data sources (the role needs valid JSON). The assertions do
# not read that placeholder. They read outputs built from the same locals the real trust document uses.
# Rendered trust JSON is checked by .github/scripts/test_bootstrap_policies.py (tests/rendered/ci_trust.json).

mock_provider "aws" {
  mock_data "aws_iam_policy_document" {
    defaults = {
      json = "{\"Version\":\"2012-10-17\",\"Statement\":[{\"Effect\":\"Allow\",\"Action\":\"sts:AssumeRoleWithWebIdentity\",\"Principal\":{\"Federated\":\"arn:aws:iam::123456789012:oidc-provider/token.actions.githubusercontent.com\"}}]}"
    }
  }
}

variables {
  aws_account_id           = "123456789012"
  github_oidc_provider_arn = "arn:aws:iam::123456789012:oidc-provider/token.actions.githubusercontent.com"
}

run "subjects_are_exact_immutable_id_environments_of_this_repo" {
  command = plan

  assert {
    condition = toset(output.trust_subjects) == toset([
      "repo:ranikun-labs@211108135/platform-infra@1416285118:environment:dev-infra-apply",
      "repo:ranikun-labs@211108135/platform-infra@1416285118:environment:dev-plan",
    ])
    error_message = "The trust subjects must be exactly the two ID-bearing DEV environment subjects (dev-infra-apply, dev-plan) of this repository."
  }

  assert {
    condition     = length(output.trust_subjects) == 2 && length(distinct(output.trust_subjects)) == 2
    error_message = "Each environment must appear once."
  }

  assert {
    condition     = alltrue([for s in output.trust_subjects : !strcontains(s, ":environment:dev-plan-pr")])
    error_message = "The PR environment must not be trusted: pull request runs get no AWS credentials (2026-12-08 C안)."
  }

  assert {
    condition     = alltrue([for s in output.trust_subjects : !strcontains(s, "*")])
    error_message = "No subject may contain a wildcard."
  }

  assert {
    condition     = output.trust_audience == "sts.amazonaws.com"
    error_message = "The aud must be sts.amazonaws.com."
  }
}

run "owner_and_repo_ids_must_be_numeric" {
  command = plan

  variables {
    github_repository_id = "platform-infra"
  }

  expect_failures = [var.github_repository_id]
}
