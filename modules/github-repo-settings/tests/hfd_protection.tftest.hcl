# harness-foundation-docs(HFD) 브랜치 보호 배선 검증(RPL-499, DEC-148). mock provider라 GitHub를 호출하지 않는다.
# 모든 저장소는 fixture다(실제 저장소 값은 environments/dev/github-repo-settings가 정하고, 그 값은 PR 본문 기대 Plan이 검사한다).
# 검사: main 규칙 대상·병합 방식·필수 체크와 App ID, dev 규칙 대상·병합 방식, 기본 브랜치 main, dev 브랜치 import 대상,
#       integration_id를 안 준 기존 규칙은 null로 렌더링되는지(기존 plan 불변), 키 검증이 잘못된 입력을 거부하는지.
mock_provider "github" {}

variables {
  repositories = {
    "fixture-hfd" = {
      default_branch    = "main"
      dev_branch_exists = true
      extra_rulesets = {
        "protect-main" = {
          include                        = ["refs/heads/main"]
          pull_request                   = { required_approving_review_count = 0, allowed_merge_methods = ["merge"] }
          required_status_checks         = ["knowledge-check"]
          required_check_integration_ids = { "knowledge-check" = 15368 }
        }
        "protect-dev" = {
          include      = ["refs/heads/dev"]
          pull_request = { required_approving_review_count = 0, allowed_merge_methods = ["rebase"] }
        }
      }
    }
    # 기존 저장소 형태: App ID를 안 준 필수 체크는 integration_id가 null이어야 한다(기존 plan과 같다).
    "fixture-plain" = {
      default_branch    = "main"
      dev_branch_exists = true
      extra_rulesets = {
        "protect-main" = {
          include                = ["refs/heads/main"]
          pull_request           = { required_approving_review_count = 0, allowed_merge_methods = ["merge"] }
          required_status_checks = ["fixture-check"]
        }
      }
    }
  }
}

run "hfd_targets_and_merge_methods" {
  command = plan

  assert {
    condition     = length(github_repository_ruleset.extra) == 3
    error_message = "fixture-hfd 2개 + fixture-plain 1개 = 3개 추가 ruleset이어야 한다."
  }

  assert {
    condition     = github_repository_ruleset.extra["fixture-hfd/protect-main"].conditions[0].ref_name[0].include == tolist(["refs/heads/main"])
    error_message = "HFD protect-main은 refs/heads/main만 대상이어야 한다(~DEFAULT_BRANCH를 쓰지 않는다)."
  }

  assert {
    condition     = github_repository_ruleset.extra["fixture-hfd/protect-dev"].conditions[0].ref_name[0].include == tolist(["refs/heads/dev"])
    error_message = "HFD protect-dev는 refs/heads/dev만 대상이어야 한다."
  }

  assert {
    condition     = github_repository_ruleset.extra["fixture-hfd/protect-main"].rules[0].pull_request[0].allowed_merge_methods == tolist(["merge"])
    error_message = "HFD main은 merge commit만 허용해야 한다(DEC-148: dev -> main 승격)."
  }

  assert {
    condition     = github_repository_ruleset.extra["fixture-hfd/protect-dev"].rules[0].pull_request[0].allowed_merge_methods == tolist(["rebase"])
    error_message = "HFD dev는 rebase만 허용해야 한다(작업 브랜치 -> dev)."
  }

  assert {
    condition     = github_repository_ruleset.extra["fixture-hfd/protect-main"].rules[0].deletion == true && github_repository_ruleset.extra["fixture-hfd/protect-main"].rules[0].non_fast_forward == true
    error_message = "HFD main은 삭제와 force push를 막아야 한다."
  }

  assert {
    condition     = github_repository_ruleset.extra["fixture-hfd/protect-dev"].rules[0].deletion == true && github_repository_ruleset.extra["fixture-hfd/protect-dev"].rules[0].non_fast_forward == true
    error_message = "HFD dev는 삭제와 force push를 막아야 한다."
  }
}

run "hfd_required_check_pinned_to_app" {
  command = plan

  assert {
    condition     = [for c in github_repository_ruleset.extra["fixture-hfd/protect-main"].rules[0].required_status_checks[0].required_check : c.context][0] == "knowledge-check"
    error_message = "HFD main의 필수 체크 context는 knowledge-check여야 한다."
  }

  assert {
    condition     = [for c in github_repository_ruleset.extra["fixture-hfd/protect-main"].rules[0].required_status_checks[0].required_check : c.integration_id][0] == 15368
    error_message = "HFD main의 knowledge-check는 App ID 15368에 고정되어야 한다(기존 28980724와 같은 강도)."
  }

  assert {
    condition     = length(github_repository_ruleset.extra["fixture-hfd/protect-dev"].rules[0].required_status_checks) == 0
    error_message = "HFD dev 규칙에는 필수 체크가 없어야 한다(브리프 범위)."
  }
}

run "existing_rule_without_app_id_renders_null" {
  command = plan

  assert {
    condition     = [for c in github_repository_ruleset.extra["fixture-plain/protect-main"].rules[0].required_status_checks[0].required_check : c.integration_id][0] == null
    error_message = "App ID를 안 준 필수 체크는 integration_id가 null이어야 기존 plan이 바뀌지 않는다."
  }

  assert {
    condition     = [for c in github_repository_ruleset.extra["fixture-plain/protect-main"].rules[0].required_status_checks[0].required_check : c.context][0] == "fixture-check"
    error_message = "기존 필수 체크 context가 그대로 렌더링되어야 한다."
  }
}

run "hfd_default_branch_and_dev_import_target" {
  command = plan

  assert {
    condition     = github_branch_default.this["fixture-hfd"].branch == "main"
    error_message = "HFD 기본 브랜치는 main이어야 한다(DEC-148: 기본 브랜치 변경 없음)."
  }

  assert {
    condition     = length(github_branch.dev) == 2
    error_message = "dev_branch_exists인 저장소 2개가 dev 브랜치 import 대상이어야 한다."
  }
}

run "bad_integration_key_is_rejected" {
  command = plan

  variables {
    repositories = {
      "fixture-bad" = {
        default_branch    = "main"
        dev_branch_exists = true
        extra_rulesets = {
          "protect-main" = {
            include                        = ["refs/heads/main"]
            pull_request                   = { required_approving_review_count = 0, allowed_merge_methods = ["merge"] }
            required_status_checks         = ["knowledge-check"]
            required_check_integration_ids = { "other-check" = 15368 }
          }
        }
      }
    }
  }

  expect_failures = [var.repositories]
}
