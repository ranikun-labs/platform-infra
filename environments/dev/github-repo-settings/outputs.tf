output "managed_repositories" {
  description = "이 루트가 관리하는 저장소 목록(검증용, 비밀 아님)."
  value       = keys(var.repositories)
}
