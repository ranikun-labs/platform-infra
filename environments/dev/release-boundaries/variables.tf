variable "aws_account_id" {
  description = "12-digit DEV account ID."
  type        = string
  validation {
    condition     = can(regex("^[0-9]{12}$", var.aws_account_id))
    error_message = "aws_account_id must be the 12-digit DEV account ID."
  }
}

variable "aws_region" {
  type    = string
  default = "ap-northeast-2"
  validation {
    condition     = can(regex("^[a-z]{2}-[a-z]+-[0-9]+$", var.aws_region))
    error_message = "Supply a commercial AWS region (ap-northeast-2 for DEV)."
  }
}

variable "cluster_name" {
  description = "Existing DEV ECS cluster that hosts the release services."
  type        = string
  default     = "dev-shared"
  validation {
    condition     = can(regex("^[A-Za-z0-9_-]*dev[A-Za-z0-9_-]*$", var.cluster_name))
    error_message = "Cluster name must contain dev and use ECS name characters."
  }
}

# Aurora cluster of the DEV shared stack. Needed only for the carelog migrate statements (RPL-387): the migrate task takes
# a snapshot of this cluster before Flyway runs. No default: the value comes from the reviewed DEV input.
variable "db_cluster_identifier" {
  description = "Aurora cluster identifier of the DEV shared database (carelog migrate snapshot scope)."
  type        = string
  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{0,62}$", var.db_cluster_identifier))
    error_message = "db_cluster_identifier must be a lowercase RDS cluster identifier."
  }
}
