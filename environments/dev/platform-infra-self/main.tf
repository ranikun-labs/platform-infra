# platform-infra 자신의 보호 규칙과 기본 브랜치만 관리한다. CI(워크플로)는 이 root를 plan·apply하지 않는다.
# 기본 브랜치는 stage 3부터 dev다. 그 전에는 main이다.
locals {
  repository     = "platform-infra"
  default_branch = var.stage >= 3 ? "dev" : "main"
}

# ---- protect-main (실측 ID 28547545): include만 ~DEFAULT_BRANCH에서 refs/heads/main으로 바꾼다. 나머지는 실측과 같다. ----
# 실측 원본: 이 PR 작성 시점 gh api repos/ranikun-labs/platform-infra/rulesets/28547545 (import 전 보존 기준).
# provider 6.13.0이 표현하지 못하는 속성 require_extra_approval_for_unattributed_changes(실측 false)는 여기 없다.
# 그래서 apply 후 JSON diff로 보존을 확인해야 한다(README "보존 속성 검증").
resource "github_repository_ruleset" "protect_main" {
  repository  = local.repository
  name        = "protect-main"
  target      = "branch"
  enforcement = "active"

  conditions {
    ref_name {
      include = ["refs/heads/main"]
      exclude = []
    }
  }

  rules {
    deletion         = true
    non_fast_forward = true

    pull_request {
      required_approving_review_count   = 0
      dismiss_stale_reviews_on_push     = false
      require_code_owner_review         = false
      require_last_push_approval        = false
      required_review_thread_resolution = false
      allowed_merge_methods             = ["merge"]
    }
  }

  lifecycle {
    prevent_destroy = true
  }
}

# ---- protect-dev (2단계 신규): 삭제 금지, force push 금지, PR 필수(병합 방식 rebase) -------------------
# ruleset은 ref 패턴 대상이라 dev 브랜치가 없어도 만들 수 있다. 다만 효력 확인은 README의 절차로 한다.
resource "github_repository_ruleset" "protect_dev" {
  count = var.stage >= 2 ? 1 : 0

  repository  = local.repository
  name        = "protect-dev"
  target      = "branch"
  enforcement = "active"

  conditions {
    ref_name {
      include = ["refs/heads/dev"]
      exclude = []
    }
  }

  rules {
    deletion         = true
    non_fast_forward = true

    pull_request {
      required_approving_review_count   = 0
      dismiss_stale_reviews_on_push     = false
      require_code_owner_review         = false
      require_last_push_approval        = false
      required_review_thread_resolution = false
      allowed_merge_methods             = ["rebase"]
    }
  }

  lifecycle {
    prevent_destroy = true
  }
}

# ---- dev 브랜치 (2단계 생성, main의 고정 SHA에서) -----------------------------------------------------
# 순서: protect-dev가 먼저 생겨야 dev가 보호 없이 존재하는 창이 없다(depends_on). 시작점은 main의 dev_source_sha 커밋이다.
# 기본 브랜치는 3단계 전까지 main이므로 이 리소스는 default_branch를 바꾸지 않는다.
# 되돌리기: 이 리소스는 prevent_destroy다. 삭제는 Owner가 별도 승인 후 수동 또는 별도 PR로 한다.
resource "github_branch" "dev" {
  count = var.stage >= 2 ? 1 : 0

  repository    = local.repository
  branch        = "dev"
  source_branch = "main"
  source_sha    = var.dev_source_sha

  depends_on = [github_repository_ruleset.protect_dev]

  lifecycle {
    prevent_destroy = true

    precondition {
      condition     = var.dev_source_sha != null
      error_message = "stage 2는 dev_source_sha(main의 40자리 커밋 SHA)가 필요하다. #99 병합 확인 후 main HEAD를 기록해 넣는다."
    }
  }
}

# ---- 기본 브랜치 (1단계 import, 3단계에서 dev로 변경) ----------------------------------------------
resource "github_branch_default" "this" {
  repository = local.repository
  branch     = local.default_branch

  # 3단계에서 기본 브랜치를 dev로 바꾸기 전에 protect-dev와 dev 브랜치가 먼저 있어야 한다(같은 plan에서 순서 보장).
  depends_on = [github_repository_ruleset.protect_dev, github_branch.dev]

  lifecycle {
    prevent_destroy = true
  }
}

# ---- protect-develop (4단계 import 전용, 실측 ID 28547607) ------------------------------------------
# 4단계에서만 state에 편입한다(stage 4 이전에는 주소가 없다). 본문은 실측과 같다(include refs/heads/develop, rebase).
# 삭제는 이 PR에 넣지 않는다. 별도 PR에서 removed 블록(destroy)으로 한다.
resource "github_repository_ruleset" "legacy_develop" {
  for_each = var.stage >= 4 ? toset(["develop"]) : toset([])

  repository  = local.repository
  name        = "protect-develop"
  target      = "branch"
  enforcement = "active"

  conditions {
    ref_name {
      include = ["refs/heads/develop"]
      exclude = []
    }
  }

  rules {
    deletion         = true
    non_fast_forward = true

    pull_request {
      required_approving_review_count   = 0
      dismiss_stale_reviews_on_push     = false
      require_code_owner_review         = false
      require_last_push_approval        = false
      required_review_thread_resolution = false
      allowed_merge_methods             = ["rebase"]
    }
  }

  lifecycle {
    prevent_destroy = true
  }
}
