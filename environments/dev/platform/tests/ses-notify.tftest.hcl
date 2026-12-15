mock_provider "aws" {
  mock_data "aws_iam_policy_document" {
    defaults = { json = "{\"Version\":\"2012-10-17\",\"Statement\":[]}" }
  }
}

variables {
  core_task_permissions_boundary_arn = "arn:aws:iam::111122223333:policy/dev-boundary/dev-platform-core-task"
  aws_region                         = "ap-northeast-2"
  aws_account_id                     = "111122223333"
  name_prefix                        = "test-dev"
  vpc_id                             = "vpc-0123456789abcdef0"
  private_subnet_ids                 = ["subnet-0123456789abcdef0", "subnet-0123456789abcdef1"]
  public_subnet_ids                  = ["subnet-0123456789abcdef2", "subnet-0123456789abcdef3"]
  cluster_arn                        = "arn:aws:ecs:ap-northeast-2:111122223333:cluster/test-dev"
  namespace_id                       = "ns-0123456789abcdef0"
  namespace_name                     = "dev.internal"
  certificate_arn                    = "arn:aws:acm:ap-northeast-2:111122223333:certificate/11111111-1111-1111-1111-111111111111"
  alb_ingress_cidrs                  = ["192.0.2.0/24"]
  gateway_readiness_path             = "/actuator/health/readiness"
  gateway_runtime = {
    image                  = "111122223333.dkr.ecr.ap-northeast-2.amazonaws.com/gateway@sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
    ecr_repository_arn     = "arn:aws:ecr:ap-northeast-2:111122223333:repository/gateway"
    cpu                    = 256
    memory                 = 512
    environment            = {}
    secrets                = {}
    execution_secret_arns  = []
    execution_kms_key_arns = []
    health_check           = { command = ["CMD", "/test"], interval = 30, timeout = 5, retries = 3, start_period = 30 }
    log_retention_days     = 7
  }
  core_runtime = {
    image                  = "111122223333.dkr.ecr.ap-northeast-2.amazonaws.com/core@sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
    ecr_repository_arn     = "arn:aws:ecr:ap-northeast-2:111122223333:repository/core"
    cpu                    = 256
    memory                 = 512
    environment            = {}
    secrets                = {}
    execution_secret_arns  = []
    execution_kms_key_arns = []
    health_check           = { command = ["CMD", "/test"], interval = 30, timeout = 5, retries = 3, start_period = 30 }
    log_retention_days     = 7
  }
}


# RPL-426: SES sending domain for beta invites. Mock provider; plan-only. Tokens and ARNs are unknown at plan, so
# assertions use configuration values and the output lengths. Apply-time token values are NOT covered here.

run "ses_default_is_off" {
  command = plan

  assert {
    condition     = length(aws_sesv2_email_identity.notify) == 0 && length(aws_sesv2_email_identity_mail_from_attributes.notify) == 0 && length(aws_sesv2_configuration_set.notify) == 0 && length(aws_sesv2_configuration_set_event_destination.notify_cloudwatch) == 0
    error_message = "notify_ses_enabled must default to false: no SES resources may be planned without the gate."
  }
}

run "ses_disabled_creates_no_ses_resources" {
  command = plan

  variables {
    notify_ses_enabled = false
  }

  assert {
    condition     = length(aws_sesv2_email_identity.notify) == 0 && length(aws_sesv2_email_identity_mail_from_attributes.notify) == 0 && length(aws_sesv2_configuration_set.notify) == 0 && length(aws_sesv2_configuration_set_event_destination.notify_cloudwatch) == 0
    error_message = "With notify_ses_enabled=false the root must create 0 SES resources."
  }
  assert {
    condition     = output.notify_ses_dns_records == null && output.notify_ses_from_address == null && output.notify_ses_configuration_set_name == null && output.notify_ses_configuration_set_arn == null
    error_message = "With notify_ses_enabled=false the SES outputs must be null."
  }
}

run "ses_enabled_creates_identity_mail_from_and_config_set" {
  command = plan

  variables {
    notify_ses_enabled = true
  }

  assert {
    condition     = aws_sesv2_configuration_set.notify[0].configuration_set_name == "dev-platform-beta-invite"
    error_message = "The configuration set name must be dev-platform-beta-invite (the boundary hard-codes this ARN)."
  }
  assert {
    condition     = aws_sesv2_email_identity.notify[0].email_identity == "notify.ranikunlabs.com"
    error_message = "The SES identity must be notify.ranikunlabs.com."
  }
  assert {
    condition     = aws_sesv2_email_identity.notify[0].dkim_signing_attributes[0].next_signing_key_length == "RSA_2048_BIT"
    error_message = "Easy DKIM key length must be RSA_2048_BIT."
  }
  assert {
    condition     = aws_sesv2_email_identity.notify[0].configuration_set_name == aws_sesv2_configuration_set.notify[0].configuration_set_name
    error_message = "The identity must use the notify configuration set as its default."
  }
  assert {
    condition     = aws_sesv2_email_identity_mail_from_attributes.notify[0].mail_from_domain == "mail.notify.ranikunlabs.com" && aws_sesv2_email_identity_mail_from_attributes.notify[0].behavior_on_mx_failure == "USE_DEFAULT_VALUE"
    error_message = "Custom MAIL FROM must be mail.notify.ranikunlabs.com with USE_DEFAULT_VALUE on MX failure."
  }
  assert {
    condition     = toset(aws_sesv2_configuration_set.notify[0].suppression_options[0].suppressed_reasons) == toset(["BOUNCE", "COMPLAINT"])
    error_message = "Suppression must cover exactly BOUNCE and COMPLAINT."
  }
  assert {
    condition     = aws_sesv2_configuration_set.notify[0].reputation_options[0].reputation_metrics_enabled == true && aws_sesv2_configuration_set.notify[0].sending_options[0].sending_enabled == true
    error_message = "Reputation metrics and sending must be enabled on the configuration set."
  }
  assert {
    condition     = length(aws_sesv2_configuration_set.notify[0].delivery_options) == 1
    error_message = "delivery_options block must be declared (empty) so AWS-returned defaults do not cause perpetual drift (RPL-426)."
  }
  assert {
    condition     = length(aws_sesv2_configuration_set_event_destination.notify_cloudwatch) == 1 && aws_sesv2_configuration_set_event_destination.notify_cloudwatch[0].event_destination[0].enabled == true && length(aws_sesv2_configuration_set_event_destination.notify_cloudwatch[0].event_destination[0].cloud_watch_destination) == 1
    error_message = "The event destination must be enabled and of type cloud_watch_destination (no SNS)."
  }
  assert {
    condition     = toset(aws_sesv2_configuration_set_event_destination.notify_cloudwatch[0].event_destination[0].matching_event_types) == toset(["SEND", "DELIVERY", "BOUNCE", "COMPLAINT", "REJECT"])
    error_message = "Event destination must match SEND, DELIVERY, BOUNCE, COMPLAINT and REJECT."
  }
  assert {
    condition     = output.notify_ses_from_address == "invite@notify.ranikunlabs.com" && length(output.notify_ses_dns_records) == 6
    error_message = "From address must be invite@notify.ranikunlabs.com and 6 DNS records must be output (3 DKIM, MAIL FROM MX and SPF, DMARC)."
  }
}

# Reply-To is PII: it is a sensitive input with no resource or output use in this root.
run "beta_reply_to_rejects_non_email" {
  command = plan

  variables {
    beta_reply_to_address = "not-an-email"
  }

  expect_failures = [var.beta_reply_to_address]
}
