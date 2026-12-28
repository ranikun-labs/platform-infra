# RPL-633 log retention ceiling: 30 days. CloudWatch accepts these values; 60 and 90 are refused.
# Mock provider, plan only. No AWS call.
mock_provider "aws" {}

variables {
  aws_account_id = "111122223333"
}

run "thirty_days_is_accepted" {
  command = plan
  variables {
    log_retention_days = 30
  }
}

run "fourteen_days_is_accepted" {
  command = plan
  variables {
    log_retention_days = 14
  }
}

run "sixty_days_is_refused" {
  command = plan
  variables {
    log_retention_days = 60
  }
  expect_failures = [var.log_retention_days]
}

run "ninety_days_is_refused" {
  command = plan
  variables {
    log_retention_days = 90
  }
  expect_failures = [var.log_retention_days]
}
