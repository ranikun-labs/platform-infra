variable "repositories" {
  description = <<-EOT
    관리 대상 저장소. key는 저장소 이름(owner 제외)이다.
    값은 1단계 기준 "현재 상태"다. 추정값을 넣지 않는다. 값의 출처는 docs/runbooks/github-repo-settings.md를 본다.
  EOT
  type = map(object({
    # 현재 기본 브랜치(관찰값). 1단계에서는 바꾸지 않는다.
    default_branch = string
    # dev 브랜치가 이미 있으면 true. 있으면 import 블록으로 가져온다.
    dev_branch_exists = bool
    # dev 브랜치가 없고 새로 만들 때만 true. 1단계 기본값은 false다(2단계 PR에서 전환).
    create_dev_branch = optional(bool, false)
    dev_source_branch = optional(string, "main")
    # dev 보호 ruleset을 만들지 여부. 플랜 미지원(403) 저장소는 false로 둔다.
    dev_ruleset_enabled = optional(bool, false)
    # false면 이 저장소에 branch ruleset을 하나도 만들지 않는다(dev-protection·extra_rulesets 0개). 기본 true.
    rulesets_enabled = optional(bool, true)
    # true면 기존 ruleset ID 없이 dev-protection을 새로 만든다. 기존 ruleset이 이미 있으면 false로 두고 dev_ruleset_ids로 import한다.
    dev_ruleset_create = optional(bool, false)
    # 필수 상태 체크 job 이름. 빈 목록은 "미확인 TODO"다. 워크플로에서 확인해 채운다.
    required_status_checks = optional(list(string), [])
    # 이 저장소 워크플로가 쓰는 GitHub environment 이름.
    environments = optional(list(string), [])
    # environment 이름 -> 배포를 허용할 브랜치 이름 목록. 키는 environments에 있어야 한다.
    # 값은 environment 배포 브랜치 정책(branch pattern)만 관리한다. 다른 보호 설정은 건드리지 않는다.
    environment_branches = optional(map(list(string)), {})
    # 보호를 코드로 관리할 environment(opt-in). 키는 environments에 있어야 한다. 여기 없는 environment는 기존 방식(reviewers 등 무시)을 그대로 쓴다.
    managed_environment_protection = optional(map(object({
      # 승인자 GitHub 숫자 user id 목록. 빈 목록이면 게이트가 없으므로 검증에서 막는다.
      reviewer_user_ids   = list(number)
      prevent_self_review = bool
      can_admins_bypass   = bool
      # true면 승인자 0명을 허용한다. dev-lambda environment 하나에서만 쓴다(검증). 배포 게이트 없이 배포 브랜치 정책만 건다.
      allow_no_reviewers = optional(bool, false)
    })), {})
    # 저장소의 추가 branch ruleset(RPL-393 oh-my-ai). 키는 ruleset 이름이다.
    # ruleset_id가 있으면 기존 ruleset을 import하고, 없으면 새로 만든다. 본문(rules)은 무시하지 않고 Terraform이 전부 관리한다.
    # dev-protection(위 dev_ruleset_*)과 별개다. 기존 dev-protection 로직은 바꾸지 않는다.
    extra_rulesets = optional(map(object({
      ruleset_id       = optional(number)
      include          = list(string)
      exclude          = optional(list(string), [])
      deletion         = optional(bool, true)
      non_fast_forward = optional(bool, true)
      # true면 update 규칙을 넣어 push를 막는다(update_allows_fetch_and_merge = false).
      update = optional(bool, false)
      # null이면 PR 규칙이 없다.
      pull_request = optional(object({
        required_approving_review_count = optional(number, 0)
        allowed_merge_methods           = list(string)
      }))
      required_status_checks = optional(list(string), [])
      # false면 이 ruleset을 리소스로 만들지도 import하지도 않는다(plan에서 0개). 2단계 정의의 기본 꺼짐 게이트다.
      enabled = optional(bool, true)
    })), {})
  }))

  validation {
    condition     = alltrue([for k, v in var.repositories : !(v.dev_branch_exists && v.create_dev_branch)])
    error_message = "dev_branch_exists와 create_dev_branch는 동시에 true일 수 없다(이미 있는 브랜치를 새로 만들려 하면 충돌)."
  }

  validation {
    condition     = alltrue([for k, v in var.repositories : !v.dev_ruleset_enabled || v.dev_branch_exists || v.create_dev_branch])
    error_message = "dev_ruleset_enabled는 dev 브랜치가 존재하거나 생성될 때만 true여야 한다."
  }

  validation {
    condition     = alltrue([for k, v in var.repositories : !v.dev_ruleset_create || v.dev_ruleset_enabled])
    error_message = "dev_ruleset_create는 dev_ruleset_enabled가 true일 때만 쓸 수 있다."
  }

  validation {
    condition     = alltrue([for k, v in var.repositories : v.rulesets_enabled || (!v.dev_ruleset_enabled && !v.dev_ruleset_create && length(v.extra_rulesets) == 0)])
    error_message = "rulesets_enabled가 false인 저장소는 dev_ruleset_enabled·dev_ruleset_create·extra_rulesets를 쓸 수 없다(ruleset을 만들지 않는다)."
  }

  validation {
    condition     = alltrue([for k, v in var.repositories : alltrue([for env in keys(v.environment_branches) : contains(v.environments, env)])])
    error_message = "environment_branches의 키는 같은 저장소의 environments 목록에 있어야 한다(없는 environment에 정책을 만들 수 없다)."
  }

  validation {
    condition     = alltrue([for k, v in var.repositories : alltrue([for env in keys(v.managed_environment_protection) : contains(v.environments, env)])])
    error_message = "managed_environment_protection의 키는 같은 저장소의 environments 목록에 있어야 한다."
  }

  validation {
    condition     = alltrue([for k, v in var.repositories : alltrue([for env, p in v.managed_environment_protection : length(p.reviewer_user_ids) > 0 || (p.allow_no_reviewers && contains(["dev-lambda", "devai-web"], env))])])
    error_message = "managed_environment_protection의 reviewer_user_ids는 최소 1명이어야 한다. 0명은 allow_no_reviewers=true인 dev-lambda(RPL-647) 또는 devai-web(RPL-393) environment에서만 허용한다."
  }

  validation {
    condition     = alltrue([for k, v in var.repositories : alltrue([for env, p in v.managed_environment_protection : !(p.allow_no_reviewers && length(p.reviewer_user_ids) > 0)])])
    error_message = "allow_no_reviewers=true는 reviewer_user_ids가 빈 목록일 때만 쓴다(둘을 같이 쓰면 의도가 모호하다)."
  }

  # 승인자 0명 환경은 관리자 우회가 꺼져 있고 배포 브랜치가 정확히 ["dev"] 하나일 때만 통과한다(RPL-647 보강).
  # 값이 없거나, 순서·추가 항목이 다르거나, 우회를 허용하면 거절한다.
  validation {
    condition     = alltrue([for k, v in var.repositories : alltrue([for env, p in v.managed_environment_protection : !p.allow_no_reviewers || (!p.can_admins_bypass && tolist(lookup(v.environment_branches, env, [])) == tolist(env == "devai-web" ? ["main"] : ["dev"]))])])
    error_message = "allow_no_reviewers=true(승인자 0명)는 can_admins_bypass=false이고 environment_branches가 dev-lambda는 정확히 [\"dev\"], devai-web은 정확히 [\"main\"] 하나여야 한다(RPL-647, RPL-393)."
  }

  validation {
    condition = alltrue([for k, v in var.repositories : alltrue([
      for name, rs in v.extra_rulesets : length(rs.include) > 0
    ])])
    error_message = "extra_rulesets의 include는 최소 1개여야 한다(빈 include는 ruleset 대상이 없다)."
  }

  validation {
    condition = alltrue([for k, v in var.repositories : alltrue([
      for name, rs in v.extra_rulesets : rs.pull_request == null ? true : alltrue([
        for m in rs.pull_request.allowed_merge_methods : contains(["merge", "squash", "rebase"], m)
      ])
    ])])
    error_message = "extra_rulesets의 allowed_merge_methods 값은 merge, squash, rebase 중 하나여야 한다."
  }
}

variable "dev_ruleset_ids" {
  description = "기존 dev-protection ruleset ID. 키: 저장소 이름. 주어진 저장소만 리소스를 만들고 import한다."
  type        = map(number)
  default     = {}
}

variable "deployment_policy_ids" {
  description = "기존 배포 브랜치 정책 ID. 키: 저장소/environment/브랜치. 주어진 키만 리소스를 만들고 import한다."
  type        = map(number)
  default     = {}
}

variable "dev_required_approvals" {
  description = "dev ruleset의 PR 승인 수. 1인 운영이면 0. TODO: Owner 결정값을 확인한다."
  type        = number
  default     = 0
  validation {
    condition     = var.dev_required_approvals >= 0 && var.dev_required_approvals <= 6
    error_message = "dev_required_approvals는 0~6이어야 한다."
  }
}
