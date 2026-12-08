locals {
  owner = "ranikun-labs"

  # 저장소별 environment를 1:1 키로 펼친다.
  environments = {
    for item in flatten([
      for repo, cfg in var.repositories : [
        for env in cfg.environments : { key = "${repo}/${env}", repo = repo, env = env }
      ]
    ]) : item.key => item
  }

  # dev 브랜치 리소스 대상: 이미 있는 것(import) 또는 생성 플래그가 켜진 것.
  dev_branch_repos = {
    for repo, cfg in var.repositories : repo => cfg if cfg.dev_branch_exists || cfg.create_dev_branch
  }

  dev_ruleset_repos = {
    for repo, cfg in var.repositories : repo => cfg if cfg.dev_ruleset_enabled
  }
}

# ---- 기본 브랜치: 현재 값을 그대로 표현한다 (1단계에서는 바꾸지 않는다) --------------------------

resource "github_branch_default" "this" {
  for_each   = var.repositories
  repository = each.key
  branch     = each.value.default_branch

  # import된 기존 리소스. 설정 목록에서 빠져도 삭제되지 않게 막는다(기본 브랜치 변경은 PR로만).
  lifecycle {
    prevent_destroy = true
  }
}

# ---- dev 브랜치 --------------------------------------------------------------------------------

resource "github_branch" "dev" {
  for_each      = local.dev_branch_repos
  repository    = each.key
  branch        = "dev"
  source_branch = each.value.dev_source_branch

  lifecycle {
    prevent_destroy = true
  }
}

# ---- environment: 워크플로 environment 이름 기준. 리뷰어·배포 브랜치는 변수로 둔다 -------------------

resource "github_repository_environment" "this" {
  for_each    = local.environments
  repository  = each.value.repo
  environment = each.value.env

  dynamic "reviewers" {
    for_each = length(var.environment_reviewer_user_ids) > 0 ? [1] : []
    content {
      users = var.environment_reviewer_user_ids
    }
  }

  dynamic "deployment_branch_policy" {
    for_each = var.environment_deployment_branches == null ? [] : [1]
    content {
      protected_branches     = false
      custom_branch_policies = true
    }
  }

  # 환경 삭제는 그 환경의 secrets·variables·보호 규칙까지 지운다. 목록에서 빼도 삭제되지 않게 막는다.
  lifecycle {
    prevent_destroy = true
  }
}

# environment 허용 브랜치 목록: 브랜치마다 리소스 1개(custom 정책 항목).
locals {
  environment_branch_policies = var.environment_deployment_branches == null ? {} : {
    for item in flatten([
      for env_key, env in local.environments : [
        for branch in var.environment_deployment_branches : { key = "${env_key}/${branch}", env_key = env_key, branch = branch }
      ]
    ]) : item.key => item
  }
}

resource "github_repository_environment_deployment_policy" "this" {
  for_each       = local.environment_branch_policies
  repository     = github_repository_environment.this[each.value.env_key].repository
  environment    = github_repository_environment.this[each.value.env_key].environment
  branch_pattern = each.value.branch
}

# ---- dev 보호 ruleset: 삭제 금지, force push 금지, PR 필수 ---------------------------------------

resource "github_repository_ruleset" "dev" {
  for_each    = local.dev_ruleset_repos
  repository  = each.key
  name        = "dev-protection"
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
      required_approving_review_count = var.dev_required_approvals
    }

    dynamic "required_status_checks" {
      for_each = length(each.value.required_status_checks) > 0 ? [1] : []
      content {
        dynamic "required_check" {
          for_each = each.value.required_status_checks
          content {
            context = required_check.value
          }
        }
      }
    }
  }
}
