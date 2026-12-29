# DEV idle scale-to-zero (opt-in, default off). Gateway access logs are the only public-traffic signal
# (Tunnel, no ALB). After 10 idle minutes every listed service is set to 0 tasks. Nothing here scales up.
variable "idle_scale_to_zero_enabled" {
  description = "DEV opt-in: scale Gateway, Core, Carelog and Finance to 0 tasks after 10 minutes without Gateway access requests. Off keeps the plan unchanged."
  type        = bool
  default     = false
}

variable "idle_scale_to_zero_peer_services" {
  description = "ECS service names of the Carelog and Finance services owned by their own roots. Both must exist before enabling: the scalable targets reference them by name."
  type        = map(string)
  default = {
    carelog = "ranikun-carelog-dev-api"
    finance = "ranikun-finance-dev-api"
  }
}

# DEV opt-in (RPL-201, default off): also scale to 0 when the Gateway is stopped but a product service still runs.
variable "idle_scale_to_zero_gateway_absent_enabled" {
  description = "DEV opt-in: also scale services to 0 when the Gateway has no running tasks while Core, Carelog or Finance still runs for 10 minutes. Off keeps the plan unchanged."
  type        = bool
  default     = false
}

# Hold switch for ECS deploys and manual wake-ups. Keep true except during a rollout; see environments/dev/platform/README.md.
variable "idle_scale_to_zero_alarm_actions_enabled" {
  description = "DEV hold: false stops the idle alarm from running scale-to-zero while the alarm keeps evaluating. Default true."
  type        = bool
  default     = true
}

module "idle_scale_to_zero" {
  source                = "../../../modules/idle-scale-to-zero"
  enabled               = var.idle_scale_to_zero_enabled
  alarm_actions_enabled = var.idle_scale_to_zero_alarm_actions_enabled
  # RPL-201 opt-in. Default false: the module adds no metric queries and the description stays the same.
  gateway_absent_scale_to_zero = var.idle_scale_to_zero_gateway_absent_enabled
  # DEV only. The module default stays 5; this root is the only caller and sets the DEV value.
  idle_evaluation_minutes = 10
  name_prefix             = var.name_prefix
  cluster_arn             = var.cluster_arn
  gateway_log_group_name  = module.gateway.log_group_name
  services = merge(
    { gateway = module.gateway.service_name, core = module.core.service_name },
    var.idle_scale_to_zero_peer_services,
  )
  tags = var.tags
}

output "idle_scale_to_zero_alarm_name" { value = module.idle_scale_to_zero.alarm_name }
output "idle_scale_to_zero_alarm_actions_enabled" { value = module.idle_scale_to_zero.alarm_actions_enabled }
output "idle_scale_to_zero_scalable_resource_ids" { value = module.idle_scale_to_zero.scalable_resource_ids }
output "idle_scale_to_zero_gateway_absent_enabled" { value = module.idle_scale_to_zero.gateway_absent_enabled }
