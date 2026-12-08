# 배선 검증(mock provider, GitHub 호출 없음). 루트의 관찰된 1단계 상태와 같은 입력을 넣고 리소스 수를 확인한다.
# import 블록은 루트에만 있으므로 여기서는 검사하지 않는다(루트 validate로 확인).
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
    condition     = length(github_repository_environment_deployment_policy.this) == 0
    error_message = "배포 브랜치 정책은 기본값(null)에서 0개여야 한다(미관리)."
  }

  assert {
    condition     = length(github_repository_ruleset.dev) == 1
    error_message = "dev ruleset은 명시적으로 켠 carelog-be 하나여야 한다."
  }
}
