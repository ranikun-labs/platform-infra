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
    # 필수 상태 체크 job 이름. 빈 목록은 "미확인 TODO"다. 워크플로에서 확인해 채운다.
    required_status_checks = optional(list(string), [])
    # 이 저장소 워크플로가 쓰는 GitHub environment 이름.
    environments = optional(list(string), [])
  }))

  validation {
    condition     = alltrue([for k, v in var.repositories : !(v.dev_branch_exists && v.create_dev_branch)])
    error_message = "dev_branch_exists와 create_dev_branch는 동시에 true일 수 없다(이미 있는 브랜치를 새로 만들려 하면 충돌)."
  }

  validation {
    condition     = alltrue([for k, v in var.repositories : !v.dev_ruleset_enabled || v.dev_branch_exists || v.create_dev_branch])
    error_message = "dev_ruleset_enabled는 dev 브랜치가 존재하거나 생성될 때만 true여야 한다."
  }
}

variable "environment_reviewer_user_ids" {
  description = "모든 environment의 required reviewer 사용자 ID. TODO: Owner의 숫자 user ID를 첫 plan 전에 채운다. 현재 값은 읽을 수 없어(403) 빈 목록이다."
  type        = list(number)
  default     = []
}

variable "environment_deployment_branches" {
  description = <<-EOT
    environment 배포 허용 브랜치. null이면 deployment_branch_policy 블록을 만들지 않는다(정책 미관리).
    TODO: 현재 environment 설정은 읽을 수 없다(403). 첫 plan 변경이 0이 되도록 맞춘 뒤 값을 정한다.
    정책을 넣으면 그 브랜치 밖의 배포가 막힌다. 되돌리기 어렵지 않지만 배포가 멈출 수 있다.
  EOT
  type        = list(string)
  default     = null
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
