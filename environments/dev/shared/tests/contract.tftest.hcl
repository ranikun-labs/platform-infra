mock_provider "aws" {}

variables {
  aws_region              = "ap-northeast-2"
  aws_account_id          = "111122223333"
  vpc_cidr                = "10.20.0.0/16"
  availability_zones      = ["ap-northeast-2a", "ap-northeast-2c"]
  public_subnet_cidrs     = ["10.20.0.0/24", "10.20.1.0/24"]
  private_subnet_cidrs    = ["10.20.10.0/24", "10.20.11.0/24"]
  database_engine_version = "16.15"
}

run "baseline" {
  command = plan

  assert {
    condition     = aws_rds_cluster.database.serverlessv2_scaling_configuration[0].min_capacity == 0 && aws_rds_cluster.database.serverlessv2_scaling_configuration[0].max_capacity == var.aurora_max_capacity && var.aurora_max_capacity == 2 && aws_rds_cluster.database.serverlessv2_scaling_configuration[0].seconds_until_auto_pause == 900
    error_message = "DEV defaults must pause after fifteen idle minutes, wire max_capacity to aurora_max_capacity, and keep the code default of 2 ACU."
  }
  assert {
    condition     = !aws_rds_cluster_instance.database.publicly_accessible && aws_rds_cluster.database.storage_encrypted && aws_rds_cluster.database.deletion_protection && length(aws_vpc_security_group_ingress_rule.database) == 0
    error_message = "The DB must be private, protected and closed until explicit workload grants."
  }
}

run "max_capacity_override_is_wired" {
  command = plan

  variables {
    aurora_max_capacity = 1
  }

  assert {
    condition     = aws_rds_cluster.database.serverlessv2_scaling_configuration[0].max_capacity == 1
    error_message = "An explicit aurora_max_capacity must override the default 2 ACU cap."
  }
}

# Validation: max must be 1..256 in 0.5 ACU steps and >= min. Accepting 1 at the min==max boundary.
run "max_capacity_accepts_one_at_min_boundary" {
  command = plan

  variables {
    database_min_capacity = 1
    aurora_max_capacity   = 1
  }

  assert {
    condition     = aws_rds_cluster.database.serverlessv2_scaling_configuration[0].max_capacity == 1 && aws_rds_cluster.database.serverlessv2_scaling_configuration[0].min_capacity == 1
    error_message = "Max 1 ACU must be accepted, including when equal to the minimum."
  }
}

run "max_capacity_rejects_non_half_step" {
  command = plan

  variables {
    aurora_max_capacity = 1.1
  }

  expect_failures = [var.aurora_max_capacity]
}

run "max_capacity_rejects_below_min" {
  command = plan

  variables {
    database_min_capacity = 2
    aurora_max_capacity   = 1
  }

  expect_failures = [var.aurora_max_capacity]
}

run "optional_warm_capacity" {
  command = plan

  variables {
    database_min_capacity = 0.5
  }

  assert {
    condition     = aws_rds_cluster.database.serverlessv2_scaling_configuration[0].min_capacity == 0.5
    error_message = "An explicit warm minimum must override the 0 ACU default."
  }
}

# Force-SSL is opt-in. Off keeps the live cluster on the default parameter group with no new group resource.
run "force_ssl_group_is_opt_in" {
  command = plan

  assert {
    condition     = length(aws_rds_cluster_parameter_group.force_ssl) == 0
    error_message = "With enforce_ssl_parameter_group off, no custom parameter group may be created or attached."
  }
}

run "force_ssl_group_when_enabled" {
  command = plan

  variables {
    enforce_ssl_parameter_group = true
  }

  assert {
    condition     = aws_rds_cluster_parameter_group.force_ssl[0].family == "aurora-postgresql16" && [for p in aws_rds_cluster_parameter_group.force_ssl[0].parameter : p.name == "rds.force_ssl" && p.value == "1" && p.apply_method == "pending-reboot"][0]
    error_message = "The opt-in group must be the Aurora PostgreSQL 16 family with rds.force_ssl=1 applied at reboot."
  }
  assert {
    condition     = aws_rds_cluster.database.db_cluster_parameter_group_name == aws_rds_cluster_parameter_group.force_ssl[0].name
    error_message = "When enabled, the cluster must attach the opt-in group (not the default group)."
  }
}

run "ipv6_path_off_creates_nothing" {
  command = plan

  assert {
    condition     = length(aws_vpc_ipv6_cidr_block_association.shared) == 0 && length(aws_egress_only_internet_gateway.shared) == 0 && length(aws_route.private_ipv6_egress) == 0
    error_message = "With the IPv6 switch off, no IPv6 resource may be planned."
  }
  assert {
    condition     = alltrue([for s in aws_subnet.private : s.ipv6_cidr_block == null])
    error_message = "With the IPv6 switch off, private subnets must keep no IPv6 CIDR (no in-place change)."
  }
}

run "ipv6_path_on_is_egress_only_and_private" {
  command = plan

  variables {
    ipv6_ssm_path_enabled = true
  }

  assert {
    condition     = length(aws_egress_only_internet_gateway.shared) == 1 && length(aws_route.private_ipv6_egress) == 1 && aws_route.private_ipv6_egress[0].destination_ipv6_cidr_block == "::/0"
    error_message = "The IPv6 path must be one egress-only gateway and a ::/0 route on the private table."
  }
  assert {
    condition     = length(aws_vpc_security_group_ingress_rule.database) == 0 && length(aws_vpc_security_group_ingress_rule.valkey) == 0
    error_message = "The IPv6 switch must not open any inbound rule."
  }
}

