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

# 보호 관리 environment(managed_environment_protection)는 아래 명시 import 블록이 가져온다(일반 import 대상에서 뺀다).
import {
  for_each = { for k, v in local.import_environments : k => v if !contains(keys(var.repositories[v.repo].managed_environment_protection), v.env) }
  to       = module.repo_settings.github_repository_environment.this[each.key]
  id       = "${each.value.repo}:${each.value.env}"
}

# RPL-541: 보호 관리 environment 중 GitHub에 이미 있는 것만 명시 목록으로 가져온다.
# 키는 "저장소/environment"(모듈 managed 키와 같다), 값은 provider import ID "저장소:environment"다.
# 이 목록에 없는 managed environment는 import하지 않는다(없는 environment를 import하면 실패한다). 새 항목은 실제 존재를 확인한 뒤 넣는다.
# 가져온 뒤 plan은 제자리 변경(update) 1건이다: 승인자 추가, 관리자 우회 끔, 배포 브랜치 정책 켬(기존 "제한 없음" 값을 덮는다).
# 되돌리기: 이 블록과 variables.tf 값을 되돌려도 environment는 삭제되지 않는다(prevent_destroy). 상태에서만 빼려면 `terraform state rm`을 쓴다(Owner 승인).
locals {
  existing_managed_environment_imports = {
    "oh-my-ai/ai-review" = "oh-my-ai:ai-review"
  }
}

import {
  for_each = local.existing_managed_environment_imports
  to       = module.repo_settings.github_repository_environment.managed[each.key]
  id       = each.value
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
