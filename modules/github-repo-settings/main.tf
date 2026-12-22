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

  # dev ruleset 대상: 켜져 있고(dev_ruleset_enabled) 기존 ruleset ID가 주어졌거나 새로 만들기로(dev_ruleset_create) 명시한 저장소만.
  # 둘 다 아니면 리소스를 만들지 않는다(실수로 새 ruleset을 생성하는 사고를 막는다).
  dev_ruleset_repos = {
    for repo, cfg in var.repositories : repo => cfg
    if cfg.rulesets_enabled && cfg.dev_ruleset_enabled && (cfg.dev_ruleset_create || contains(keys(var.dev_ruleset_ids), repo))
  }

  # 배포 브랜치 정책: 키는 "저장소/environment/브랜치". 브랜치 이름에는 ':'가 들어갈 수 없다(git 규칙).
  deployment_policies = {
    for item in flatten([
      for repo, cfg in var.repositories : [
        for env, branches in cfg.environment_branches : [
          for branch in branches : { key = "${repo}/${env}/${branch}", repo = repo, env = env, branch = branch }
        ]
      ]
    ]) : item.key => item
  }

  # 배포 브랜치 정책 대상: 정책 ID가 주어진 키, 또는 관리 대상(managed) environment에 속한 키.
  # 관리 대상 environment는 custom_branch_policies=true라 허용 브랜치가 0개면 배포가 전부 거부되므로 정책을 새로 만든다.
  # 그 밖의 ID 없는 키는 리소스를 만들지 않는다(추정 금지). import 블록은 여전히 ID가 있는 키만 가져온다.
  managed_deployment_policies = {
    for key, item in local.deployment_policies : key => item
    if contains(keys(var.deployment_policy_ids), key) || contains(keys(local.managed_environments), "${item.repo}/${item.env}")
  }

  # 보호 관리 대상 environment(opt-in): managed_environment_protection에 적힌 것만. 키 형식은 "저장소/environment".
  managed_environments = {
    for item in flatten([
      for repo, cfg in var.repositories : [
        for env, p in cfg.managed_environment_protection : { key = "${repo}/${env}", repo = repo, env = env, p = p }
      ]
    ]) : item.key => item
  }

  # 기존 environment 리소스(this)는 보호 관리 대상을 뺀 나머지만 가진다. 관리 대상은 아래 managed 리소스가 만든다.
  # 그래서 이미 import된 다른 environment의 주소·plan은 바뀌지 않는다.
  unmanaged_environments = {
    for key, item in local.environments : key => item
    if !contains(keys(local.managed_environments), key)
  }

  # 라벨: 키는 "저장소/라벨 이름".
  labels = {
    for item in flatten([
      for repo, cfg in var.repositories : [
        for name, l in cfg.labels : { key = "${repo}/${name}", repo = repo, name = name, l = l }
      ]
    ]) : item.key => item
  }

}

# ---- 기본 브랜치: 현재 값을 그대로 표현한다 (1단계에서는 바꾸지 않는다) --------------------------

resource "github_branch_default" "this" {
  for_each   = var.repositories
  repository = each.key
  branch     = each.value.default_branch

  # 기본 브랜치가 dev인 저장소는 dev 브랜치를 Terraform이 만들 때 먼저 만들어져야 한다.
  depends_on = [github_branch.dev]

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
  for_each    = local.unmanaged_environments
  repository  = each.value.repo
  environment = each.value.env

  # reviewers, 배포 브랜치 정책, 우회 허용, 자가 검토 금지, 대기 시간은 1단계에서 관리하지 않는다(현재 값을 읽을 수 없어 403).
  # 덮어쓰면 기존 보호가 약해진다. 그래서 무시한다.
  # 나중에 관리하려면 현재 값을 확인한 뒤 이 줄을 지우고 값을 코드에 넣는 PR을 연다.
  lifecycle {
    prevent_destroy = true
    ignore_changes  = [reviewers, deployment_branch_policy, can_admins_bypass, prevent_self_review, wait_timer]
  }
}

# ---- 보호 관리 environment(opt-in): 리뷰어·자가 검토 금지·우회 허용을 코드로 관리한다 ---------------------
# managed_environment_protection에 있는 environment만 여기서 만든다. 기존 this 리소스와 달리 아래 값을 실제로 맞춘다.
# 배포 브랜치 정책(environment_branches)이 효과를 내려면 custom_branch_policies가 true여야 해서 여기서 켠다.
# 주의: 이미 있는 environment도 provider가 PUT으로 덮어쓰며, plan에는 "create"로 표시된다.
# apply 전에 environment가 GitHub에 없음을 확인한다(없어야 정상). 있다면 reviewers 차이를 plan에서 확인한 뒤 진행한다.
# 한계: 기존 environment를 managed로 옮기려면 moved 블록이나 import가 필요하다(이 PR은 새 environment만 다룬다).

resource "github_repository_environment" "managed" {
  for_each            = local.managed_environments
  repository          = each.value.repo
  environment         = each.value.env
  prevent_self_review = each.value.p.prevent_self_review
  can_admins_bypass   = each.value.p.can_admins_bypass

  reviewers {
    users = each.value.p.reviewer_user_ids
  }

  deployment_branch_policy {
    protected_branches     = false
    custom_branch_policies = true
  }

  lifecycle {
    prevent_destroy = true
  }
}

# ---- 저장소 라벨: 워크플로가 붙이는 라벨을 코드로 둔다 -------------------------------------------------

resource "github_issue_label" "this" {
  for_each    = local.labels
  repository  = each.value.repo
  name        = each.value.name
  color       = each.value.l.color
  description = each.value.l.description

  lifecycle {
    prevent_destroy = true
  }
}

# ---- dev 보호 ruleset: 삭제 금지, force push 금지, PR 필수 ---------------------------------------

resource "github_repository_ruleset" "dev" {
  for_each    = local.dev_ruleset_repos
  repository  = each.key
  name        = "dev-protection"
  target      = "branch"
  enforcement = "active"

  # 첫 reconcile은 import만 한다. 기존 보호를 덮어쓰지 않도록 규칙 본문은 무시한다.
  # 실제 값을 확인한 뒤 ignore_changes를 지우는 변경은 별도 PR로 한다.
  lifecycle {
    prevent_destroy = true
    ignore_changes  = [rules, bypass_actors, conditions, enforcement]
  }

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

# ---- environment 배포 브랜치 정책: 저장소·environment마다 허용 브랜치를 하나씩 만든다 -------------------
# 정책 하나는 브랜치 패턴 하나다. 기존 정책 ID는 루트의 import 입력으로만 가져온다(추정하지 않는다).
# environment 자체의 deployment_branch_policy는 github_repository_environment의 ignore_changes에 남아 있다.
# 이 리소스가 효과를 내려면 environment의 custom_branch_policies가 true여야 한다(Owner가 이미 설정했다고 관찰됨).

resource "github_repository_environment_deployment_policy" "this" {
  for_each   = local.managed_deployment_policies
  repository = each.value.repo
  # 관리 대상 environment는 managed 리소스 주소에 있으므로 둘 중 있는 쪽의 이름을 쓴다(의존 관계는 유지된다).
  environment    = try(github_repository_environment.this["${each.value.repo}/${each.value.env}"].environment, github_repository_environment.managed["${each.value.repo}/${each.value.env}"].environment)
  branch_pattern = each.value.branch

  # 기존 정책은 import만 한다. 삭제되면 배포 허용 브랜치가 바로 바뀌므로 막는다.
  lifecycle {
    prevent_destroy = true
  }
}

# ---- 추가 branch ruleset(RPL-393 oh-my-ai): 저장소마다 extra_rulesets 키 이름으로 하나씩 -------------
# 키는 "저장소/ruleset 이름". ruleset_id가 없으면 새로 만들고, 있으면 루트 import 블록이 가져온다.
# 기존 dev-protection과 달리 ignore_changes를 쓰지 않는다. 본문 전체가 코드 값과 같아야 plan이 0이 된다.
# 제한: provider 6.13.0은 require_extra_approval_for_unattributed_changes를 지원하지 않는다(import된 기존 값이 PUT에서 빠질 수 있다).

locals {
  extra_rulesets = {
    for item in flatten([
      for repo, cfg in var.repositories : [
        for name, rs in cfg.extra_rulesets : { key = "${repo}/${name}", repo = repo, name = name, rs = rs } if cfg.rulesets_enabled && rs.enabled
      ]
    ]) : item.key => item
  }
}

resource "github_repository_ruleset" "extra" {
  for_each    = local.extra_rulesets
  repository  = each.value.repo
  name        = each.value.name
  target      = "branch"
  enforcement = "active"

  # 기존 보호를 실수로 지우지 않도록 막는다. 저장소 설정에서 항목을 빼도 ruleset은 삭제되지 않는다(삭제는 별도 PR로).
  lifecycle {
    prevent_destroy = true
  }

  conditions {
    ref_name {
      include = each.value.rs.include
      exclude = each.value.rs.exclude
    }
  }

  rules {
    deletion         = each.value.rs.deletion
    non_fast_forward = each.value.rs.non_fast_forward

    # update 규칙(속성, provider 6.13.0은 블록이 아니다): push를 막는다. master처럼 쓰기를 잠글 브랜치에만 켠다.
    update = each.value.rs.update

    dynamic "pull_request" {
      for_each = each.value.rs.pull_request == null ? [] : [each.value.rs.pull_request]
      content {
        required_approving_review_count = pull_request.value.required_approving_review_count
        allowed_merge_methods           = pull_request.value.allowed_merge_methods
      }
    }

    dynamic "required_status_checks" {
      for_each = length(each.value.rs.required_status_checks) > 0 ? [1] : []
      content {
        dynamic "required_check" {
          for_each = each.value.rs.required_status_checks
          content {
            context = required_check.value
          }
        }
      }
    }
  }
}
