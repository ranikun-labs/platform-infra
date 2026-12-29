output "erase_statements" {
  value = local.erase_statements
}

output "logs_statements" {
  value = local.logs_statements
}

output "scheduler_statements" {
  value = local.scheduler_statements
}

# Role policies: the erase grant and the own-log grant are separate policies, as in the withdrawal check.
output "erase_policy_json" {
  value = jsonencode({ Version = "2012-10-17", Statement = local.erase_statements })
}

output "logs_policy_json" {
  value = jsonencode({ Version = "2012-10-17", Statement = local.logs_statements })
}

output "scheduler_policy_json" {
  value = jsonencode({ Version = "2012-10-17", Statement = local.scheduler_statements })
}

# The ceiling of the function role: the same statements as the two role policies together, so the role can never exceed it.
output "function_boundary_json" {
  value = jsonencode({ Version = "2012-10-17", Statement = concat(local.erase_statements, local.logs_statements) })
}

output "scheduler_boundary_json" {
  value = jsonencode({ Version = "2012-10-17", Statement = local.scheduler_statements })
}
