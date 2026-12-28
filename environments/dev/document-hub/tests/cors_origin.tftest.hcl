# RPL-633: the hub's allowed origin value. Empty or the one approved origin. Mock-free plan, no AWS call.
mock_provider "aws" {}

variables {
  aws_account_id = "111122223333"
}

run "empty_origin_is_accepted" {
  command = plan
  variables {
    environment = { PLATFORM_DOCUMENT_HUB_CORS_ALLOWED_ORIGINS = "" }
  }
}

run "approved_origin_is_accepted" {
  command = plan
  variables {
    environment = { PLATFORM_DOCUMENT_HUB_CORS_ALLOWED_ORIGINS = "https://devai.ranikunlabs.com" }
  }
}

run "wildcard_origin_is_refused" {
  command = plan
  variables {
    environment = { PLATFORM_DOCUMENT_HUB_CORS_ALLOWED_ORIGINS = "*" }
  }
  expect_failures = [var.environment]
}
