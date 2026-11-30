# Single source for Finance naming shared by the Finance root and the bootstrap root. Pure values, no resources.
# Owner = finance is the tag the infra apply role scopes security groups and Cloud Map services by.
locals {
  service_name = "ranikun-finance-dev-api"
  owner_tag    = "finance"
}

output "service_name" {
  value = local.service_name
}

output "owner_tag" {
  value = local.owner_tag
}
