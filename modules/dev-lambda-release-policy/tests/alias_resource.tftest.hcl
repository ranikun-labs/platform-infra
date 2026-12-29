# RPL-633: GetAlias and UpdateAlias take the alias NAME, so AWS checks them against the function ARN. Only document-hub gets
# the function ARN added to that statement (its alias ARNs stay). Other products keep exactly their alias ARNs.
# Plan only, no AWS call. The grant is read from the policy JSON that the release role and its boundary both use.

variables {
  aws_account_id = "111122223333"
  aws_region     = "ap-northeast-2"
  bucket_name    = "example-dev-lambda-artifacts"
  products       = { for k, p in jsondecode(file("../../config/dev-lambda-products.json")).products : k => p if try(p.dev_lambda_release, false) }
}

run "document_hub_alias_statement_adds_the_function_arn_and_keeps_aliases" {
  command = plan

  variables {
    product = "document-hub"
  }

  assert {
    condition     = length([for s in jsondecode(output.policy_json).Statement : s if s.Sid == "LambdaMoveOwnAliases"]) == 1
    error_message = "Exactly one LambdaMoveOwnAliases statement must exist."
  }

  assert {
    condition = (
      contains([for s in jsondecode(output.policy_json).Statement : s.Resource if s.Sid == "LambdaMoveOwnAliases"][0], "arn:aws:lambda:ap-northeast-2:111122223333:function:dev-platform-document-hub") &&
      contains([for s in jsondecode(output.policy_json).Statement : s.Resource if s.Sid == "LambdaMoveOwnAliases"][0], "arn:aws:lambda:ap-northeast-2:111122223333:function:dev-platform-document-hub:web") &&
      contains([for s in jsondecode(output.policy_json).Statement : s.Resource if s.Sid == "LambdaMoveOwnAliases"][0], "arn:aws:lambda:ap-northeast-2:111122223333:function:dev-platform-document-hub:mcp")
    )
    error_message = "The hub's GetAlias/UpdateAlias resources must be the function ARN plus the web and mcp alias ARNs."
  }

  assert {
    condition     = length([for s in jsondecode(output.policy_json).Statement : s.Resource if s.Sid == "LambdaMoveOwnAliases"][0]) == 3
    error_message = "The hub must get exactly three resources (function, web, mcp): no other function or alias is added."
  }

  assert {
    condition = (
      length(regexall("ranikun-platform-dev-identity", output.policy_json)) == 0 &&
      length(regexall("dev-platform-oauth", output.policy_json)) == 0 &&
      length(regexall("dev-platform-mcp-resource", output.policy_json)) == 0
    )
    error_message = "The hub policy must not name identity, OAuth or MCP functions."
  }

  assert {
    condition = (
      [for s in jsondecode(output.policy_json).Statement : s.Action if s.Sid == "LambdaMoveOwnAliases"][0] == ["lambda:GetAlias", "lambda:UpdateAlias"]
    )
    error_message = "The hub's alias statement must keep exactly GetAlias and UpdateAlias."
  }
}

run "identity_alias_statement_is_unchanged_alias_arn_only" {
  command = plan

  variables {
    product = "identity"
  }

  assert {
    condition     = [for s in jsondecode(output.policy_json).Statement : s.Resource if s.Sid == "LambdaMoveOwnAliases"][0] == ["arn:aws:lambda:ap-northeast-2:111122223333:function:ranikun-platform-dev-identity:live"]
    error_message = "identity must keep only its live alias ARN. It must never get the function ARN (its function holds document-hub's alias)."
  }
}

run "oauth_alias_statement_is_unchanged_alias_arn_only" {
  command = plan

  variables {
    product = "devai-oauth"
  }

  assert {
    condition     = [for s in jsondecode(output.policy_json).Statement : s.Resource if s.Sid == "LambdaMoveOwnAliases"][0] == ["arn:aws:lambda:ap-northeast-2:111122223333:function:dev-platform-oauth:live"]
    error_message = "devai-oauth must keep only its live alias ARN."
  }
}

run "mcp_alias_statement_is_unchanged_alias_arn_only" {
  command = plan

  variables {
    product = "devai-mcp"
  }

  assert {
    condition     = [for s in jsondecode(output.policy_json).Statement : s.Resource if s.Sid == "LambdaMoveOwnAliases"][0] == ["arn:aws:lambda:ap-northeast-2:111122223333:function:dev-platform-mcp-resource:live"]
    error_message = "devai-mcp must keep only its live alias ARN."
  }
}
