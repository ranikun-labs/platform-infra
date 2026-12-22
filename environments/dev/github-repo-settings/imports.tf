# 이미 존재하는 리소스를 가져온다(Terraform 1.5+ import 블록, 루트 모듈에만 쓸 수 있다). 생성·변경 없이 상태에만 편입한다.
# import ID 형식: 기본 브랜치는 저장소 이름, dev 브랜치·environment는 "저장소:이름".
#   배포 브랜치 정책: "저장소:environment:정책 ID" / dev ruleset: "저장소:ruleset ID"
# 첫 plan에 "will be created"가 나오면 import가 빠진 것이다. 그 상태로 apply하지 않는다.

locals {
  import_environments = {
    for item in flatten([
      for repo, cfg in var.repositories : [
        for env in cfg.environments : { key = "${repo}/${env}", repo = repo, env = env }
      ]
    ]) : item.key => item
  }

  # 추가 ruleset 중 기존 ID가 있는 것만 import한다. 현재 ruleset_id는 oh-my-ai의 protect-master(28459557) 하나다(RPL-499 1단계).
  # 이 경로는 generic 기능이라 남겨 둔다(빈 맵이면 import가 0개다). 키 형식은 모듈 extra_rulesets와 같다.
  extra_ruleset_imports = {
    for item in flatten([
      for repo, cfg in var.repositories : [
        for name, rs in cfg.extra_rulesets : { key = "${repo}/${name}", repo = repo, id = rs.ruleset_id } if cfg.rulesets_enabled && rs.enabled && rs.ruleset_id != null
      ]
    ]) : item.key => item
  }

  # 모듈의 deployment_policies와 같은 키 형식("저장소/environment/브랜치"). 모듈 local은 루트에서 읽을 수 없어 같은 식을 여기 둔다.
  desired_deployment_policies = {
    for item in flatten([
      for repo, cfg in var.repositories : [
        for env, branches in cfg.environment_branches : [
          for branch in branches : { key = "${repo}/${env}/${branch}", repo = repo, env = env, branch = branch }
        ]
      ]
    ]) : item.key => item
  }

}

import {
  for_each = var.repositories
  to       = module.repo_settings.github_branch_default.this[each.key]
  id       = each.key
}

import {
  for_each = { for repo, cfg in var.repositories : repo => cfg if cfg.dev_branch_exists }
  to       = module.repo_settings.github_branch.dev[each.key]
  id       = "${each.key}:dev"
}

# 보호 관리 environment(managed_environment_protection)는 모듈이 새로 만든다. 가져오면 없는 environment에서 import가 실패한다.
import {
  for_each = { for k, v in local.import_environments : k => v if !contains(keys(var.repositories[v.repo].managed_environment_protection), v.env) }
  to       = module.repo_settings.github_repository_environment.this[each.key]
  id       = "${each.value.repo}:${each.value.env}"
}

# 배포 브랜치 정책: 정책 ID를 입력으로 받은 것만 가져온다. ID가 없으면 import하지 않는다(추정 금지).
import {
  for_each = { for key, item in local.desired_deployment_policies : key => item if contains(keys(var.deployment_policy_ids), key) }
  to       = module.repo_settings.github_repository_environment_deployment_policy.this[each.key]
  id       = "${each.value.repo}:${each.value.env}:${var.deployment_policy_ids[each.key]}"
}

# dev 보호 ruleset: 저장소별 ID를 입력으로 받은 것만 가져온다(변수 검증이 dev_ruleset_enabled 저장소만 허용한다).
import {
  for_each = var.dev_ruleset_ids
  to       = module.repo_settings.github_repository_ruleset.dev[each.key]
  id       = "${each.key}:${each.value}"
}

# 추가 ruleset: 입력에 기존 ruleset_id가 있는 것만 가져온다. ID가 없는 것은 apply 때 새로 만든다.
import {
  for_each = local.extra_ruleset_imports
  to       = module.repo_settings.github_repository_ruleset.extra[each.key]
  id       = "${each.value.repo}:${each.value.id}"
}
