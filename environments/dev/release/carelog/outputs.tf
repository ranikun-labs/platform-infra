
output "migrate" {
  value = {
    task_family    = local.migrate_family
    log_group_name = aws_cloudwatch_log_group.migrate.name
    execution_role = aws_iam_role.migrate_execution.arn
  }
}
