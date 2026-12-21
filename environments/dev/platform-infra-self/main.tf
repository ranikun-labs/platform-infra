# platform-infra 자신의 보호 규칙과 기본 브랜치만 관리한다. CI(워크플로)는 이 root를 plan·apply하지 않는다.
# 기본 브랜치는 stage 3 전까지 main, stage 3부터 dev다(RPL-499, 2026-12-21 Owner 승인). stage 3 적용은 README 선행 조건을 먼저 확인한다.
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

# ---- main HEAD 실측 (2단계에서만 읽는다) ----------------------------------------------------------
# dev 시작점은 코드에 하드코딩하지 않는다. Owner 입력(dev_source_sha)과 실제 main HEAD가 같은지 plan에서 확인한다.
data "github_branch" "main" {
  count = var.stage >= 2 ? 1 : 0

  repository = local.repository
  branch     = "main"
}

# 3단계 실제 존재 확인. provider 6.13.0은 없는 브랜치를 오류 없이 빈 값으로 돌려줄 수 있다(추정, 실측 전).
# 그래서 data 객체 존재(length)가 아니라 sha 값이 비었는지로 판정한다. 값이 없으면 github_branch.dev 생성과 3단계 전환을 모두 막는다.
data "github_branch" "dev" {
  count = var.stage >= 3 ? 1 : 0

  repository = local.repository
  branch     = "dev"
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

    # source_sha는 생성 시점 값이다. 3단계에서 입력을 비우거나 main이 움직여도 dev를 교체(prevent_destroy로 실패)하지 않게 무시한다.
    ignore_changes = [source_sha]

    precondition {
      condition     = var.stage >= 3 || var.dev_source_sha != null
      error_message = "stage 2는 dev_source_sha(main의 40자리 커밋 SHA)가 필요하다. Owner가 확정한 승인 SHA를 넣는다."
    }

    # 형식 검사만으로는 임의 커밋을 막지 못한다. 2단계 생성 시점에 실제 main HEAD와 입력값이 같아야 한다.
    # 3단계부터는 main이 움직여도 막지 않는다(생성은 이미 끝났다. main 이동은 dev 기준 실행을 막는 사유가 아니다).
    precondition {
      condition     = var.stage >= 3 || var.dev_source_sha == data.github_branch.main[0].sha
      error_message = "dev_source_sha가 현재 main HEAD와 다르다. #101 병합 후 Owner가 확인한 main HEAD SHA를 넣는다."
    }

    # 3단계에서 dev가 GitHub에 없으면 이 리소스를 새로 만들지 않는다(검증 없는 생성 회귀 차단).
    # stage 3에서는 dev 존재 확인이 이 precondition의 역할이다. main 이동은 막지 않는다(위 줄).
    precondition {
      condition     = var.stage < 3 || try(length(data.github_branch.dev[0].sha), 0) > 0
      error_message = "stage 3인데 GitHub에서 dev 브랜치 sha를 읽지 못했다. dev가 없거나 조회가 빈 값이다. plan에 github_branch.dev create가 보이면 중단한다. 2단계를 먼저 완료한다."
    }
  }
}

# ---- 기본 브랜치 (1단계 import: main. 3단계: dev로 전환) ----------------------------------------------
# 기본 브랜치 전환의 효과: workflow_dispatch 기본 ref와 저장소 기본 화면이 dev가 된다. main 전용 job은 기본 ref에서 건너뛴다.
# 되돌리기: stage를 2로 낮추면 default_branch가 main으로 돌아간다(이 리소스는 prevent_destroy).
resource "github_branch_default" "this" {
  repository = local.repository
  branch     = local.default_branch

  depends_on = [github_repository_ruleset.protect_dev, github_branch.dev]

  lifecycle {
    prevent_destroy = true

    # 3단계는 dev 브랜치의 sha를 GitHub에서 실제로 읽었을 때만 허용한다(data 객체 존재가 아니라 sha 값으로 판정).
    # protect-dev는 config 존재만 본다(stage 2에서 같이 만들어진다). 실제 보호 효력은 README §6 읽기 확인으로 본다.
    # 한계: state가 아니라 GitHub 상태로 1단계 직후 3단계 실행을 막을 수 없다. 단계 순서는 README와 Owner 실행 절차가 지킨다.
    precondition {
      condition     = var.stage < 3 || (try(length(data.github_branch.dev[0].sha), 0) > 0 && length(github_repository_ruleset.protect_dev) == 1)
      error_message = "stage 3은 dev 브랜치(stage 2 생성)와 protect-dev가 먼저 있어야 한다. README 3단계 선행 조건을 확인한다."
    }
  }
}

# ---- protect-develop (4단계 import 전용, 실측 ID 28547607) ------------------------------------------
# 4단계에서만 state에 편입한다(stage 4 이전에는 주소가 없다). 현재 stage 4는 validation이 막는다(별도 Owner 승인 전 실행 불가). 주소 유지를 위해 정의는 남긴다. 본문은 실측과 같다(include refs/heads/develop, rebase).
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
