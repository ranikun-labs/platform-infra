# 이미 존재하는 리소스를 가져온다(Terraform 1.5+ import 블록, 루트 모듈에만 쓸 수 있다). 생성·변경 없이 상태에만 편입한다.
# import ID 형식: 기본 브랜치는 저장소 이름, dev 브랜치·environment는 "저장소:이름".
#   배포 브랜치 정책: "저장소:environment:정책 ID" / Actions 변수: "저장소:변수 이름" / dev ruleset: "저장소:ruleset ID"
# 첫 plan에 "will be created"가 나오면 import가 빠진 것이다. 그 상태로 apply하지 않는다.

locals {
  import_environments = {
    for item in flatten([
      for repo, cfg in var.repositories : [
        for env in cfg.environments : { key = "${repo}/${env}", repo = repo, env = env }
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

  # 모듈의 actions_variables와 같은 키 형식("저장소/변수 이름").
  desired_actions_variables = {
    for item in flatten([
      for repo, cfg in var.repositories : [
        for name, value in cfg.actions_variables : { key = "${repo}/${name}", repo = repo, name = name }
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

import {
  for_each = local.import_environments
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

# Actions 변수: 선언된 변수는 모두 가져온다. 값이 다르면 plan에 변경으로 나온다(승인하지 않는다).
import {
  for_each = local.desired_actions_variables
  to       = module.repo_settings.github_actions_variable.this[each.key]
  id       = "${each.value.repo}:${each.value.name}"
}
