output "function_url" {
  description = "Wake endpoint for the Worker (HMAC-signed requests). Null while ecs_wake_enabled is false."
  value       = one(aws_lambda_function_url.wake[*].function_url)
}

output "function_name" {
  value = one(aws_lambda_function.wake[*].function_name)
}

output "secret_name" {
  description = "Secrets Manager secret holding the HMAC key. The Owner sets the value out-of-band."
  value       = one(aws_secretsmanager_secret.wake[*].name)
}

output "wake_services" {
  description = "The complete allow-list of ECS services this Lambda may start."
  value = {
    always  = local.always
    targets = local.targets
  }
}
