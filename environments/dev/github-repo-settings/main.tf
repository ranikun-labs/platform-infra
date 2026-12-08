# GitHub 저장소 설정(기본 브랜치, dev 브랜치, environment, dev ruleset)을 코드로 관리하는 루트.
# 적용은 Owner 승인 후 apply 워크플로(dev-github-settings-apply.yml)로만 한다. 로컬 apply 금지.
module "repo_settings" {
  source = "../../../modules/github-repo-settings"

  repositories                    = var.repositories
  environment_reviewer_user_ids   = var.environment_reviewer_user_ids
  environment_deployment_branches = var.environment_deployment_branches
  dev_required_approvals          = var.dev_required_approvals
}
