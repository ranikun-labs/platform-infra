output "trail_names" {
  description = "Trails managed by this root. Empty while the switch is off."
  value       = [for key in sort(keys(local.logs)) : local.logs[key].trail]
}
