# SES sending domain for DevAI beta invite email (RPL-426).
# Gate: notify_ses_enabled (default false). Off creates nothing, so merging this file changes no DEV resources.
# Why platform, not shared: the only consumer is the beta Lambda role in beta-devai-iam.tf (#73), which lives here.
# shared README/ownership doc reserve shared for network and physical DB. Trade-off: an SES identity is account-scoped,
# so a later second product needs a state move to shared; that is cheaper than splitting a single consumer now.
# DNS is NOT created here. The Owner enters the records from output notify_ses_dns_records (Cloudflare, manual).
# PITR: unchanged. This file does not touch the beta DynamoDB table.
# Not here: SNS (M-20 forbids new SNS), receiving rules, any mail server. Reply-To is per send (SES has no identity-level
# Reply-To); the address comes from the tfvars secret via beta_reply_to_address and is never an output.

locals {
  ses_notify_enabled      = var.notify_ses_enabled
  ses_notify_domain       = "notify.ranikunlabs.com"
  ses_mail_from_domain    = "mail.notify.ranikunlabs.com"
  ses_invite_from_address = "invite@notify.ranikunlabs.com"
  # Fixed name (not name_prefix): the boundary in release-boundaries hard-codes this ARN for the beta SES scope.
  ses_configuration_set_name = "${local.platform_table_env}-platform-beta-invite"
  ses_event_types            = ["SEND", "DELIVERY", "BOUNCE", "COMPLAINT", "REJECT"]

  # one() yields null while the gate is off. No try(): a missing token must fail, not publish a blank DNS name.
  ses_dkim_tokens = one(aws_sesv2_email_identity.notify[*].dkim_signing_attributes[0].tokens)

  # Easy DKIM RSA_2048_BIT issues exactly 3 tokens. 0 while disabled, so nothing is indexed then.
  # A token list that is not exactly 3 is caught by the precondition on notify_ses_dns_records.
  ses_dkim_count = local.ses_notify_enabled ? 3 : 0

  ses_dns_records = concat(
    [for i in range(local.ses_dkim_count) : {
      purpose = "DKIM"
      type    = "CNAME"
      name    = "${local.ses_dkim_tokens[i]}._domainkey.${local.ses_notify_domain}"
      value   = "${local.ses_dkim_tokens[i]}.dkim.amazonses.com"
    }],
    [
      {
        purpose = "MAIL FROM MX"
        type    = "MX"
        name    = local.ses_mail_from_domain
        value   = "10 feedback-smtp.${var.aws_region}.amazonses.com"
      },
      {
        purpose = "MAIL FROM SPF"
        type    = "TXT"
        name    = local.ses_mail_from_domain
        value   = "v=spf1 include:amazonses.com ~all"
      },
      {
        purpose = "DMARC"
        type    = "TXT"
        name    = "_dmarc.${local.ses_notify_domain}"
        value   = "v=DMARC1; p=none; adkim=s; aspf=r"
      },
    ]
  )
}

resource "aws_sesv2_configuration_set" "notify" {
  count                  = local.ses_notify_enabled ? 1 : 0
  configuration_set_name = local.ses_configuration_set_name

  reputation_options {
    reputation_metrics_enabled = true
  }

  sending_options {
    sending_enabled = true
  }

  # AWS always returns DeliveryOptions (SharedPoolDeliveryMode=ACCOUNT); declare it empty to avoid perpetual drift.
  delivery_options {}

  # Suppress addresses after a hard bounce or complaint, so repeat invites do not hit bad addresses.
  suppression_options {
    suppressed_reasons = ["BOUNCE", "COMPLAINT"]
  }
}

# CloudWatch metrics only (no SNS). The dimension value is a static default; MESSAGE_TAG lets the sender override it.
resource "aws_sesv2_configuration_set_event_destination" "notify_cloudwatch" {
  count                  = local.ses_notify_enabled ? 1 : 0
  configuration_set_name = aws_sesv2_configuration_set.notify[0].configuration_set_name
  event_destination_name = "invite-cloudwatch"

  event_destination {
    enabled              = true
    matching_event_types = local.ses_event_types

    cloud_watch_destination {
      dimension_configuration {
        default_dimension_value = "beta-invite"
        dimension_name          = "ses_notify"
        dimension_value_source  = "MESSAGE_TAG"
      }
    }
  }
}

resource "aws_sesv2_email_identity" "notify" {
  count                  = local.ses_notify_enabled ? 1 : 0
  email_identity         = local.ses_notify_domain
  configuration_set_name = aws_sesv2_configuration_set.notify[0].configuration_set_name

  # Easy DKIM with a 2048-bit key. Three CNAME tokens are published as output notify_ses_dns_records.
  dkim_signing_attributes {
    next_signing_key_length = "RSA_2048_BIT"
  }
}

resource "aws_sesv2_email_identity_mail_from_attributes" "notify" {
  count                  = local.ses_notify_enabled ? 1 : 0
  email_identity         = aws_sesv2_email_identity.notify[0].email_identity
  mail_from_domain       = local.ses_mail_from_domain
  behavior_on_mx_failure = "USE_DEFAULT_VALUE"
}

output "notify_ses_identity_arn" {
  description = "ARN of the notify.ranikunlabs.com SES identity (feeds #73 beta_ses_identity_arn). null while notify_ses_enabled is false."
  value       = one(aws_sesv2_email_identity.notify[*].arn)
}

output "notify_ses_from_address" {
  description = "Invite From address (feeds #73 beta_ses_from_address). null while notify_ses_enabled is false."
  value       = local.ses_notify_enabled ? local.ses_invite_from_address : null
}

output "notify_ses_configuration_set_name" {
  description = "Configuration set associated with the identity as its default. null while notify_ses_enabled is false."
  value       = one(aws_sesv2_configuration_set.notify[*].configuration_set_name)
}

output "notify_ses_configuration_set_arn" {
  description = "ARN of the notify configuration set (feeds #73 beta_ses_configuration_set_arn). null while notify_ses_enabled is false."
  value       = one(aws_sesv2_configuration_set.notify[*].arn)
}

output "notify_ses_dns_records" {
  description = "DNS records the Owner enters manually (6 total): 3 DKIM CNAMEs, MAIL FROM MX and SPF TXT, DMARC TXT. null while notify_ses_enabled is false. Not sensitive."
  value       = local.ses_notify_enabled ? local.ses_dns_records : null

  precondition {
    condition = !local.ses_notify_enabled || (
      length(coalesce(local.ses_dkim_tokens, [])) == 3 &&
      alltrue([for t in coalesce(local.ses_dkim_tokens, []) : t != ""])
    )
    error_message = "Easy DKIM must return exactly 3 non-empty tokens. Refusing to publish a partial DNS record set."
  }
}
