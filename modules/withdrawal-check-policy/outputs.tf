output "read_statements" {
  value = local.read_statements
}

output "logs_statements" {
  value = local.logs_statements
}

output "scheduler_statements" {
  value = local.scheduler_statements
}

# The function role policies are these documents. Boundary = read + logs (the ceiling of the function role).
output "read_policy_json" {
  value = jsonencode({ Version = "2012-10-17", Statement = local.read_statements })
}

output "logs_policy_json" {
  value = jsonencode({ Version = "2012-10-17", Statement = local.logs_statements })
}

output "scheduler_policy_json" {
  value = jsonencode({ Version = "2012-10-17", Statement = local.scheduler_statements })
}

output "function_boundary_json" {
  value = jsonencode({ Version = "2012-10-17", Statement = concat(local.read_statements, local.logs_statements) })
}

output "scheduler_boundary_json" {
  value = jsonencode({ Version = "2012-10-17", Statement = local.scheduler_statements })
}
