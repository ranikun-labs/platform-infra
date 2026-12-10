# 추가 ruleset 배선 검증(RPL-499, oh-my-ai). mock provider라 GitHub를 호출하지 않는다.
# 검사: oh-my-ai에는 protect-main·protect-dev 두 개만 있고 master를 대상으로 하지 않는지(master 보호는 Terraform 밖에서 관리, 런북 16번),
#       대상 ref, 병합 방식, 필수 체크, 기존 저장소가 영향을 받지 않는지, generic ruleset_id 입력이 받아들여지는지.
# import 블록은 루트에만 쓸 수 있어 여기서 검사하지 않는다(루트 validate와 런북이 확인한다).
mock_provider "github" {}

variables {
  repositories = {
    "oh-my-ai" = {
      default_branch    = "master"
      dev_branch_exists = true
      extra_rulesets = {
        "protect-main" = {
          include                = ["refs/heads/main"]
          pull_request           = { required_approving_review_count = 0, allowed_merge_methods = ["merge"] }
          required_status_checks = ["All scripts/test-* on Node 22", "validate-source"]
        }
        "protect-dev" = {
          include                = ["refs/heads/dev"]
          pull_request           = { required_approving_review_count = 0, allowed_merge_methods = ["rebase"] }
          required_status_checks = ["All scripts/test-* on Node 22", "validate-source"]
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

# 대상 ref: oh-my-ai의 추가 ruleset은 main과 dev 두 개뿐이고, 둘 다 master를 가리키지 않는다.
run "targets_are_exact" {
  command = plan

  assert {
    condition     = length(github_repository_ruleset.extra) == 2
    error_message = "oh-my-ai 추가 ruleset은 protect-main과 protect-dev 두 개여야 한다(protect-master는 Terraform 밖이다)."
  }

  assert {
    condition     = !contains(keys(github_repository_ruleset.extra), "oh-my-ai/protect-master")
    error_message = "protect-master가 Terraform 코드에 있으면 안 된다(provider가 require_extra_approval_for_unattributed_changes를 지원하지 않는다)."
  }

  assert {
    condition     = github_repository_ruleset.extra["oh-my-ai/protect-main"].conditions[0].ref_name[0].include == tolist(["refs/heads/main"])
    error_message = "protect-main은 refs/heads/main만 대상이어야 한다."
  }

  assert {
    condition     = github_repository_ruleset.extra["oh-my-ai/protect-dev"].conditions[0].ref_name[0].include == tolist(["refs/heads/dev"])
    error_message = "protect-dev는 refs/heads/dev만 대상이어야 한다."
  }

  assert {
    condition     = alltrue([for k, r in github_repository_ruleset.extra : !contains(r.conditions[0].ref_name[0].include, "refs/heads/master") && length(r.conditions[0].ref_name[0].exclude) == 0])
    error_message = "oh-my-ai 추가 ruleset 어디에도 refs/heads/master가 없어야 한다(~DEFAULT_BRANCH 포함 금지)."
  }

  assert {
    condition     = alltrue([for k, r in github_repository_ruleset.extra : r.target == "branch" && r.enforcement == "active"])
    error_message = "모든 추가 ruleset은 branch 대상이며 active여야 한다."
  }
}

# 병합 방식: main은 merge, dev는 rebase.
run "merge_methods_match" {
  command = plan

  assert {
    condition     = github_repository_ruleset.extra["oh-my-ai/protect-main"].rules[0].pull_request[0].allowed_merge_methods == tolist(["merge"])
    error_message = "protect-main 병합 방식은 merge 하나여야 한다."
  }

  assert {
    condition     = github_repository_ruleset.extra["oh-my-ai/protect-dev"].rules[0].pull_request[0].allowed_merge_methods == tolist(["rebase"])
    error_message = "protect-dev 병합 방식은 rebase 하나여야 한다."
  }
}

# 필수 상태 체크: main·dev ruleset 모두 같은 두 체크를 요구한다(이름이 정확해야 한다).
# required_check는 set 타입이라 인덱스 대신 context 집합을 비교한다.
run "required_checks_are_exact" {
  command = plan

  assert {
    condition     = alltrue([for k in ["oh-my-ai/protect-main", "oh-my-ai/protect-dev"] : length(github_repository_ruleset.extra[k].rules[0].required_status_checks[0].required_check) == 2])
    error_message = "main·dev ruleset 모두 필수 체크가 정확히 2개여야 한다."
  }

  assert {
    condition     = toset([for c in github_repository_ruleset.extra["oh-my-ai/protect-main"].rules[0].required_status_checks[0].required_check : c.context]) == toset(["All scripts/test-* on Node 22", "validate-source"])
    error_message = "protect-main 필수 체크 이름이 master 보호와 같은 두 개여야 한다."
  }

  assert {
    condition     = toset([for c in github_repository_ruleset.extra["oh-my-ai/protect-dev"].rules[0].required_status_checks[0].required_check : c.context]) == toset(["All scripts/test-* on Node 22", "validate-source"])
    error_message = "protect-dev 필수 체크가 master 보호와 같아야 한다."
  }
}

# update 규칙(push 차단)은 master에만 쓰는 옵션이다. master ruleset이 Terraform 밖에 있으므로, 여기 있는 main·dev에는 없어야 한다.
run "no_update_rule_on_main_or_dev" {
  command = plan

  assert {
    condition     = github_repository_ruleset.extra["oh-my-ai/protect-main"].rules[0].update == false && github_repository_ruleset.extra["oh-my-ai/protect-dev"].rules[0].update == false
    error_message = "update 규칙은 main·dev에 없어야 한다(릴리스 흐름이 막힌다)."
  }

  assert {
    condition     = github_repository_ruleset.extra["oh-my-ai/protect-main"].rules[0].deletion == true && github_repository_ruleset.extra["oh-my-ai/protect-main"].rules[0].non_fast_forward == true && github_repository_ruleset.extra["oh-my-ai/protect-dev"].rules[0].deletion == true && github_repository_ruleset.extra["oh-my-ai/protect-dev"].rules[0].non_fast_forward == true
    error_message = "protect-main과 protect-dev는 deletion과 non_fast_forward를 가져야 한다."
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
    condition     = length(github_branch_default.this) == 2 && github_branch_default.this["oh-my-ai"].branch == "master"
    error_message = "기본 브랜치는 저장소 수만큼 있고 oh-my-ai 기본 브랜치는 master여야 한다(1단계에서는 바꾸지 않는다)."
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
      "oh-my-ai" = {
        default_branch    = "master"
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
      "oh-my-ai" = {
        default_branch    = "master"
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
