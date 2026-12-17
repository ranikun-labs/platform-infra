# 공개 저장소 9개의 secret scanning과 push protection을 켠다.
# 목적: 비밀값이 저장소에 올라가기 전에 push 단계에서 막는다. 공개 저장소는 GitHub Free에서도 쓸 수 있다.
#
# 범위: 이 파일은 저장소의 보안 설정 블록(security_and_analysis)만 관리한다.
#   * 나머지 속성(visibility 포함)은 모두 ignore_changes로 무시한다. 기존 값을 덮어쓰지 않는다.
#     visibility는 Terraform 밖(Owner)에서 관리한다. 공개 범위를 이 파일로 바꾸지 않는다.
#   * prevent_destroy: 이 리소스를 지워도 저장소는 삭제되지 않게 막는다(github_repository 삭제 = 저장소 삭제).
#   * advanced_security는 쓰지 않는다. 공개 저장소에서 GitHub가 고정 값으로 관리하므로 건드리지 않는다.
#
# 적용 전 확인: 첫 plan에 "will be created"가 나오면 import가 빠진 것이다. 그 상태로 apply하지 않는다.

locals {
  # 보안 설정을 켤 저장소(공개 저장소 9개). platform-infra와 oh-my-ai는 범위 밖이다.
  # private 저장소(finance-harness-fe, carelog-fe)는 GitHub Free에서 secret scanning을 쓸 수 없어 제외한다.
  secret_scanning_repositories = toset([
    "harness-foundation-docs",
    "carelog-be",
    "finance-harness-be",
    "platform-services",
    "finance-harness-architecture",
    "shared-ai-architecture",
    "carelog-architecture",
    "react-product-foundation",
    "finance-harness-docs",
  ])
}

import {
  for_each = local.secret_scanning_repositories
  to       = github_repository.secret_scanning[each.key]
  id       = each.key
}

resource "github_repository" "secret_scanning" {
  for_each = local.secret_scanning_repositories
  name     = each.key

  security_and_analysis {
    secret_scanning {
      status = "enabled"
    }
    secret_scanning_push_protection {
      status = "enabled"
    }
  }

  lifecycle {
    prevent_destroy = true
    # 보안 블록 밖의 속성은 현재 값을 유지한다. 이 파일의 목적이 아니므로 덮어쓰지 않는다.
    ignore_changes = [
      visibility,
      description,
      homepage_url,
      has_issues,
      has_discussions,
      has_projects,
      has_wiki,
      has_downloads,
      is_template,
      archived,
      archive_on_destroy,
      auto_init,
      gitignore_template,
      license_template,
      allow_merge_commit,
      allow_squash_merge,
      allow_rebase_merge,
      allow_auto_merge,
      allow_update_branch,
      squash_merge_commit_title,
      squash_merge_commit_message,
      merge_commit_title,
      merge_commit_message,
      delete_branch_on_merge,
      web_commit_signoff_required,
      vulnerability_alerts,
      topics,
      pages,
      template,
    ]
  }
}
