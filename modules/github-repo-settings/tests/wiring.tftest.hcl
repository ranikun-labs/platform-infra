# 배선 검증(mock provider, GitHub를 호출하지 않는다). 루트의 관찰된 1단계 상태와 같은 입력을 넣고 리소스 수만 본다.
# import 블록은 루트에만 쓸 수 있어 여기서 검사하지 않는다(루트 validate가 확인한다).
# 1단계 기본값은 carelog-be ruleset이 꺼져 있다. 이 테스트는 켠 입력으로 ruleset 배선만 따로 검사한다.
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

run "observed_state_counts" {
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
    condition     = length(github_repository_ruleset.dev) == 1
    error_message = "ruleset 리소스는 입력에서 켠 저장소 1개(carelog-be)에만 만들어져야 한다."
  }
}

# 배포 브랜치 정책과 Actions 변수 배선. 입력의 environment 수와 브랜치 수만큼 리소스가 생겨야 한다.
run "branch_policies_and_actions_variables" {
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
        actions_variables = {
          DB_APPLIED_SHA_CORE = "09b95d2e2cfd44c7fb18fdb2701c8043d9f6799f"
        }
      }
    }
  }

  assert {
    condition     = length(github_repository_environment_deployment_policy.this) == 3
    error_message = "배포 브랜치 정책은 environment마다 허용 브랜치 수만큼 있어야 한다(2 environment, 브랜치 합 3)."
  }

  assert {
    condition     = length(github_actions_variable.this) == 1
    error_message = "Actions 변수는 입력의 변수 수만큼 있어야 한다."
  }
}
