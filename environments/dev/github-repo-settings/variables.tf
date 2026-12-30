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
  description = "관리 대상 저장소의 현재·목표 상태."
  type = map(object({
    default_branch    = string
    dev_branch_exists = bool
    create_dev_branch = optional(bool, false)
    dev_source_branch = optional(string, "main")
    # false면 이 저장소에 branch ruleset을 하나도 만들지 않는다(dev-protection·extra_rulesets 0개). 기본 true.
    # 저장소 단위로 ruleset 생성을 막는 게이트다. 플랜 403(무료 플랜 비공개 저장소)인 저장소에 쓴다.
    rulesets_enabled       = optional(bool, true)
    dev_ruleset_enabled    = optional(bool, false)
    dev_ruleset_create     = optional(bool, false)
    required_status_checks = optional(list(string), [])
    environments           = optional(list(string), [])
    # environment 이름 -> 배포 허용 브랜치 목록(배포 브랜치 정책). 키는 environments에 있어야 한다.
    environment_branches = optional(map(list(string)), {})
    # 보호를 코드로 관리할 environment(모듈과 같은 형식, opt-in).
    managed_environment_protection = optional(map(object({
      reviewer_user_ids   = list(number)
      prevent_self_review = bool
      can_admins_bypass   = bool
      # true면 승인자 0명을 허용한다. dev-lambda environment 하나에서만 쓴다(검증). 배포 게이트 없이 배포 브랜치 정책만 건다.
      allow_no_reviewers = optional(bool, false)
    })), {})
    # 추가 branch ruleset(모듈과 같은 형식). 키는 ruleset 이름, ruleset_id가 있으면 import한다.
    extra_rulesets = optional(map(object({
      ruleset_id             = optional(number)
      include                = list(string)
      exclude                = optional(list(string), [])
      deletion               = optional(bool, true)
      non_fast_forward       = optional(bool, true)
      update                 = optional(bool, false)
      pull_request           = optional(object({ required_approving_review_count = optional(number, 0), allowed_merge_methods = list(string) }))
      required_status_checks = optional(list(string), [])
      # false면 이 ruleset을 리소스로 만들지도 import하지도 않는다(plan에서 0개). 2단계 정의의 기본 꺼짐 게이트다.
      enabled = optional(bool, true)
    })), {})
  }))

  validation {
    condition     = alltrue([for k, v in var.repositories : v.rulesets_enabled || (!v.dev_ruleset_enabled && !v.dev_ruleset_create && length(v.extra_rulesets) == 0)])
    error_message = "rulesets_enabled가 false인 저장소는 dev_ruleset_enabled·dev_ruleset_create·extra_rulesets를 쓸 수 없다(ruleset을 만들지 않는다)."
  }

  validation {
    condition     = alltrue([for k, v in var.repositories : alltrue([for env in keys(v.environment_branches) : contains(v.environments, env)])])
    error_message = "environment_branches의 키는 같은 저장소의 environments 목록에 있어야 한다."
  }

  default = {
    # 관찰된 현재 상태: 기본 브랜치 dev, dev 브랜치 존재(RPL-499 기준). 이 값과 plan이 다르면 승인하지 않는다.
    # ruleset 이름은 dev-protection이다. 실제 ruleset ID는 dev_ruleset_ids로 import한다(추정하지 않는다).
    "finance-harness-be" = {
      default_branch = "dev"
      # RPL-499: 기존 dev ruleset 29070602의 필수 체크 "test"가 dev ref 생성 자체를 막는다(GH013, bypass 0개).
      # dev 브랜치는 이미 존재하므로 Terraform이 새로 만들지 않는다(create_dev_branch = false). ruleset은 기존 ID를 import한다.
      dev_branch_exists   = true
      create_dev_branch   = false
      dev_ruleset_enabled = true
      # TODO: 체크 이름 "test"는 dev-release-pr-ci.yml의 job id 기준이다. 첫 PR에서 체크 이름을 다시 확인한다.
      required_status_checks = ["test"]
      environments           = ["dev-finance-publish", "dev-finance-deploy", "dev-finance-auto-release"]
      # 배포 브랜치 정책 값은 Owner의 수동 작업 세션에서 관찰했다(정책 ID는 deployment_policy_ids에 있다).
      environment_branches = {
        "dev-finance-publish"      = ["main", "dev"]
        "dev-finance-deploy"       = ["dev"]
        "dev-finance-auto-release" = ["dev"]
      }
    }
    # 관찰된 현재 상태: 기본 브랜치 dev, dev 브랜치 존재(default_branch·dev_branch_exists 값과 같다). 필수 상태 체크는 없다.
    "platform-services" = {
      default_branch      = "dev"
      dev_branch_exists   = true
      create_dev_branch   = false
      dev_ruleset_enabled = true
      # 체크 이름은 매트릭스 job이라 정확한 이름을 확인하지 못했다. 빈 목록 유지(필수 체크 없음).
      required_status_checks = []
      environments           = ["dev-gateway-publish", "dev-gateway-deploy", "dev-core-publish", "dev-core-deploy", "dev-lambda-document-hub", "dev-lambda"]
      environment_branches = {
        "dev-gateway-publish"     = ["main", "dev"]
        "dev-gateway-deploy"      = ["main", "dev"]
        "dev-core-publish"        = ["main", "dev"]
        "dev-core-deploy"         = ["main", "dev"]
        "dev-lambda-document-hub" = ["dev"]
        "dev-lambda"              = ["dev"]
      }
      # RPL-647 1단계: 문서 허브 배포 환경. 승인자는 Owner 1명(oh-my-ai ai-review와 같은 값). 자기 승인은 허용하고(1인 운영), 관리자 우회는 막는다.
      managed_environment_protection = {
        "dev-lambda-document-hub" = {
          reviewer_user_ids   = [133094660] # Owner (aixion1506), 같은 파일 oh-my-ai ai-review와 같은 값
          prevent_self_review = false       # 1인 환경이라 켜면 아무도 승인할 수 없다
          can_admins_bypass   = false
        }
        # RPL-647 C안: 저장소별 DEV 공용 배포 environment. 승인자 0명(Owner 결정). 배포 브랜치는 dev만, 관리자 우회 차단, 삭제 방지(lifecycle).
        # 실행 비밀값은 environment에 넣지 않는다. 함수 실행 설정은 SSM이다.
        "dev-lambda" = {
          reviewer_user_ids   = []
          prevent_self_review = false
          can_admins_bypass   = false
          allow_no_reviewers  = true
        }
      }
    }
    # 기본 브랜치가 dev다(관찰값). dev 존재. ruleset은 1단계에서 끈다.
    # 배포 브랜치 정책은 Owner 작업 세션에서 관찰했다(dev만 허용, ID는 deployment_policy_ids에 있다).
    # 2단계 전 확인: 기존 ruleset·branch protection, 필수 체크 이름(test 후보), bypass 대상.
    "carelog-be" = {
      default_branch         = "dev"
      dev_branch_exists      = true
      dev_ruleset_enabled    = false
      required_status_checks = ["test"]
      environments           = ["dev-carelog-publish", "dev-carelog-deploy"]
      environment_branches = {
        "dev-carelog-publish" = ["dev"]
        "dev-carelog-deploy"  = ["dev"]
      }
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
    # Owner 2026-12-11 결정(RPL-499): 문서·아키텍처 저장소는 main 단일 흐름으로 둔다(기본 브랜치 main, 변경 없음).
    # 기존 dev 브랜치는 그대로 둔다(삭제하지 않는다). dev ruleset은 만들지 않는다(dev_ruleset_enabled = false).
    # 그래서 필수 상태 체크도 없다.
    "harness-foundation-docs" = {
      default_branch      = "main"
      dev_branch_exists   = true
      create_dev_branch   = false
      dev_ruleset_enabled = false
      dev_ruleset_create  = false
    }
    "finance-harness-docs" = {
      default_branch      = "main"
      dev_branch_exists   = true
      create_dev_branch   = false
      dev_ruleset_enabled = false
      dev_ruleset_create  = false
    }
    "finance-harness-architecture" = {
      default_branch      = "main"
      dev_branch_exists   = true
      create_dev_branch   = false
      dev_ruleset_enabled = false
      dev_ruleset_create  = false
    }
    "carelog-architecture" = {
      default_branch      = "main"
      dev_branch_exists   = true
      create_dev_branch   = false
      dev_ruleset_enabled = false
      dev_ruleset_create  = false
    }
    "shared-ai-architecture" = {
      default_branch      = "main"
      dev_branch_exists   = true
      create_dev_branch   = false
      dev_ruleset_enabled = false
      dev_ruleset_create  = false
    }
    # Owner 결정(RPL-499, 2026-12-11): main 단일 브랜치 + 버전 태그. 기존 dev 브랜치는 삭제하지 않고 그대로 둔다(dev ruleset 없음).
    "react-product-foundation" = {
      default_branch      = "main"
      dev_branch_exists   = true
      create_dev_branch   = false
      dev_ruleset_enabled = false
      dev_ruleset_create  = false
    }
    # design-system: dev는 2026-12-10 cicd 세션이 main HEAD에서 만들었다(import만). 비공개 저장소라 무료 플랜에서 ruleset API가 403이므로 ruleset은 끈다.
    "design-system" = {
      default_branch      = "main"
      dev_branch_exists   = true
      create_dev_branch   = false
      dev_ruleset_enabled = false
    }
    # RPL-499 oh-my-ai-fe(A안): Owner가 main에서 dev를 직접 생성한다(Apply 토큰이 Contents Read뿐이라 CreateRef 불가).
    # Terraform은 imports.tf의 기존 import 블록으로 dev를 가져온다. 기본 브랜치를 main에서 dev로 바꾼다.
    # 기대 plan: oh-my-ai-fe에 import 2(github_branch.dev, github_branch_default.this), 변경 1(기본 브랜치 main -> dev), 생성 0, 삭제 0, 다른 13개 저장소 변경 0.
    #   근거: 2026-12-15 state 조회에서 oh-my-ai-fe 주소 0건. 모듈 코드상 이 저장소가 만드는 리소스는 두 개뿐이다.
    # 2026-12-15 live 조회: 저장소 private 무료 플랜이라 rulesets API 403. 그래서 rulesets_enabled = false로 두어 ruleset 리소스를 0개로 고정한다.
    # 적용 전 필수: App 설치 범위에 oh-my-ai-fe가 있어야 한다(없으면 토큰 발급이 실패해 모든 저장소의 plan·apply가 막힌다).
    # 되돌리기: default_branch를 "main"으로 바꾸면 기본 브랜치가 main으로 돌아간다. dev 브랜치는 삭제하지 않는다(prevent_destroy).
    "oh-my-ai-fe" = {
      default_branch    = "dev"
      dev_branch_exists = true
      create_dev_branch = false
      rulesets_enabled  = false
      environments      = []
    }
    # RPL-499 3단계(기본 브랜치 전환): oh-my-ai 기본 브랜치를 master에서 dev로 바꾼다. 1·2단계 값은 2026-12-14 live 조회값이다.
    # 3단계 사전조건(2026-12-15 API 검증): protect-master-ref(29543776)·protect-dev(29543779)·protect-main(29543771) active,
    #   protect-master-ref의 pull_request 규칙 require_extra_approval_for_unattributed_changes = true, dev 대상 PR 필수 체크 2개 success.
    # 기대 Settings plan: default_branch update 1건, 그 외 0. 되돌리기: default_branch를 "master"로.
    # 28459557(~DEFAULT_BRANCH)은 기본 브랜치를 따라 dev로 재지정된다. master는 protect-master-ref(refs/heads/master)가 계속 보호한다.
    # 1단계 설명(이력): 이 블록은 import로 시작했다. 새 ruleset을 만들지 않는다.
    # protect-master(28459557)의 require_extra_approval_for_unattributed_changes = true는 provider 6.13.0이 모델링하지 못한다(아래 모듈 주석 참고).
    # 브랜치 계약(Owner 확정, RPL-499): dev = 기본 브랜치 예정·AI 통합 브랜치, dev로 들어가는 PR은 rebase만(protect-dev).
    #   main = 안정 릴리스 브랜치, dev -> main PR은 merge commit만(protect-main). master = 레거시, 보호 유지(protect-master-ref).
    # 위험: 기본 브랜치를 dev로 바꾸면 28459557(~DEFAULT_BRANCH)이 dev로 재지정된다.
    #   그 전에 protect-master-ref(refs/heads/master)가 enabled 상태로 apply돼 있어야 master 보호가 남는다(순서: runbook 16-3).
    #   막힌 속성: 28459557의 require_extra_approval_for_unattributed_changes = true는 provider 6.13.0이 표현하지 못한다.
    #   protect-master-ref도 표현하지 못하므로, 전환 전에 Owner가 결정한다(runbook 16-3 "보호 속성 보존 점검"). 이 값은 측정값이 아니라 기대값이다.
    # 2단계 활성화(RPL-499): protect-master-ref·protect-dev·protect-main을 enabled = true로 켠다. plan은 이 3개 create만 낸다.
    # 적용 조건(순서 고정): (1) #74 import apply 완료, (2) main이 c67497c3d62ead5169c8e636b25030f9e6074ba8로 존재, (3) Owner Apply 게이트.
    # 적용 뒤 Owner가 protect-master-ref의 require_extra_approval_for_unattributed_changes를 UI로 켜고 API로 확인한다(runbook 16-3 a).
    "oh-my-ai" = {
      default_branch         = "dev"
      dev_branch_exists      = true
      create_dev_branch      = false
      dev_ruleset_enabled    = false
      dev_ruleset_create     = false
      required_status_checks = []
      # RPL-541: AI 자동 검수(ai-review) environment. 승인자는 Owner 1명이다.
      # 승인은 workflow가 environment를 쓸 때 Owner 승인을 받는 용도다.
      environments = ["ai-review", "dev-lambda"]
      # ai-review environment는 dev 브랜치에서만 쓸 수 있다. dev-lambda도 dev만(RPL-647 C안).
      environment_branches = { "ai-review" = ["dev"], "dev-lambda" = ["dev"] }
      managed_environment_protection = {
        "ai-review" = {
          reviewer_user_ids = [133094660] # Owner (aixion1506)
          # false: 라벨을 다는 사람과 승인자가 같은 1인 환경이라 true면 아무도 승인할 수 없다.
          prevent_self_review = false
          # false: 관리자도 승인 게이트를 우회하지 못하게 한다(권장값).
          can_admins_bypass = false
        }
        # RPL-647 C안: 저장소별 DEV 공용 배포 environment. 승인자 0명(Owner 결정). 배포 브랜치 dev만, 관리자 우회 차단.
        "dev-lambda" = {
          reviewer_user_ids   = []
          prevent_self_review = false
          can_admins_bypass   = false
          allow_no_reviewers  = true
        }
      }
      extra_rulesets = {
        "protect-master" = {
          ruleset_id             = 28459557
          include                = ["~DEFAULT_BRANCH"]
          exclude                = []
          deletion               = true
          non_fast_forward       = true
          update                 = false
          pull_request           = { required_approving_review_count = 0, allowed_merge_methods = ["rebase"] }
          required_status_checks = ["All scripts/test-* on Node 22", "validate-source"]
        }
        # 2단계 활성화(RPL-499): 명시 대상 ruleset을 enabled = true로 켠다. 예상 plan: create 3(update·delete·replace 0).
        # 28459557(~DEFAULT_BRANCH)은 바꾸지 않는다. 기본 브랜치 전환 전 필수 항목이다(runbook 16-3 순서).
        "protect-master-ref" = {
          include                = ["refs/heads/master"]
          exclude                = []
          enabled                = true
          deletion               = true
          non_fast_forward       = true
          update                 = false
          pull_request           = { required_approving_review_count = 0, allowed_merge_methods = ["rebase"] }
          required_status_checks = ["All scripts/test-* on Node 22", "validate-source"]
        }
        "protect-dev" = {
          include                = ["refs/heads/dev"]
          exclude                = []
          enabled                = true
          deletion               = true
          non_fast_forward       = true
          update                 = false
          pull_request           = { required_approving_review_count = 0, allowed_merge_methods = ["rebase"] }
          required_status_checks = ["All scripts/test-* on Node 22", "validate-source"]
        }
        # main은 Merge commit만 허용한다(dev -> main 승격 PR). rebase를 허용하면 계약 위반이다.
        "protect-main" = {
          include                = ["refs/heads/main"]
          exclude                = []
          enabled                = true
          deletion               = true
          non_fast_forward       = true
          update                 = false
          pull_request           = { required_approving_review_count = 0, allowed_merge_methods = ["merge"] }
          required_status_checks = ["All scripts/test-* on Node 22", "validate-source"]
        }
      }
    }
  }
}

# 기존 배포 브랜치 정책 ID. 키는 "저장소/environment/브랜치"(environment_branches에서 만든 정책과 같아야 한다).
# ID는 Owner 작업 세션(2026-12-09)에서 관찰한 값이다. 추정하지 않는다.
# ID가 없는 키는 리소스를 만들지 않는다(모듈 for_each와 import 블록이 같은 조건을 쓴다).
variable "deployment_policy_ids" {
  description = "기존 배포 브랜치 정책의 숫자 ID. 키: 저장소/environment/브랜치. ID가 없는 키는 리소스·import를 만들지 않는다."
  type        = map(number)
  default = {
    "platform-services/dev-gateway-publish/main"      = 67525291
    "platform-services/dev-gateway-publish/dev"       = 70129313
    "platform-services/dev-gateway-deploy/main"       = 67525296
    "platform-services/dev-gateway-deploy/dev"        = 70129346
    "platform-services/dev-core-publish/main"         = 67525305
    "platform-services/dev-core-publish/dev"          = 70129357
    "platform-services/dev-core-deploy/main"          = 67525307
    "platform-services/dev-core-deploy/dev"           = 70129376
    "finance-harness-be/dev-finance-publish/main"     = 67525315
    "finance-harness-be/dev-finance-publish/dev"      = 70129388
    "finance-harness-be/dev-finance-deploy/dev"       = 70129395
    "finance-harness-be/dev-finance-auto-release/dev" = 70129445
    "carelog-be/dev-carelog-publish/dev"              = 67525311
    "carelog-be/dev-carelog-deploy/dev"               = 67525314
  }

  validation {
    condition     = alltrue([for k in keys(var.deployment_policy_ids) : contains(flatten([for repo, cfg in var.repositories : [for env, branches in cfg.environment_branches : [for b in branches : "${repo}/${env}/${b}"]]]), k)])
    error_message = "deployment_policy_ids의 키는 repositories의 environment_branches에서 만든 정책(저장소/environment/브랜치)과 정확히 같아야 한다."
  }
}

# 기존 dev 보호 ruleset(dev-protection)의 숫자 ID. 키: 저장소 이름. dev_ruleset_enabled인 저장소만 넣는다.
# ID는 2026-12-09 live 조회값이다(name·target·enforcement·ref include·rule 종류·bypass 0개가 코드와 일치함을 확인).
# 빈 맵이면 ruleset 리소스·import를 만들지 않는다.
variable "dev_ruleset_ids" {
  description = "기존 dev-protection ruleset의 숫자 ID. 키: 저장소 이름. 비워 두면 리소스·import를 만들지 않는다."
  type        = map(number)
  default = {
    "platform-services"  = 29070145
    "finance-harness-be" = 29070602
  }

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

# RPL-393: oh-my-ai-fe 배포 environment 2개(devai-web: 승인자 없음, devai-web-legal: Owner 1명). 둘 다 main 브랜치만.
# 기본 켜짐(true): 병합만으로는 GitHub가 바뀌지 않는다. 실제 생성은 dev-github-settings-apply의 plan 승인과 apply 승인 뒤에만 된다.
# 적용하면 추가 4건(environment 2, 배포 브랜치 정책 2), 변경 0, 삭제 0이다. false로 되돌리면 삭제 계획이 생기고 삭제 게이트가 막는다.
# 배포 토큰 역할은 github-terraform-apply 루트에서 따로 켠다.
variable "devai_web_environment_enabled" {
  description = "Attach the devai-web and devai-web-legal environments (main only) to ranikun-labs/oh-my-ai-fe (RPL-393). On by default; creation still needs the workflow plan and apply approvals."
  type        = bool
  default     = true
}
