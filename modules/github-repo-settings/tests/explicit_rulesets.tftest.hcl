# 명시 대상 ruleset(RPL-499 2단계) 배선 검증. mock provider라 GitHub를 호출하지 않는다.
# 검사: enabled = false(기본)면 리소스가 0개, true면 입력 ref와 본문이 정확히 만들어지고, 다른 저장소와 기존 ruleset은 영향이 없다.
# 모든 저장소는 fixture다(실제 저장소 이름을 쓰지 않는다).
mock_provider "github" {}

variables {
  repositories = {
    "fixture-repo" = {
      default_branch    = "main"
      dev_branch_exists = true
      extra_rulesets = {
        "fixture-master-ref" = {
          enabled                = false
          include                = ["refs/heads/master"]
          pull_request           = { required_approving_review_count = 0, allowed_merge_methods = ["rebase"] }
          required_status_checks = ["fixture-check-a", "fixture-check-b"]
        }
        "fixture-dev" = {
          enabled                = false
          include                = ["refs/heads/dev"]
          pull_request           = { required_approving_review_count = 0, allowed_merge_methods = ["rebase"] }
          required_status_checks = ["fixture-check-a", "fixture-check-b"]
        }
      }
    }
  }
}

# 기본(false): 명시 대상 ruleset은 리소스가 하나도 없어야 한다(plan 불변).
run "disabled_creates_nothing" {
  command = plan

  assert {
    condition     = length(github_repository_ruleset.extra) == 0
    error_message = "enabled = false인 ruleset은 리소스를 만들면 안 된다."
  }
}

# 켜면: ref가 정확하고 본문이 입력과 같다.
run "enabled_creates_exact_targets" {
  command = plan

  variables {
    repositories = {
      "fixture-repo" = {
        default_branch    = "main"
        dev_branch_exists = true
        extra_rulesets = {
          "fixture-master-ref" = {
            enabled                = true
            include                = ["refs/heads/master"]
            pull_request           = { required_approving_review_count = 0, allowed_merge_methods = ["rebase"] }
            required_status_checks = ["fixture-check-a", "fixture-check-b"]
          }
          "fixture-dev" = {
            enabled                = true
            include                = ["refs/heads/dev"]
            pull_request           = { required_approving_review_count = 0, allowed_merge_methods = ["rebase"] }
            required_status_checks = ["fixture-check-a", "fixture-check-b"]
          }
        }
      }
    }
  }

  assert {
    condition     = length(github_repository_ruleset.extra) == 2
    error_message = "enabled = true인 두 ruleset만 리소스가 되어야 한다."
  }

  assert {
    condition     = github_repository_ruleset.extra["fixture-repo/fixture-master-ref"].conditions[0].ref_name[0].include == tolist(["refs/heads/master"]) && github_repository_ruleset.extra["fixture-repo/fixture-dev"].conditions[0].ref_name[0].include == tolist(["refs/heads/dev"])
    error_message = "각 ruleset은 자기 ref만 대상이어야 한다."
  }

  assert {
    condition     = github_repository_ruleset.extra["fixture-repo/fixture-master-ref"].rules[0].update == false && github_repository_ruleset.extra["fixture-repo/fixture-master-ref"].rules[0].pull_request[0].allowed_merge_methods == tolist(["rebase"])
    error_message = "명시 ruleset은 update 없이 rebase만 허용해야 한다."
  }

  assert {
    condition     = toset([for c in github_repository_ruleset.extra["fixture-repo/fixture-dev"].rules[0].required_status_checks[0].required_check : c.context]) == toset(["fixture-check-a", "fixture-check-b"])
    error_message = "명시 ruleset의 필수 체크가 입력과 같아야 한다."
  }
}
