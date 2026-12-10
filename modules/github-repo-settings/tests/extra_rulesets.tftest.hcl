# 추가 ruleset 배선 검증(RPL-499 이후 generic 버전). mock provider라 GitHub를 호출하지 않는다.
# 모든 저장소는 fixture다(실제 저장소 이름을 쓰지 않는다). 실제 저장소의 ruleset 값은 저장소별 후속 PR과 그 테스트가 검사한다.
# 검사: 대상 ref가 정확한지, 병합 방식, 필수 체크, update 규칙 없음, 기존 저장소가 영향을 받지 않는지, ruleset_id 입력이 받아들여지는지, 잘못된 입력을 거부하는지.
# import 블록은 루트에만 쓸 수 있어 여기서 검사하지 않는다(루트 validate가 확인한다).
mock_provider "github" {}

variables {
  repositories = {
    "fixture-repo" = {
      default_branch    = "main"
      dev_branch_exists = true
      extra_rulesets = {
        "protect-main" = {
          include                = ["refs/heads/main"]
          pull_request           = { required_approving_review_count = 0, allowed_merge_methods = ["merge"] }
          required_status_checks = ["fixture-check-a", "fixture-check-b"]
        }
        "protect-dev" = {
          include                = ["refs/heads/dev"]
          pull_request           = { required_approving_review_count = 0, allowed_merge_methods = ["rebase"] }
          required_status_checks = ["fixture-check-a", "fixture-check-b"]
        }
      }
    }
    # 기존 저장소: extra_rulesets가 없으면 추가 ruleset이 생기면 안 된다(기존 plan 불변).
    "carelog-be" = {
      default_branch         = "dev"
      dev_branch_exists      = true
      dev_ruleset_enabled    = true
      required_status_checks = ["test"]
      environments           = ["dev-carelog-publish", "dev-carelog-deploy"]
      environment_branches = {
        "dev-carelog-publish" = ["dev"]
        "dev-carelog-deploy"  = ["dev"]
      }
    }
  }
}

# 대상 ref: fixture의 추가 ruleset은 main과 dev 두 개뿐이고, 각각 자기 ref만 가리킨다.
run "targets_are_exact" {
  command = plan

  assert {
    condition     = length(github_repository_ruleset.extra) == 2
    error_message = "fixture-repo 추가 ruleset은 두 개여야 한다."
  }

  assert {
    condition     = github_repository_ruleset.extra["fixture-repo/protect-main"].conditions[0].ref_name[0].include == tolist(["refs/heads/main"])
    error_message = "protect-main은 refs/heads/main만 대상이어야 한다."
  }

  assert {
    condition     = github_repository_ruleset.extra["fixture-repo/protect-dev"].conditions[0].ref_name[0].include == tolist(["refs/heads/dev"])
    error_message = "protect-dev는 refs/heads/dev만 대상이어야 한다."
  }

  assert {
    condition     = alltrue([for k, r in github_repository_ruleset.extra : length(r.conditions[0].ref_name[0].exclude) == 0])
    error_message = "fixture 추가 ruleset에는 exclude가 없어야 한다(입력이 없으면 빈 목록이다)."
  }

  assert {
    condition     = alltrue([for k, r in github_repository_ruleset.extra : r.target == "branch" && r.enforcement == "active"])
    error_message = "모든 추가 ruleset은 branch 대상이며 active여야 한다."
  }
}

# 병합 방식: 입력한 값이 그대로 본문에 들어간다.
run "merge_methods_match" {
  command = plan

  assert {
    condition     = github_repository_ruleset.extra["fixture-repo/protect-main"].rules[0].pull_request[0].allowed_merge_methods == tolist(["merge"])
    error_message = "protect-main 병합 방식은 merge 하나여야 한다."
  }

  assert {
    condition     = github_repository_ruleset.extra["fixture-repo/protect-dev"].rules[0].pull_request[0].allowed_merge_methods == tolist(["rebase"])
    error_message = "protect-dev 병합 방식은 rebase 하나여야 한다."
  }
}

# 필수 상태 체크: 입력한 체크 이름이 본문에 정확히 들어간다. required_check는 set 타입이라 context 집합을 비교한다.
run "required_checks_are_exact" {
  command = plan

  assert {
    condition     = toset([for c in github_repository_ruleset.extra["fixture-repo/protect-main"].rules[0].required_status_checks[0].required_check : c.context]) == toset(["fixture-check-a", "fixture-check-b"])
    error_message = "protect-main 필수 체크 이름이 입력과 같아야 한다."
  }

  assert {
    condition     = toset([for c in github_repository_ruleset.extra["fixture-repo/protect-dev"].rules[0].required_status_checks[0].required_check : c.context]) == toset(["fixture-check-a", "fixture-check-b"])
    error_message = "protect-dev 필수 체크가 입력과 같아야 한다."
  }
}

# update 규칙(push 차단)은 기본값이 꺼져 있고, deletion과 non_fast_forward는 기본값이 켜져 있다.
run "default_rule_flags" {
  command = plan

  assert {
    condition     = github_repository_ruleset.extra["fixture-repo/protect-main"].rules[0].update == false && github_repository_ruleset.extra["fixture-repo/protect-dev"].rules[0].update == false
    error_message = "update 규칙은 입력하지 않으면 꺼져 있어야 한다."
  }

  assert {
    condition     = github_repository_ruleset.extra["fixture-repo/protect-main"].rules[0].deletion == true && github_repository_ruleset.extra["fixture-repo/protect-main"].rules[0].non_fast_forward == true && github_repository_ruleset.extra["fixture-repo/protect-dev"].rules[0].deletion == true && github_repository_ruleset.extra["fixture-repo/protect-dev"].rules[0].non_fast_forward == true
    error_message = "기본값으로 deletion과 non_fast_forward가 켜져 있어야 한다."
  }
}

# 기존 저장소 영향 없음: carelog-be는 추가 ruleset이 0개이고, 기존 dev-protection 리소스도 ID가 없으면 0개다.
run "existing_repos_unaffected" {
  command = plan

  assert {
    condition     = length([for k in keys(github_repository_ruleset.extra) : k if startswith(k, "carelog-be/")]) == 0
    error_message = "extra_rulesets가 없는 저장소에는 추가 ruleset이 생기면 안 된다."
  }

  assert {
    condition     = length(github_repository_ruleset.dev) == 0
    error_message = "기존 dev-protection은 ID가 없으면 만들지 않는다(기존 동작 유지)."
  }

  assert {
    condition     = length(github_branch_default.this) == 2 && github_branch_default.this["fixture-repo"].branch == "main"
    error_message = "기본 브랜치는 저장소 수만큼 있고 fixture 기본 브랜치는 입력값(main)과 같아야 한다."
  }
}

# generic ruleset_id 입력: 실제 ID가 아닌 fixture로 검사한다. 모듈은 ID를 받아들이고 ruleset 본문은 코드 값으로 만든다.
# (실제 import 블록은 루트 imports.tf에 있고 여기서는 검사하지 않는다.)
run "ruleset_id_fixture_is_accepted" {
  command = plan

  variables {
    repositories = {
      "fixture-repo" = {
        default_branch    = "main"
        dev_branch_exists = false
        extra_rulesets = {
          "fixture-import" = {
            ruleset_id   = 4242
            include      = ["refs/heads/dev"]
            pull_request = { allowed_merge_methods = ["merge"] }
          }
        }
      }
    }
  }

  assert {
    condition     = length(github_repository_ruleset.extra) == 1 && github_repository_ruleset.extra["fixture-repo/fixture-import"].conditions[0].ref_name[0].include == tolist(["refs/heads/dev"])
    error_message = "ruleset_id가 있는 fixture도 같은 본문 규칙으로 계획되어야 한다."
  }
}

# 잘못된 입력 거부: include가 비면 ruleset 대상이 없으므로 plan이 실패해야 한다.
run "empty_include_is_rejected" {
  command = plan

  variables {
    repositories = {
      "fixture-repo" = {
        default_branch    = "main"
        dev_branch_exists = true
        extra_rulesets = {
          "protect-bad" = {
            include      = []
            pull_request = { allowed_merge_methods = ["merge"] }
          }
        }
      }
    }
  }

  expect_failures = [var.repositories]
}

# 허용되지 않은 병합 방식은 거부한다.
run "unknown_merge_method_is_rejected" {
  command = plan

  variables {
    repositories = {
      "fixture-repo" = {
        default_branch    = "main"
        dev_branch_exists = true
        extra_rulesets = {
          "protect-bad" = {
            include      = ["refs/heads/dev"]
            pull_request = { allowed_merge_methods = ["fast-forward"] }
          }
        }
      }
    }
  }

  expect_failures = [var.repositories]
}
