# RPL-647: the web-alias invoke is document-hub only and off by default. Plan only, no AWS call.

variables {
  aws_account_id = "111122223333"
  aws_region     = "ap-northeast-2"
  bucket_name    = "example-dev-lambda-artifacts"
  products       = { for k, p in jsondecode(file("../../config/dev-lambda-products.json")).products : k => p if try(p.dev_lambda_release, false) }
}

run "off_for_identity_plans_no_guard_and_no_invoke" {
  command = plan

  variables {
    product = "identity"
  }

  assert {
    condition     = length(terraform_data.invoke_web_alias_guard) == 0
    error_message = "With the switch off no guard resource may be planned."
  }

  assert {
    condition     = !strcontains(output.policy_json, "lambda:InvokeFunction")
    error_message = "With the switch off the policy must not contain lambda:InvokeFunction."
  }
}

run "on_for_document_hub_grants_exactly_the_web_alias" {
  command = plan

  variables {
    product          = "document-hub"
    invoke_web_alias = true
  }

  assert {
    condition     = length(terraform_data.invoke_web_alias_guard) == 1
    error_message = "The guard must be planned when the switch is on."
  }

  assert {
    condition     = strcontains(output.policy_json, "arn:aws:lambda:ap-northeast-2:111122223333:function:dev-platform-document-hub:web")
    error_message = "The grant must name the web alias ARN."
  }

}

run "on_for_another_product_is_refused" {
  command = plan

  variables {
    product          = "identity"
    invoke_web_alias = true
  }

  expect_failures = [
    terraform_data.invoke_web_alias_guard,
  ]
}
