# platform-infra 자기 보호 root 검증. mock provider라 GitHub를 호출하지 않는다.
# 검사: 1단계 protect-main이 실측 규칙과 같은지, include가 refs/heads/main인지, 2단계 protect-dev 대상이 dev인지,
# 기본 브랜치 기본값(main)과 3단계 전환, protect-develop이 4단계 전에는 관리되지 않는지, 잘못된 stage 거부.
# 실측 기준: 2026-12-16 gh api repos/ranikun-labs/platform-infra/rulesets/28547545 (protect-main), 28547607 (protect-develop).
mock_provider "github" {}

run "stage1_protect_main_matches_live" {
  command = plan

  variables {
    stage = 1
  }

  override_data {
    target = data.github_branch.main
    values = {
      sha = "8676047c33e479b84749fa39d384a1ef13e39540"
    }
  }

  override_resource {
    target = github_repository_ruleset.protect_main
  }

  override_resource {
    target = github_branch_default.this
  }

  assert {
    condition     = github_repository_ruleset.protect_main.conditions[0].ref_name[0].include == tolist(["refs/heads/main"])
    error_message = "protect-main은 refs/heads/main만 대상이어야 한다(실측 ~DEFAULT_BRANCH에서 바꾼 값)."
  }

  assert {
    condition     = length(github_repository_ruleset.protect_main.conditions[0].ref_name[0].exclude) == 0
    error_message = "protect-main exclude는 비어 있어야 한다(실측 빈 목록)."
  }

  assert {
    condition     = github_repository_ruleset.protect_main.target == "branch" && github_repository_ruleset.protect_main.enforcement == "active"
    error_message = "protect-main은 branch 대상이고 active여야 한다(실측 일치)."
  }

  assert {
    condition     = github_repository_ruleset.protect_main.rules[0].deletion == true && github_repository_ruleset.protect_main.rules[0].non_fast_forward == true
    error_message = "protect-main은 deletion과 non_fast_forward가 켜져 있어야 한다(실측 일치)."
  }

  assert {
    condition = (
      github_repository_ruleset.protect_main.rules[0].pull_request[0].allowed_merge_methods == tolist(["merge"]) &&
      github_repository_ruleset.protect_main.rules[0].pull_request[0].required_approving_review_count == 0 &&
      github_repository_ruleset.protect_main.rules[0].pull_request[0].dismiss_stale_reviews_on_push == false &&
      github_repository_ruleset.protect_main.rules[0].pull_request[0].require_code_owner_review == false &&
      github_repository_ruleset.protect_main.rules[0].pull_request[0].require_last_push_approval == false &&
      github_repository_ruleset.protect_main.rules[0].pull_request[0].required_review_thread_resolution == false
    )
    error_message = "protect-main PR 규칙 파라미터가 실측(merge만, 승인 0, 나머지 false)과 달라졌다."
  }

  assert {
    condition     = length(github_repository_ruleset.protect_main.bypass_actors) == 0
    error_message = "protect-main bypass_actors는 비어 있어야 한다(실측 빈 목록)."
  }

  assert {
    condition     = length(github_repository_ruleset.protect_dev) == 0
    error_message = "1단계에는 protect-dev를 만들면 안 된다."
  }

  assert {
    condition     = github_branch_default.this.branch == "main"
    error_message = "1단계 기본 브랜치 기본값은 main이어야 한다."
  }

  assert {
    condition     = length(github_repository_ruleset.legacy_develop) == 0
    error_message = "1단계에는 protect-develop이 관리되면 안 된다(4단계 전)."
  }
}

run "stage2_protect_dev_targets_dev_only" {
  command = plan

  variables {
    stage          = 2
    dev_source_sha = "8676047c33e479b84749fa39d384a1ef13e39540"
  }

  override_data {
    target = data.github_branch.main
    values = {
      sha = "8676047c33e479b84749fa39d384a1ef13e39540"
    }
  }

  override_resource {
    target = github_repository_ruleset.protect_main
  }

  override_resource {
    target = github_branch_default.this
  }

  assert {
    condition     = github_repository_ruleset.protect_dev[0].conditions[0].ref_name[0].include == tolist(["refs/heads/dev"])
    error_message = "protect-dev는 refs/heads/dev만 대상이어야 한다."
  }

  assert {
    condition     = github_repository_ruleset.protect_dev[0].rules[0].pull_request[0].allowed_merge_methods == tolist(["rebase"])
    error_message = "protect-dev 병합 방식은 rebase 하나여야 한다."
  }

  assert {
    condition     = github_repository_ruleset.protect_dev[0].rules[0].deletion == true && github_repository_ruleset.protect_dev[0].rules[0].non_fast_forward == true
    error_message = "protect-dev는 삭제와 force push를 막아야 한다."
  }

  assert {
    condition     = github_branch_default.this.branch == "main"
    error_message = "2단계에서도 기본 브랜치는 main이어야 한다(3단계 전)."
  }

  assert {
    condition     = github_repository_ruleset.protect_dev[0].rules[0].pull_request[0].required_approving_review_count == 0 && length(github_repository_ruleset.protect_dev[0].bypass_actors) == 0
    error_message = "protect-dev는 승인 0, bypass 0이어야 한다(required check·bypass는 Owner Gate)."
  }

  assert {
    condition     = length(github_repository_ruleset.legacy_develop) == 0
    error_message = "2단계에서도 protect-develop은 관리되지 않아야 한다(4단계 전, develop 무변경)."
  }
}

run "stage2_dev_branch_from_main_pinned_sha" {
  command = plan

  variables {
    stage          = 2
    dev_source_sha = "8676047c33e479b84749fa39d384a1ef13e39540"
  }

  override_data {
    target = data.github_branch.main
    values = {
      sha = "8676047c33e479b84749fa39d384a1ef13e39540"
    }
  }

  override_resource {
    target = github_repository_ruleset.protect_main
  }

  override_resource {
    target = github_branch_default.this
  }

  assert {
    condition     = length(github_branch.dev) == 1 && github_branch.dev[0].branch == "dev" && github_branch.dev[0].source_branch == "main"
    error_message = "dev 브랜치는 main에서 만들어져야 한다(source_branch = main)."
  }

  assert {
    condition     = github_branch.dev[0].source_sha == "8676047c33e479b84749fa39d384a1ef13e39540"
    error_message = "dev 시작점 SHA는 입력한 고정 SHA여야 한다."
  }

  assert {
    condition     = github_branch_default.this.branch == "main"
    error_message = "dev 생성 단계에서 기본 브랜치를 바꾸면 안 된다."
  }
}

run "stage2_requires_source_sha" {
  command = plan

  variables {
    stage = 2
  }

  override_data {
    target = data.github_branch.main
    values = {
      sha = "8676047c33e479b84749fa39d384a1ef13e39540"
    }
  }

  override_resource {
    target = github_repository_ruleset.protect_main
  }

  override_resource {
    target = github_branch_default.this
  }

  expect_failures = [
    github_branch.dev,
  ]
}

run "stage1_has_no_dev_branch" {
  command = plan

  override_data {
    target = data.github_branch.main
    values = {
      sha = "8676047c33e479b84749fa39d384a1ef13e39540"
    }
  }

  override_resource {
    target = github_repository_ruleset.protect_main
  }

  override_resource {
    target = github_branch_default.this
  }

  assert {
    condition     = length(github_branch.dev) == 0
    error_message = "1단계에는 dev 브랜치를 만들면 안 된다(2단계 전)."
  }
}

run "invalid_source_sha_rejected" {
  command = plan

  variables {
    stage          = 2
    dev_source_sha = "main"
  }

  override_data {
    target = data.github_branch.main
    values = {
      sha = "8676047c33e479b84749fa39d384a1ef13e39540"
    }
  }

  override_resource {
    target = github_repository_ruleset.protect_main
  }

  override_resource {
    target = github_branch_default.this
  }

  expect_failures = [
    var.dev_source_sha,
  ]
}

run "stage3_default_branch_is_dev" {
  command = plan

  variables {
    stage          = 3
    dev_source_sha = "8676047c33e479b84749fa39d384a1ef13e39540"
  }

  override_data {
    target = data.github_branch.dev
    values = {
      sha = "8676047c33e479b84749fa39d384a1ef13e39540"
    }
  }

  override_data {
    target = data.github_branch.main
    values = {
      sha = "8676047c33e479b84749fa39d384a1ef13e39540"
    }
  }

  override_resource {
    target = github_repository_ruleset.protect_main
  }

  override_resource {
    target = github_branch_default.this
  }

  assert {
    condition     = github_branch_default.this.branch == "dev"
    error_message = "stage 3 기본 브랜치는 dev여야 한다(RPL-499 Owner 승인)."
  }

  assert {
    condition     = length(github_branch.dev) == 1 && length(github_repository_ruleset.protect_dev) == 1
    error_message = "stage 3은 dev 브랜치와 protect-dev가 관리 대상이어야 한다(선행 조건)."
  }

  assert {
    condition     = length(github_repository_ruleset.legacy_develop) == 0
    error_message = "stage 3에서도 protect-develop은 관리되지 않아야 한다(4단계 전)."
  }
}

run "stage3_main_moved_after_dev_created_still_plans" {
  command = plan

  variables {
    stage          = 3
    dev_source_sha = "8676047c33e479b84749fa39d384a1ef13e39540"
  }

  # main이 생성 시점 SHA에서 움직였다(음성 조건). stage 3은 main 이동으로 막지 않는다. dev는 이미 생성됐다.
  override_data {
    target = data.github_branch.main
    values = {
      sha = "1111111111111111111111111111111111111111"
    }
  }

  override_data {
    target = data.github_branch.dev
    values = {
      sha = "8676047c33e479b84749fa39d384a1ef13e39540"
    }
  }

  override_resource {
    target = github_repository_ruleset.protect_main
  }

  override_resource {
    target = github_branch_default.this
  }

  assert {
    condition     = github_branch_default.this.branch == "dev"
    error_message = "main이 움직여도 stage 3 기본 브랜치는 dev여야 한다."
  }
}

run "stage3_dev_missing_blocks_create_and_default" {
  command = plan

  variables {
    stage          = 3
    dev_source_sha = "8676047c33e479b84749fa39d384a1ef13e39540"
  }

  override_data {
    target = data.github_branch.main
    values = {
      sha = "8676047c33e479b84749fa39d384a1ef13e39540"
    }
  }

  # dev가 없을 때의 빈 조회 결과(음성 조건). 빈 sha는 github_branch.dev 생성과 기본 브랜치 전환을 모두 막아야 한다.
  override_data {
    target = data.github_branch.dev
    values = {
      sha = ""
    }
  }

  override_resource {
    target = github_repository_ruleset.protect_main
  }

  # github_branch_default는 depends_on로 github_branch.dev 뒤에 있어 평가되지 않는다(실패 전파). 기본 브랜치 전환도 막힌다.
  expect_failures = [
    github_branch.dev,
  ]
}

run "stage2_main_moved_is_rejected" {
  command = plan

  variables {
    stage          = 2
    dev_source_sha = "8676047c33e479b84749fa39d384a1ef13e39540"
  }

  override_data {
    target = data.github_branch.main
    values = {
      sha = "1111111111111111111111111111111111111111"
    }
  }

  override_resource {
    target = github_repository_ruleset.protect_main
  }

  override_resource {
    target = github_branch_default.this
  }

  expect_failures = [
    github_branch.dev,
  ]
}

run "stage4_rejected_without_owner_approval" {
  command = plan

  variables {
    stage          = 4
    dev_source_sha = "8676047c33e479b84749fa39d384a1ef13e39540"
  }

  override_data {
    target = data.github_branch.main
    values = {
      sha = "8676047c33e479b84749fa39d384a1ef13e39540"
    }
  }

  override_resource {
    target = github_repository_ruleset.protect_main
  }

  override_resource {
    target = github_branch_default.this
  }

  expect_failures = [
    var.stage,
  ]
}

run "stage2_sha_not_main_head_rejected" {
  command = plan

  variables {
    stage          = 2
    dev_source_sha = "0123456789abcdef0123456789abcdef01234567"
  }

  override_data {
    target = data.github_branch.main
    values = {
      sha = "8676047c33e479b84749fa39d384a1ef13e39540"
    }
  }

  override_resource {
    target = github_repository_ruleset.protect_main
  }

  override_resource {
    target = github_branch_default.this
  }

  expect_failures = [
    github_branch.dev,
  ]
}

run "stage1_default_branch_is_main" {
  command = plan

  variables {
    stage = 1
  }

  override_data {
    target = data.github_branch.main
    values = {
      sha = "8676047c33e479b84749fa39d384a1ef13e39540"
    }
  }

  override_resource {
    target = github_repository_ruleset.protect_main
  }

  override_resource {
    target = github_branch_default.this
  }

  assert {
    condition     = github_branch_default.this.branch == "main"
    error_message = "stage 1 기본 브랜치는 main이어야 한다."
  }
}

run "default_stage_is_one" {
  command = plan

  override_data {
    target = data.github_branch.main
    values = {
      sha = "8676047c33e479b84749fa39d384a1ef13e39540"
    }
  }

  override_resource {
    target = github_repository_ruleset.protect_main
  }

  override_resource {
    target = github_branch_default.this
  }

  assert {
    condition     = github_branch_default.this.branch == "main" && length(github_repository_ruleset.protect_dev) == 0
    error_message = "stage 기본값은 1이어야 한다."
  }
}

run "invalid_stage_rejected" {
  command = plan

  variables {
    stage = 5
  }

  override_data {
    target = data.github_branch.main
    values = {
      sha = "8676047c33e479b84749fa39d384a1ef13e39540"
    }
  }

  override_resource {
    target = github_repository_ruleset.protect_main
  }

  override_resource {
    target = github_branch_default.this
  }

  expect_failures = [
    var.stage,
  ]
}
