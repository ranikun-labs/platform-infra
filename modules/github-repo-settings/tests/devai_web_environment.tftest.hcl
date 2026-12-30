# RPL-393: devai-web environment (oh-my-ai-fe main deploy, no reviewers, main only). Mock provider, no GitHub call.
mock_provider "github" {}

variables {
  repositories = {
    "oh-my-ai-fe" = {
      default_branch       = "dev"
      dev_branch_exists    = true
      rulesets_enabled     = false
      environments         = ["devai-web"]
      environment_branches = { "devai-web" = ["main"] }
      managed_environment_protection = {
        "devai-web" = {
          reviewer_user_ids   = []
          prevent_self_review = false
          can_admins_bypass   = false
          allow_no_reviewers  = true
        }
      }
    }
  }
}

run "devai_web_zero_reviewers_main_only" {
  command = plan

  assert {
    condition     = contains(keys(github_repository_environment.managed), "oh-my-ai-fe/devai-web") && length(github_repository_environment.managed) == 1
    error_message = "devai-web must be the one managed environment."
  }

  assert {
    condition     = length(github_repository_environment.managed["oh-my-ai-fe/devai-web"].reviewers) == 0
    error_message = "Zero reviewers must not create a reviewers block."
  }

  assert {
    condition     = github_repository_environment.managed["oh-my-ai-fe/devai-web"].can_admins_bypass == false
    error_message = "devai-web must not let admins bypass."
  }

  assert {
    condition     = github_repository_environment_deployment_policy.this["oh-my-ai-fe/devai-web/main"].branch_pattern == "main"
    error_message = "The only deployment branch must be main."
  }
}

run "devai_web_zero_reviewers_refused_when_branch_is_not_main" {
  command = plan

  variables {
    repositories = {
      "oh-my-ai-fe" = {
        default_branch       = "dev"
        dev_branch_exists    = true
        rulesets_enabled     = false
        environments         = ["devai-web"]
        environment_branches = { "devai-web" = ["dev"] }
        managed_environment_protection = {
          "devai-web" = {
            reviewer_user_ids   = []
            prevent_self_review = false
            can_admins_bypass   = false
            allow_no_reviewers  = true
          }
        }
      }
    }
  }

  expect_failures = [var.repositories]
}

run "zero_reviewers_refused_for_other_environment" {
  command = plan

  variables {
    repositories = {
      "oh-my-ai-fe" = {
        default_branch       = "dev"
        dev_branch_exists    = true
        rulesets_enabled     = false
        environments         = ["devai-legal"]
        environment_branches = { "devai-legal" = ["main"] }
        managed_environment_protection = {
          "devai-legal" = {
            reviewer_user_ids   = []
            prevent_self_review = false
            can_admins_bypass   = false
            allow_no_reviewers  = true
          }
        }
      }
    }
  }

  expect_failures = [var.repositories]
}

# RPL-393 법률 환경: devai-web-legal은 main만, 검토자 Owner 1명, 관리자 우회 금지. 검토자 없이는 만들 수 없다.
run "devai_web_pair_legal_needs_one_reviewer_main_only" {
  command = plan

  variables {
    repositories = {
      "oh-my-ai-fe" = {
        default_branch       = "dev"
        dev_branch_exists    = true
        rulesets_enabled     = false
        environments         = ["devai-web", "devai-web-legal"]
        environment_branches = { "devai-web" = ["main"], "devai-web-legal" = ["main"] }
        managed_environment_protection = {
          "devai-web" = {
            reviewer_user_ids   = []
            prevent_self_review = false
            can_admins_bypass   = false
            allow_no_reviewers  = true
          }
          "devai-web-legal" = {
            reviewer_user_ids   = [133094660]
            prevent_self_review = false
            can_admins_bypass   = false
            allow_no_reviewers  = false
          }
        }
      }
    }
  }

  assert {
    condition     = length(github_repository_environment.managed) == 2
    error_message = "Two environments: devai-web and devai-web-legal."
  }

  assert {
    condition     = length(github_repository_environment.managed["oh-my-ai-fe/devai-web-legal"].reviewers) == 1
    error_message = "devai-web-legal must have exactly one reviewer block."
  }

  assert {
    condition     = github_repository_environment.managed["oh-my-ai-fe/devai-web-legal"].can_admins_bypass == false && github_repository_environment.managed["oh-my-ai-fe/devai-web-legal"].prevent_self_review == false
    error_message = "devai-web-legal: admin bypass off, self review allowed (same account may start and approve)."
  }

  assert {
    condition     = github_repository_environment_deployment_policy.this["oh-my-ai-fe/devai-web-legal/main"].branch_pattern == "main" && length(github_repository_environment_deployment_policy.this) == 2
    error_message = "Both environments allow only main."
  }
}

run "devai_web_legal_without_reviewer_is_refused" {
  command = plan

  variables {
    repositories = {
      "oh-my-ai-fe" = {
        default_branch       = "dev"
        dev_branch_exists    = true
        rulesets_enabled     = false
        environments         = ["devai-web-legal"]
        environment_branches = { "devai-web-legal" = ["main"] }
        managed_environment_protection = {
          "devai-web-legal" = {
            reviewer_user_ids   = []
            prevent_self_review = false
            can_admins_bypass   = false
            allow_no_reviewers  = false
          }
        }
      }
    }
  }

  expect_failures = [var.repositories]
}
