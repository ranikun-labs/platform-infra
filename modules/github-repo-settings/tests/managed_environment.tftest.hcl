# RPL-541 opt-in 보호 environment와 라벨 배선 검증(mock provider, GitHub를 호출하지 않는다).
# 관리 대상이 아닌 environment는 기존 this 리소스에만 있고, 관리 대상(ai-review)은 managed 리소스 1개가 된다.
mock_provider "github" {}

variables {
  repositories = {
    "oh-my-ai" = {
      default_branch       = "dev"
      dev_branch_exists    = true
      environments         = ["ai-review"]
      environment_branches = { "ai-review" = ["dev"] }
      managed_environment_protection = {
        "ai-review" = {
          reviewer_user_ids   = [133094660]
          prevent_self_review = false
          can_admins_bypass   = false
        }
      }
    }
    "platform-services" = {
      default_branch    = "main"
      dev_branch_exists = false
      environments      = ["dev-gateway-deploy"]
    }
  }
}

run "managed_environment_is_separate_and_unmanaged_stays_on_this" {
  command = plan

  assert {
    condition     = length(github_repository_environment.managed) == 1
    error_message = "관리 대상 environment는 managed 리소스 정확히 1개여야 한다."
  }

  assert {
    condition     = contains(keys(github_repository_environment.managed), "oh-my-ai/ai-review")
    error_message = "managed 리소스 키는 oh-my-ai/ai-review여야 한다."
  }

  assert {
    condition     = !contains(keys(github_repository_environment.this), "oh-my-ai/ai-review")
    error_message = "관리 대상 environment는 기존 this 리소스에 있으면 안 된다(주소 중복 방지)."
  }

  assert {
    condition     = contains(keys(github_repository_environment.this), "platform-services/dev-gateway-deploy")
    error_message = "관리 대상이 아닌 environment는 기존 this 리소스에 그대로 있어야 한다(plan 변화 없음)."
  }

  assert {
    condition     = length(github_repository_environment.this) == 1
    error_message = "this 리소스는 관리 대상이 아닌 environment 1개만 가져야 한다."
  }
}

run "managed_environment_reviewer_and_self_review" {
  command = plan

  assert {
    condition     = github_repository_environment.managed["oh-my-ai/ai-review"].prevent_self_review == false
    error_message = "ai-review는 prevent_self_review=false여야 한다(1인 환경에서 승인 불가 방지)."
  }

  assert {
    condition     = length(github_repository_environment.managed["oh-my-ai/ai-review"].reviewers[0].users) == 1
    error_message = "ai-review 승인자는 1명이어야 한다."
  }

  assert {
    condition     = github_repository_environment.managed["oh-my-ai/ai-review"].can_admins_bypass == false
    error_message = "ai-review는 관리자 우회를 허용하지 않아야 한다."
  }
}

# 관리 대상 environment의 배포 브랜치 정책은 ID 없이도 생성된다(없으면 custom_branch_policies=true에서 배포가 모두 거부된다).
# 관리 대상이 아닌 저장소의 정책 수는 그대로 0개여야 한다(ID를 주지 않았으므로).
run "managed_environment_gets_branch_policy_without_id" {
  command = plan

  assert {
    condition     = contains(keys(github_repository_environment_deployment_policy.this), "oh-my-ai/ai-review/dev")
    error_message = "관리 대상 environment의 dev 배포 정책이 ID 없이도 생성되어야 한다."
  }

  assert {
    condition     = github_repository_environment_deployment_policy.this["oh-my-ai/ai-review/dev"].branch_pattern == "dev"
    error_message = "ai-review 배포 정책의 branch_pattern은 dev여야 한다."
  }

  assert {
    condition     = length(github_repository_environment_deployment_policy.this) == 1
    error_message = "ID 없는 정책은 관리 대상 environment의 것만 1개여야 한다(다른 저장소 정책 0개)."
  }
}

# RPL-647 C안: 승인자 0명은 dev-lambda environment에서만, allow_no_reviewers=true일 때만 허용한다.
run "dev_lambda_zero_reviewers_allowed_with_flag" {
  command = plan

  variables {
    repositories = {
      "oh-my-ai" = {
        default_branch       = "dev"
        dev_branch_exists    = true
        environments         = ["dev-lambda"]
        environment_branches = { "dev-lambda" = ["dev"] }
        managed_environment_protection = {
          "dev-lambda" = {
            reviewer_user_ids   = []
            prevent_self_review = false
            can_admins_bypass   = false
            allow_no_reviewers  = true
          }
        }
      }
    }
  }

  assert {
    condition     = contains(keys(github_repository_environment.managed), "oh-my-ai/dev-lambda")
    error_message = "dev-lambda는 managed 리소스여야 한다."
  }

  assert {
    condition     = length(github_repository_environment.managed["oh-my-ai/dev-lambda"].reviewers) == 0
    error_message = "승인자 0명이면 reviewers 블록을 만들지 않아야 한다."
  }

  assert {
    condition     = github_repository_environment.managed["oh-my-ai/dev-lambda"].can_admins_bypass == false
    error_message = "dev-lambda는 관리자 우회를 막아야 한다."
  }
}

run "zero_reviewers_refused_without_flag" {
  command = plan

  variables {
    repositories = {
      "oh-my-ai" = {
        default_branch       = "dev"
        dev_branch_exists    = true
        environments         = ["dev-lambda"]
        environment_branches = { "dev-lambda" = ["dev"] }
        managed_environment_protection = {
          "dev-lambda" = {
            reviewer_user_ids   = []
            prevent_self_review = false
            can_admins_bypass   = false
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
      "oh-my-ai" = {
        default_branch       = "dev"
        dev_branch_exists    = true
        environments         = ["ai-review"]
        environment_branches = { "ai-review" = ["dev"] }
        managed_environment_protection = {
          "ai-review" = {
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

run "flag_with_reviewers_refused" {
  command = plan

  variables {
    repositories = {
      "oh-my-ai" = {
        default_branch       = "dev"
        dev_branch_exists    = true
        environments         = ["dev-lambda"]
        environment_branches = { "dev-lambda" = ["dev"] }
        managed_environment_protection = {
          "dev-lambda" = {
            reviewer_user_ids   = [133094660]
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

# RPL-647 보강: 승인자 0명 환경은 우회 허용, 다른 배포 브랜치 추가, 브랜치 누락을 거절한다.
run "zero_reviewers_refused_when_admin_bypass_allowed" {
  command = plan

  variables {
    repositories = {
      "oh-my-ai" = {
        default_branch       = "dev"
        dev_branch_exists    = true
        environments         = ["dev-lambda"]
        environment_branches = { "dev-lambda" = ["dev"] }
        managed_environment_protection = {
          "dev-lambda" = {
            reviewer_user_ids   = []
            prevent_self_review = false
            can_admins_bypass   = true
            allow_no_reviewers  = true
          }
        }
      }
    }
  }

  expect_failures = [var.repositories]
}

run "zero_reviewers_refused_with_extra_branch" {
  command = plan

  variables {
    repositories = {
      "oh-my-ai" = {
        default_branch       = "dev"
        dev_branch_exists    = true
        environments         = ["dev-lambda"]
        environment_branches = { "dev-lambda" = ["dev", "main"] }
        managed_environment_protection = {
          "dev-lambda" = {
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

run "zero_reviewers_refused_when_branch_missing" {
  command = plan

  variables {
    repositories = {
      "oh-my-ai" = {
        default_branch       = "dev"
        dev_branch_exists    = true
        environments         = ["dev-lambda"]
        environment_branches = {}
        managed_environment_protection = {
          "dev-lambda" = {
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
