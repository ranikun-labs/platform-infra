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

# RPL-400: imports.tf imports two live resources. A mock provider cannot import, so those two are overridden here.
# The override only lets the plan run offline. It asserts nothing about live (the real check is the admin local plan).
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

# ---- RPL-499: plan-only role (DEV only). Trust is checked here. Policy content is checked on the rendered JSON
# (.github/scripts/test_bootstrap_policies.py), because the mock provider above replaces every policy document.

run "plan_role_trusts_only_the_dev_plan_subject" {
  command = plan

  assert {
    condition     = output.plan_trust_subjects == ["repo:ranikun-labs@211108135/platform-infra@1416285118:environment:dev-plan"]
    error_message = "The plan-only role must trust exactly the dev-plan environment subject of this repository."
  }

  assert {
    condition     = alltrue([for s in output.plan_trust_subjects : !strcontains(s, "dev-infra-apply") && !strcontains(s, "*")])
    error_message = "The plan-only role must not trust the apply environment or any wildcard."
  }
}

run "default_keeps_the_admin_role_trust_unchanged" {
  command = plan

  assert {
    condition = toset(output.trust_subjects) == toset([
      "repo:ranikun-labs@211108135/platform-infra@1416285118:environment:dev-infra-apply",
      "repo:ranikun-labs@211108135/platform-infra@1416285118:environment:dev-plan",
    ])
    error_message = "With plan_role_split_enabled at its default (false), the admin role keeps both subjects (no change before the workflow switch)."
  }
}

run "split_enabled_removes_dev_plan_from_the_admin_role_only" {
  command = plan

  variables {
    plan_role_split_enabled = true
  }

  assert {
    condition     = toset(output.trust_subjects) == toset(["repo:ranikun-labs@211108135/platform-infra@1416285118:environment:dev-infra-apply"]) && length(output.trust_subjects) == 1
    error_message = "With the split on, the admin role trusts only dev-infra-apply."
  }

  assert {
    condition     = output.plan_trust_subjects == ["repo:ranikun-labs@211108135/platform-infra@1416285118:environment:dev-plan"]
    error_message = "The split must not change the plan-only role trust."
  }
}

run "plan_role_name_must_follow_the_dev_prefix" {
  command = plan

  variables {
    plan_role_name = "dev-terraform-plan"
  }

  expect_failures = [var.plan_role_name]
}

# ---- RPL-400: oh-my-ai remote-harness deploy role (moved from CloudFormation). Name, subject and import wiring.
# Policy content is checked on the rendered JSON (.github/scripts/test_bootstrap_policies.py).

run "omai_deploy_role_keeps_the_live_name_and_trusts_only_lambda_pilot" {
  command = plan

  assert {
    condition     = output.omai_deploy_role_name == "oh-my-ai-remote-harness-github-deploy-DeployRole-SQTaWcYCBqrm"
    error_message = "The imported role name must stay the live CloudFormation-generated name (ARN must not change)."
  }

  assert {
    condition     = output.omai_deploy_trust_subjects == ["repo:ranikun-labs@211108135/oh-my-ai@1253020391:environment:lambda-pilot"]
    error_message = "The oh-my-ai deploy role must trust exactly the lambda-pilot environment subject of ranikun-labs/oh-my-ai (immutable IDs)."
  }

  assert {
    condition     = alltrue([for s in output.omai_deploy_trust_subjects : !strcontains(s, "*")])
    error_message = "No wildcard subject."
  }
}

run "omai_deploy_role_name_must_be_the_cloudformation_generated_one" {
  command = plan

  variables {
    omai_deploy_role_name = "ranikun-dev-omai-deploy"
  }

  expect_failures = [var.omai_deploy_role_name]
}
