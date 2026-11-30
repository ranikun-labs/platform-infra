# Runs every shared fixture case through the Terraform rules. Expected verdicts come from the same JSON file that the
# Python/jq equivalence test reads, so a case cannot pass one side and fail the other.
variables {
  app_container_name = "ranikun-platform-dev-gateway"
  containers         = { for c in jsondecode(file("../../scripts/tests/fixtures/quick-tunnel/cases.json")).cases : c.id => c.container }
}

run "shared_fixture_verdicts_match_expectations" {
  command = plan

  assert {
    condition = alltrue([for c in jsondecode(file("../../scripts/tests/fixtures/quick-tunnel/cases.json")).cases :
      output.allowed[c.id] == (c.expect == "allow")
    ])
    error_message = "Terraform Quick Tunnel verdict differs from the shared fixture expectation for at least one case."
  }
}
