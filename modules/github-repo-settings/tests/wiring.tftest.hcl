# 배선 검증(mock provider, GitHub를 호출하지 않는다). 루트의 관찰된 1단계 상태와 같은 입력을 넣고 리소스 수만 본다.
# import 블록은 루트에만 쓸 수 있어 여기서 검사하지 않는다(루트 validate가 확인한다).
# ruleset·배포 브랜치 정책은 ID가 주어진 것만 리소스가 된다. 빈 ID 맵이면 0개여야 한다(새 리소스 생성 방지).
mock_provider "github" {}

variables {
  repositories = {
    "finance-harness-be" = {
      default_branch         = "main"
      dev_branch_exists      = false
      required_status_checks = ["test"]
      environments           = ["dev-finance-publish", "dev-finance-deploy", "dev-finance-auto-release"]
    }
    "platform-services" = {
      default_branch    = "main"
      dev_branch_exists = false
      environments      = ["dev-gateway-publish", "dev-gateway-deploy", "dev-core-publish", "dev-core-deploy"]
    }
    "carelog-be" = {
      default_branch         = "dev"
      dev_branch_exists      = true
      dev_ruleset_enabled    = true
      required_status_checks = ["test"]
      environments           = ["dev-carelog-publish", "dev-carelog-deploy"]
    }
    "carelog-fe" = {
      default_branch    = "main"
      dev_branch_exists = true
    }
    "finance-harness-fe" = {
      default_branch    = "master"
      dev_branch_exists = true
    }
  }
}

# 빈 ID 맵: 기본 브랜치·dev 브랜치·environment는 입력대로 만들고, ruleset과 정책은 0개여야 한다.
run "empty_ids_create_no_ruleset_or_policy" {
  command = plan

  assert {
    condition     = length(github_branch_default.this) == 5
    error_message = "기본 브랜치 리소스는 5개 저장소여야 한다."
  }

  assert {
    condition     = length(github_branch.dev) == 3
    error_message = "dev 브랜치 리소스는 기존 dev가 있는 3개 저장소만 대상이어야 한다."
  }

  assert {
    condition     = length(github_repository_environment.this) == 9
    error_message = "environment 리소스는 9개여야 한다(be 2, finance 3, platform 4)."
  }

  assert {
    condition     = length(github_repository_ruleset.dev) == 0
    error_message = "ID가 없으면 ruleset 리소스는 0개여야 한다(빈 ID로 새 ruleset을 만들면 안 된다)."
  }
}

# ruleset ID가 주어진 저장소(ruleset 켜짐)만 정확히 1개 리소스가 된다.
run "ruleset_given_id_creates_exact_instance" {
  command = plan

  variables {
    dev_ruleset_ids = {
      "carelog-be" = 123456
    }
  }

  assert {
    condition     = length(github_repository_ruleset.dev) == 1
    error_message = "ID를 준 ruleset은 정확히 1개여야 한다."
  }

  assert {
    condition     = contains(keys(github_repository_ruleset.dev), "carelog-be")
    error_message = "ruleset 리소스 키는 carelog-be여야 한다."
  }
}

# 배포 브랜치 정책 배선. 입력 조합 3개(브랜치 합 3) 중 ID가 없는 것은 만들지 않는다.
run "policies_empty_ids_create_none" {
  command = plan

  variables {
    repositories = {
      "platform-services" = {
        default_branch    = "dev"
        dev_branch_exists = true
        environments      = ["dev-gateway-publish", "dev-gateway-deploy"]
        environment_branches = {
          "dev-gateway-publish" = ["main", "dev"]
          "dev-gateway-deploy"  = ["main"]
        }
      }
    }
  }

  assert {
    condition     = length(github_repository_environment_deployment_policy.this) == 0
    error_message = "정책 ID가 없으면 배포 브랜치 정책은 0개여야 한다."
  }
}

# 정책 ID가 주어진 키만 정확히 만든다. 입력 3개 중 ID 2개만 주면 2개만 생긴다.
run "policies_given_ids_create_exact_instances" {
  command = plan

  variables {
    repositories = {
      "platform-services" = {
        default_branch    = "dev"
        dev_branch_exists = true
        environments      = ["dev-gateway-publish", "dev-gateway-deploy"]
        environment_branches = {
          "dev-gateway-publish" = ["main", "dev"]
          "dev-gateway-deploy"  = ["main"]
        }
      }
    }
    deployment_policy_ids = {
      "platform-services/dev-gateway-publish/main" = 1
      "platform-services/dev-gateway-deploy/main"  = 2
    }
  }

  assert {
    condition     = length(github_repository_environment_deployment_policy.this) == 2
    error_message = "ID를 준 정책은 정확히 2개여야 한다."
  }

  assert {
    condition     = contains(keys(github_repository_environment_deployment_policy.this), "platform-services/dev-gateway-publish/main") && contains(keys(github_repository_environment_deployment_policy.this), "platform-services/dev-gateway-deploy/main")
    error_message = "정책 리소스 키는 ID를 준 두 키와 정확히 같아야 한다."
  }

  assert {
    condition     = !contains(keys(github_repository_environment_deployment_policy.this), "platform-services/dev-gateway-publish/dev")
    error_message = "ID를 주지 않은 정책(publish/dev)은 만들면 안 된다."
  }
}

# dev_ruleset_create(RPL-499): ID 없이도 명시한 저장소만 ruleset과 dev 브랜치를 새로 만든다. 기본 브랜치는 main 그대로다.
run "ruleset_create_flag_creates_without_id" {
  command = plan

  variables {
    repositories = {
      "finance-harness-docs" = {
        default_branch      = "main"
        dev_branch_exists   = false
        create_dev_branch   = true
        dev_ruleset_enabled = true
        dev_ruleset_create  = true
      }
      "carelog-fe" = {
        default_branch      = "main"
        dev_branch_exists   = true
        dev_ruleset_enabled = true
      }
    }
  }

  assert {
    condition     = length(github_repository_ruleset.dev) == 1 && contains(keys(github_repository_ruleset.dev), "finance-harness-docs")
    error_message = "dev_ruleset_create를 켠 저장소만 ID 없이 ruleset이 만들어져야 한다."
  }

  assert {
    condition     = length(github_branch.dev) == 2
    error_message = "create_dev_branch 저장소와 기존 dev 저장소 모두 dev 브랜치 리소스 대상이어야 한다."
  }

  assert {
    condition     = github_branch_default.this["finance-harness-docs"].branch == "main"
    error_message = "신규 전환 저장소의 기본 브랜치는 main이어야 한다."
  }
}

# RPL-499 oh-my-ai-fe: rulesets_enabled = false면 ruleset은 0개이고 dev 브랜치는 main에서 새로 만들며 기본 브랜치는 dev다.
# 같은 입력에 dev_ruleset_create를 켜면 검증 단계에서 실패해야 한다(ruleset을 우회해 만들 수 없다).
run "rulesets_disabled_creates_branch_only" {
  command = plan

  variables {
    repositories = {
      "oh-my-ai-fe" = {
        default_branch    = "dev"
        dev_branch_exists = false
        create_dev_branch = true
        dev_source_branch = "main"
        rulesets_enabled  = false
      }
    }
  }

  assert {
    condition     = length(github_repository_ruleset.dev) == 0 && length(github_repository_ruleset.extra) == 0
    error_message = "rulesets_enabled = false인 저장소는 ruleset 리소스가 0개여야 한다."
  }

  assert {
    condition     = length(github_branch.dev) == 1 && github_branch.dev["oh-my-ai-fe"].source_branch == "main"
    error_message = "dev 브랜치는 main을 원본으로 정확히 1개 만들어야 한다."
  }

  assert {
    condition     = github_branch_default.this["oh-my-ai-fe"].branch == "dev"
    error_message = "기본 브랜치는 dev여야 한다."
  }
}

# RPL-499 MINOR-86-01: rulesets_enabled = false인데 ruleset을 요청하면 검증 단계에서 실패해야 한다.
# 실패 경로 1: dev_ruleset_create(ID 없이 새 ruleset 생성 요청)를 켠 경우.
run "rulesets_disabled_rejects_dev_ruleset_create" {
  command = plan

  variables {
    repositories = {
      "oh-my-ai-fe" = {
        default_branch      = "dev"
        dev_branch_exists   = true
        rulesets_enabled    = false
        dev_ruleset_enabled = true
        dev_ruleset_create  = true
      }
    }
  }

  expect_failures = [var.repositories]
}

# 실패 경로 2: extra_rulesets가 비어 있지 않은 경우.
run "rulesets_disabled_rejects_extra_rulesets" {
  command = plan

  variables {
    repositories = {
      "oh-my-ai-fe" = {
        default_branch    = "dev"
        dev_branch_exists = true
        rulesets_enabled  = false
        extra_rulesets = {
          "protect-dev" = {
            include      = ["refs/heads/dev"]
            pull_request = { allowed_merge_methods = ["rebase"] }
          }
        }
      }
    }
  }

  expect_failures = [var.repositories]
}

# RPL-499 A안(Owner 생성 후 import): dev_branch_exists = true, create_dev_branch = false.
# 모듈 테스트는 import 블록을 볼 수 없다(루트에만 있다). 그래서 생성 여부는 루트 import 블록이 정하고, 여기서는
# 기존 dev 브랜치를 참조하는 리소스 1개와 기본 브랜치 dev 설정만 검증한다. ruleset은 0개여야 한다.
run "existing_dev_branch_import_path" {
  command = plan

  variables {
    repositories = {
      "oh-my-ai-fe" = {
        default_branch    = "dev"
        dev_branch_exists = true
        create_dev_branch = false
        rulesets_enabled  = false
      }
    }
  }

  assert {
    condition     = length(github_branch.dev) == 1 && github_branch.dev["oh-my-ai-fe"].branch == "dev"
    error_message = "기존 dev 브랜치는 dev_branch_exists만으로 참조 리소스 1개여야 한다(create_dev_branch 경로가 아니다)."
  }

  assert {
    condition     = github_branch_default.this["oh-my-ai-fe"].branch == "dev"
    error_message = "A안에서도 기본 브랜치는 dev로 설정되어야 한다."
  }

  assert {
    condition     = length(github_repository_ruleset.dev) == 0 && length(github_repository_ruleset.extra) == 0
    error_message = "rulesets_enabled = false인 A안 저장소는 ruleset 리소스가 0개여야 한다."
  }
}
