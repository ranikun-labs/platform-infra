output "stage" {
  description = "현재 단계 스위치."
  value       = var.stage
}

output "default_branch" {
  description = "이 root가 관리하는 기본 브랜치 이름(stage 3부터 dev)."
  value       = github_branch_default.this.branch
}

output "protect_main_ruleset_id" {
  description = "protect-main ruleset ID(import 후 28547545가 나와야 한다)."
  value       = github_repository_ruleset.protect_main.ruleset_id
}

output "protect_dev_ruleset_id" {
  description = "protect-dev ruleset ID(2단계 이후). 1단계에서는 null."
  value       = try(github_repository_ruleset.protect_dev[0].ruleset_id, null)
}
