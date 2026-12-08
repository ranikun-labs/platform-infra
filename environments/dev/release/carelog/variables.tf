variable "aws_account_id" {
  type = string
  validation {
    condition     = can(regex("^[0-9]{12}$", var.aws_account_id))
    error_message = "Supply the 12-digit DEV account ID."
  }
}
variable "aws_region" {
  type = string
  validation {
    condition     = can(regex("^[a-z]{2}(-gov)?-[a-z]+-[0-9]+$", var.aws_region)) && !startswith(var.aws_region, "us-gov-")
    error_message = "Supply a commercial AWS region."
  }
}
variable "github_oidc_provider_arn" {
  type        = string
  description = "ARN of the existing account-wide GitHub OIDC provider; managed by its separate owner."
  validation {
    condition     = var.github_oidc_provider_arn == "arn:aws:iam::${var.aws_account_id}:oidc-provider/token.actions.githubusercontent.com"
    error_message = "Use the existing GitHub provider in the DEV account."
  }
}
variable "cluster_name" {
  type        = string
  description = "Existing DEV ECS cluster name."
  validation {
    condition     = can(regex("^[A-Za-z0-9_-]*dev[A-Za-z0-9_-]*$", var.cluster_name))
    error_message = "Cluster name must contain dev and use ECS name characters."
  }
}
variable "tags" {
  type    = map(string)
  default = {}
}

variable "github_oidc_subjects" {
  type        = map(object({ publish = string, deploy = string }))
  description = "Confirmed exact per-environment caller subjects; keys must match this owner's workloads. No fallback to inferred or legacy subjects."
  validation {
    condition     = toset(keys(var.github_oidc_subjects)) == toset(["carelog"])
    error_message = "Supply exact publish/deploy subjects for only: carelog."
  }
}

variable "permissions_boundaries" {
  type = map(object({ publish = string, deploy = string }))
  validation {
    condition     = toset(keys(var.permissions_boundaries)) == toset(["carelog"])
    error_message = "Supply reviewed per-workload publisher and deployer boundaries."
  }
}
# DEV migrate task inputs. Values come from the reviewed DEV tfvars (not committed here). Subnets and the security group
# are NOT here: the workflow takes them from the repository variables DEV_MIGRATE_SUBNET_IDS and DEV_MIGRATE_SECURITY_GROUP_ID
# (single source; they are not used by any Terraform resource).
variable "migrate" {
  description = "One-off Flyway task inputs for the DEV Aurora cluster (RPL-387). jdbc_url must not carry credentials."
  sensitive   = true
  type = object({
    db_cluster_identifier              = string
    db_secret_arn                      = string
    jdbc_url                           = string
    schema                             = string
    execution_permissions_boundary_arn = string
    image_baseline                     = string
    log_retention_days                 = optional(number, 30)
  })
  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{0,62}$", var.migrate.db_cluster_identifier))
    error_message = "db_cluster_identifier must be a lowercase RDS cluster identifier."
  }
  validation {
    condition     = can(regex("^arn:aws:secretsmanager:[a-z0-9-]+:[0-9]{12}:secret:ranikun/dev/carelog/migrate-db-[A-Za-z0-9]{6}$", var.migrate.db_secret_arn))
    error_message = "db_secret_arn must be the exact ranikun/dev/carelog/migrate-db secret ARN (dedicated migrate account; no JSON-key suffix)."
  }
  validation {
    condition     = can(regex("^jdbc:postgresql://[^@/?]+(:[0-9]+)?/[A-Za-z0-9_-]+(\\?[^@]*)?$", var.migrate.jdbc_url)) && !can(regex("(?i)password=", var.migrate.jdbc_url))
    error_message = "jdbc_url must be jdbc:postgresql://host[:port]/db with no user or password. Credentials come from the secret."
  }
  validation {
    # Must match the schema that carries Carelog's flyway_schema_history (currentSchema=carelog in the app datasource URL).
    condition     = can(regex("^[a-z_][a-z0-9_]{0,62}$", var.migrate.schema)) && var.migrate.schema == "carelog"
    error_message = "schema must be carelog: the app writes its Flyway history there (currentSchema=carelog)."
  }
  validation {
    condition     = can(regex("^arn:aws:iam::[0-9]{12}:policy/.+$", var.migrate.execution_permissions_boundary_arn))
    error_message = "execution_permissions_boundary_arn must be an IAM policy ARN."
  }
  validation {
    condition     = can(regex("^flyway/flyway@sha256:[0-9a-f]{64}$", var.migrate.image_baseline))
    error_message = "image_baseline must be the flyway/flyway digest (@sha256:...) pinned to the app's flyway-core 10.20.1 build. Tags are not accepted."
  }
}
