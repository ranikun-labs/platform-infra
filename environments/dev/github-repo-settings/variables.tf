# GitHub API 토큰. CI가 승인 environment 안에서 actions/create-github-app-token으로 얻은 단기 토큰을 TF_VAR_github_token으로 넣는다.
# 장기 App 개인키는 Terraform에 들어가지 않는다. 코드에는 값이 없다.
variable "github_token" {
  description = "단기 GitHub App 설치 토큰. CI: steps.app-token.outputs.token. ephemeral이라 plan 파일과 state에 저장되지 않는다."
  type        = string
  sensitive   = true
  # ephemeral: 값이 plan 파일에 저장되지 않는다. 저장된 plan을 apply할 때 새 토큰을 넣을 수 있다(1.10+).
  ephemeral = true
}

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
    # environment 이름 -> 배포 허용 브랜치 목록(배포 브랜치 정책). 키는 environments에 있어야 한다.
    environment_branches = optional(map(list(string)), {})
    # Actions 변수(비밀 아님): 변수 이름 -> 값. 값은 근거가 있는 리뷰 PR로만 바꾼다. 자동으로 바뀌지 않는다.
    actions_variables = optional(map(string), {})
  }))

  validation {
    condition     = alltrue([for k, v in var.repositories : alltrue([for env in keys(v.environment_branches) : contains(v.environments, env)])])
    error_message = "environment_branches의 키는 같은 저장소의 environments 목록에 있어야 한다."
  }

  default = {
    # 수동 1단계 이후 상태(Owner 작업 세션 관찰값): 기본 브랜치 dev, dev 존재, dev ruleset 켬.
    # ruleset 이름은 dev-protection이다. 실제 ruleset ID는 dev_ruleset_ids로 import한다(추정하지 않는다).
    "finance-harness-be" = {
      default_branch      = "dev"
      dev_branch_exists   = true
      create_dev_branch   = false
      dev_ruleset_enabled = true
      # TODO: 체크 이름 "test"는 dev-release-pr-ci.yml의 job id 기준이다. 첫 PR에서 체크 이름을 다시 확인한다.
      required_status_checks = ["test"]
      environments           = ["dev-finance-publish", "dev-finance-deploy", "dev-finance-auto-release"]
      # 배포 브랜치 정책 값은 Owner의 수동 작업 세션에서 관찰했다.
      environment_branches = {
        "dev-finance-publish"      = ["main", "dev"]
        "dev-finance-deploy"       = ["main", "dev"]
        "dev-finance-auto-release" = ["dev"]
      }
      # 마이그레이션 증거 값. 바뀌면 근거를 담은 리뷰 PR로만 바꾼다(자동 갱신 금지).
      actions_variables = {
        DB_APPLIED_SHA_FINANCE = "3a5287fb2c8e1e96f6b8b286abd5912d4cf5859b"
      }
    }
    # 수동 1단계 이후 상태: 기본 브랜치 dev, dev 존재, dev ruleset 켬(필수 상태 체크 없음).
    "platform-services" = {
      default_branch      = "dev"
      dev_branch_exists   = true
      create_dev_branch   = false
      dev_ruleset_enabled = true
      # 체크 이름은 매트릭스 job이라 정확한 이름을 확인하지 못했다. 빈 목록 유지(필수 체크 없음).
      required_status_checks = []
      environments           = ["dev-gateway-publish", "dev-gateway-deploy", "dev-core-publish", "dev-core-deploy"]
      environment_branches = {
        "dev-gateway-publish" = ["main", "dev"]
        "dev-gateway-deploy"  = ["main", "dev"]
        "dev-core-publish"    = ["main", "dev"]
        "dev-core-deploy"     = ["main", "dev"]
      }
      # 마이그레이션 증거 값. 바뀌면 근거를 담은 리뷰 PR로만 바꾼다(자동 갱신 금지).
      actions_variables = {
        DB_APPLIED_SHA_CORE = "09b95d2e2cfd44c7fb18fdb2701c8043d9f6799f"
      }
    }
    # 기본 브랜치가 dev다(관찰값). dev 존재. ruleset은 1단계에서 끈다.
    # 배포 브랜치 정책 값은 관찰되지 않았다. 알려진 공백이므로 만들지 않는다(environment_branches 비움).
    # 2단계 전 확인: 기존 ruleset·branch protection, 필수 체크 이름(test 후보), bypass 대상.
    "carelog-be" = {
      default_branch         = "dev"
      dev_branch_exists      = true
      dev_ruleset_enabled    = false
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

# 기존 배포 브랜치 정책 ID. 키는 "저장소/environment/브랜치"(environment_branches에서 만든 정책과 같아야 한다).
# 기본값은 빈 맵이다. ID는 Owner 작업 세션 보고서에서 받아 넣는다. 추정하거나 지어내지 않는다.
# 값이 없는 정책은 import하지 않는다. 그러면 첫 plan에 "will be created"가 나온다(승인하지 않는다).
variable "deployment_policy_ids" {
  description = "기존 배포 브랜치 정책의 숫자 ID. 키: 저장소/environment/브랜치. 비워 두면 import 블록을 만들지 않는다."
  type        = map(number)
  default     = {}

  validation {
    condition     = alltrue([for k in keys(var.deployment_policy_ids) : contains(flatten([for repo, cfg in var.repositories : [for env, branches in cfg.environment_branches : [for b in branches : "${repo}/${env}/${b}"]]]), k)])
    error_message = "deployment_policy_ids의 키는 repositories의 environment_branches에서 만든 정책(저장소/environment/브랜치)과 정확히 같아야 한다."
  }
}

# 기존 dev 보호 ruleset(dev-protection)의 숫자 ID. 키: 저장소 이름. dev_ruleset_enabled인 저장소만 넣는다.
# 기본값은 빈 맵이다. ID는 Owner 작업 세션 보고서에서 받아 넣는다. 추정하지 않는다.
variable "dev_ruleset_ids" {
  description = "기존 dev-protection ruleset의 숫자 ID. 키: 저장소 이름. 비워 두면 import하지 않는다."
  type        = map(number)
  default     = {}

  validation {
    condition     = alltrue([for k in keys(var.dev_ruleset_ids) : try(var.repositories[k].dev_ruleset_enabled, false)])
    error_message = "dev_ruleset_ids의 키는 dev_ruleset_enabled가 true인 저장소여야 한다."
  }
}

variable "dev_required_approvals" {
  description = "dev ruleset PR 승인 수. TODO: Owner 결정값 확인."
  type        = number
  default     = 0
}
