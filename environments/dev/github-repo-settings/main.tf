# GitHub 저장소 설정(기본 브랜치, dev 브랜치, environment, dev ruleset)을 코드로 관리하는 루트.
# 적용은 Owner 승인 후 apply 워크플로(dev-github-settings-apply.yml)로만 한다. 로컬 apply 금지.
locals {
  # RPL-393: 스위치(devai_web_environment_enabled)가 켜졌을 때 oh-my-ai-fe에 devai-web·devai-web-legal environment를 붙인다. 꺼지면 입력을 그대로 넘긴다(변화 0).
  # devai-web: 일반 FE 배포(승인 없음). devai-web-legal: 법률 문서가 바뀐 배포만 쓰는 environment(Owner 1명 검토).
  # 두 environment 모두 main 브랜치만 허용한다. AWS 배포 역할은 devai-web만 신뢰한다(devai-web-legal은 AWS 역할을 받지 못한다).
  devai_web_overlay = {
    environments         = ["devai-web", "devai-web-legal"]
    environment_branches = { "devai-web" = ["main"], "devai-web-legal" = ["main"] }
    managed_environment_protection = {
      "devai-web" = {
        reviewer_user_ids   = []
        prevent_self_review = false
        can_admins_bypass   = false
        allow_no_reviewers  = true
      }
      "devai-web-legal" = {
        reviewer_user_ids   = [133094660] # Owner (aixion1506), 같은 파일 ai-review·dev-lambda-document-hub와 같은 값
        prevent_self_review = false       # 배포를 시작하는 계정과 Owner가 같을 수 있어 true면 승인할 수 없다
        can_admins_bypass   = false
        allow_no_reviewers  = false
      }
    }
  }

  repositories = {
    for repo, cfg in var.repositories : repo => (repo == "oh-my-ai-fe" && var.devai_web_environment_enabled) ? merge(cfg, local.devai_web_overlay) : cfg
  }
}

module "repo_settings" {
  source = "../../../modules/github-repo-settings"

  repositories           = local.repositories
  dev_required_approvals = var.dev_required_approvals

  # ID 맵을 모듈에 넘긴다. ID가 없는 항목은 모듈이 리소스를 만들지 않으므로 빈 맵이면 생성은 0이다.
  dev_ruleset_ids       = var.dev_ruleset_ids
  deployment_policy_ids = var.deployment_policy_ids
}
