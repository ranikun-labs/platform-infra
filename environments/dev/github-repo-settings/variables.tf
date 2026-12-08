# GitHub App 인증 값. 전부 CI가 TF_VAR_*로 주입한다. 코드에 기본값을 두지 않는다.
variable "github_app_id" {
  description = "GitHub App ID. CI: secret GH_SETTINGS_APP_ID."
  type        = string
  sensitive   = true
}

variable "github_app_installation_id" {
  description = "5개 저장소에 설치된 App의 installation ID. CI: repository variable GH_SETTINGS_APP_INSTALLATION_ID."
  type        = string
  sensitive   = true
}

variable "github_app_pem_file" {
  description = "GitHub App 개인키(PEM 내용). CI: secret GH_SETTINGS_APP_PRIVATE_KEY."
  type        = string
  sensitive   = true
}

# 1단계 목표: 현재 상태를 그대로 표현한다. 관찰값 출처는 docs/runbooks/github-repo-settings.md.
variable "repositories" {
  description = "관리 대상 저장소 5개의 현재 상태."
  type = map(object({
    default_branch         = string
    dev_branch_exists      = bool
    create_dev_branch      = optional(bool, false)
    dev_source_branch      = optional(string, "main")
    dev_ruleset_enabled    = optional(bool, false)
    required_status_checks = optional(list(string), [])
    environments           = optional(list(string), [])
  }))
  default = {
    # 기본 브랜치 main, dev 없음. dev 전환은 2단계 PR. create_dev_branch는 2단계에서 true로 바꾼다.
    "finance-harness-be" = {
      default_branch    = "main"
      dev_branch_exists = false
      create_dev_branch = false
      # 2단계 전까지 dev가 없으므로 ruleset도 끈다.
      dev_ruleset_enabled = false
      # TODO: 실제 PR CI job 이름은 dev-release-pr-ci.yml의 "test"로 보인다. 첫 PR에서 체크 이름을 확인한다.
      required_status_checks = ["test"]
      environments           = ["dev-finance-publish", "dev-finance-deploy", "dev-finance-auto-release"]
    }
    # 기본 브랜치 main, dev 없음.
    "platform-services" = {
      default_branch      = "main"
      dev_branch_exists   = false
      create_dev_branch   = false
      dev_ruleset_enabled = false
      # TODO: 체크 이름은 매트릭스 job이라 정확한 이름을 확인하지 못했다. 빈 목록 유지.
      required_status_checks = []
      environments           = ["dev-gateway-publish", "dev-gateway-deploy", "dev-core-publish", "dev-core-deploy"]
    }
    # 기본 브랜치가 dev다(관찰값). dev 존재.
    "carelog-be" = {
      default_branch         = "dev"
      dev_branch_exists      = true
      dev_ruleset_enabled    = true
      required_status_checks = ["test"]
      environments           = ["dev-carelog-publish", "dev-carelog-deploy"]
    }
    # 기본 브랜치 main, dev 존재. 플랜 미지원(403, Pro 또는 공개 저장소 필요)이라 ruleset은 끈다.
    "carelog-fe" = {
      default_branch         = "main"
      dev_branch_exists      = true
      dev_ruleset_enabled    = false
      required_status_checks = []
      environments           = []
    }
    # 기본 브랜치가 master다(관찰값). dev 존재. 403이라 ruleset은 끈다.
    "finance-harness-fe" = {
      default_branch         = "master"
      dev_branch_exists      = true
      dev_ruleset_enabled    = false
      required_status_checks = []
      environments           = []
    }
  }
}

variable "environment_reviewer_user_ids" {
  description = "environment required reviewer 사용자 ID. TODO: Owner의 숫자 user ID. 현재 값을 읽을 수 없다(403)."
  type        = list(number)
  default     = []
}

variable "environment_deployment_branches" {
  description = "environment 배포 허용 브랜치. null은 정책 미관리. TODO: 첫 plan으로 현재 값과 맞춘 뒤 정한다."
  type        = list(string)
  default     = null
}

variable "dev_required_approvals" {
  description = "dev ruleset PR 승인 수. TODO: Owner 결정값 확인."
  type        = number
  default     = 0
}
