# 이미 존재하는 리소스를 가져온다(Terraform 1.5+ import 블록, 루트 모듈에만 쓸 수 있다). 생성·변경 없이 상태에만 편입한다.
# import ID 형식: 기본 브랜치는 저장소 이름, dev 브랜치·environment는 "저장소:이름".
# 첫 plan에 "will be created"가 나오면 import가 빠진 것이다. 그 상태로 apply하지 않는다.

locals {
  import_environments = {
    for item in flatten([
      for repo, cfg in var.repositories : [
        for env in cfg.environments : { key = "${repo}/${env}", repo = repo, env = env }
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
