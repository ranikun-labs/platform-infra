# GitHub 저장소 설정(기본 브랜치, dev 브랜치, environment, dev ruleset)을 코드로 관리하는 루트.
# 적용은 Owner 승인 후 apply 워크플로(dev-github-settings-apply.yml)로만 한다. 로컬 apply 금지.
module "repo_settings" {
  source = "../../../modules/github-repo-settings"

  repositories           = var.repositories
  dev_required_approvals = var.dev_required_approvals

  # ID 맵을 모듈에 넘긴다. ID가 없는 항목은 모듈이 리소스를 만들지 않으므로 빈 맵이면 생성은 0이다.
  dev_ruleset_ids       = var.dev_ruleset_ids
  deployment_policy_ids = var.deployment_policy_ids
}
