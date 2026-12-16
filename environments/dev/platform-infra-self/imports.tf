# 이미 있는 리소스를 state에 편입한다(생성·변경 없음). 이미 state에 있으면 import 블록은 무시된다.
# import ID: ruleset은 "저장소:ruleset ID", 기본 브랜치는 저장소 이름.
import {
  to = github_repository_ruleset.protect_main
  id = "platform-infra:28547545"
}

import {
  to = github_branch_default.this
  id = "platform-infra"
}

import {
  for_each = var.stage >= 4 ? toset(["develop"]) : toset([])
  to       = github_repository_ruleset.legacy_develop[each.key]
  id       = "platform-infra:28547607"
}
