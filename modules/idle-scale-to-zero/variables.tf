variable "enabled" {
  description = "Opt-in. When false the module creates nothing."
  type        = bool
  default     = false
  validation {
    condition     = !var.enabled || (var.gateway_log_group_name != null && length(var.services) > 0)
    error_message = "When enabled, gateway_log_group_name and at least one service are required."
  }
}

variable "name_prefix" {
  description = "Prefix for the metric filter, alarm and scaling policy names (for example ranikun-dev)."
  type        = string
}

variable "cluster_arn" {
  description = "ECS cluster ARN that hosts the services. The cluster name is parsed from it."
  type        = string
  validation {
    condition     = can(regex("^arn:aws:ecs:[^:]+:[0-9]{12}:cluster/[^/]+$", var.cluster_arn))
    error_message = "cluster_arn must be an ECS cluster ARN without a path."
  }
}

variable "gateway_log_group_name" {
  description = "CloudWatch log group of the Gateway task. Its access-log lines are the only public-traffic signal (Tunnel, no ALB)."
  type        = string
  default     = null
}

variable "services" {
  description = "Map of logical name to ECS service name to scale. Every entry gets its own scalable target and ExactCapacity 0 policy."
  type        = map(string)
  default     = {}
}

variable "metric_namespace" {
  type    = string
  default = "RanikunDev/IdleScaleToZero"
  validation {
    condition     = !startswith(var.metric_namespace, "AWS/")
    error_message = "AWS/ namespaces are reserved."
  }
}

variable "alarm_actions_enabled" {
  description = "Hold switch. true (default) lets the alarm run the scale-to-zero policies. Set false before an ECS deployment or manual maintenance so the alarm cannot set desired count to 0 mid-rollout, then set true again after the rollout. The alarm keeps evaluating while false."
  type        = bool
  default     = true
}

# Named in minutes because the idle metric queries use period = 60 (see main.tf). Default 5 keeps every existing caller unchanged.
variable "idle_evaluation_minutes" {
  description = "Consecutive idle 1-minute periods before the alarm fires (evaluation_periods = datapoints_to_alarm). Default 5."
  type        = number
  default     = 5
  validation {
    condition     = var.idle_evaluation_minutes >= 1 && var.idle_evaluation_minutes <= 60 && floor(var.idle_evaluation_minutes) == var.idle_evaluation_minutes
    error_message = "idle_evaluation_minutes must be a whole number from 1 to 60."
  }
}

# Opt-in (RPL-201). The access-log signal is silent while the Gateway is stopped, so a product started alone would never
# scale down. When true, the same alarm also fires if the Gateway has no running tasks, no probe lines, and a product
# service has running tasks, for idle_evaluation_minutes. Still scale-to-zero only. Off keeps the plan unchanged.
variable "gateway_absent_scale_to_zero" {
  description = "Opt-in, default false. Also scale every service to 0 when the Gateway has no running tasks and no probe lines while another service still has running tasks for idle_evaluation_minutes."
  type        = bool
  default     = false
}

variable "gateway_service_key" {
  description = "Key in services that names the Gateway service. Used only when gateway_absent_scale_to_zero is true."
  type        = string
  default     = "gateway"
}

variable "tags" {
  type    = map(string)
  default = {}
}
