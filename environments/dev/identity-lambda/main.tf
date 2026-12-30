# DEV Identity Lambda (RPL-446, Draft). Platform Core on Lambda: java21, SnapStart, 1024 MB, Non-VPC.
# Source of requirements: platform-services docs/runbooks/dev-ai-auth-config.md (PR 107 branch) and the runtime code.
#
# Nothing is created while identity_lambda_enabled is false. Apply, secret values, deploy and DB cutover are Owner gates.
# Reused (not managed here): the account status and handoff tables, the DEV HTTP API, the SES identity, the dev-boundary policy.
# New: the Lambda, its role and per-table policies, log group, three secret shells, optionally the identity table.

locals {
  on       = var.identity_lambda_enabled ? 1 : 0
  name     = "ranikun-platform-dev-identity"
  devai_on = var.identity_lambda_enabled && var.dev_ai_auth.enabled

  # identity is null until the Owner names the table. Its grant is attached only when that name is known.
  table_arn = {
    account_status = "arn:aws:dynamodb:${var.aws_region}:${var.aws_account_id}:table/${var.account_status_table_name}"
    handoff        = "arn:aws:dynamodb:${var.aws_region}:${var.aws_account_id}:table/${var.handoff_table_name}"
    identity       = var.identity_table_name == null ? null : "arn:aws:dynamodb:${var.aws_region}:${var.aws_account_id}:table/${var.identity_table_name}"
  }

  # Exact API routes sent to the Lambda: the variable list plus the disconnect/handoff pair only when disconnect_enabled is true.
  # The handoff is a BROWSER call (FE fetch POST with Authorization and JSON, credentials omit, so a cross-origin preflight is needed).
  # Evidence: platform-services DevAiDisconnectHttpConfiguration.java:62-83 (OPTIONS permitAll), DevAiDisconnectDynamoFlowTest.java:318-330, oh-my-ai-fe disconnect-handoff.ts:180-199.
  disconnect_route_keys = ["POST /api/v1/auth/dev-ai/disconnect/handoff", "OPTIONS /api/v1/auth/dev-ai/disconnect/handoff"]

  # Google signup confirm and connect confirm (RPL-557). The app serves them only while Google login is on. Browser calls, so each path has its preflight OPTIONS.
  # Source: platform-services DevAiGoogleSignupController, DevAiConnectCodeController and the route list in docs/runbooks/dev-ai-auth-config.md.
  google_route_keys = [
    "GET /api/v1/auth/dev-ai/google/signup",
    "OPTIONS /api/v1/auth/dev-ai/google/signup",
    "POST /api/v1/auth/dev-ai/google/signup/confirm",
    "OPTIONS /api/v1/auth/dev-ai/google/signup/confirm",
    "POST /api/v1/auth/dev-ai/google/signup/disconnect-access",
    "OPTIONS /api/v1/auth/dev-ai/google/signup/disconnect-access",
    "POST /api/v1/auth/dev-ai/consent/email-code/request",
    "OPTIONS /api/v1/auth/dev-ai/consent/email-code/request",
    "POST /api/v1/auth/dev-ai/consent/email-code/confirm",
    "OPTIONS /api/v1/auth/dev-ai/consent/email-code/confirm",
  ]

  # Password reset (RPL-631). Source: platform-services DevAiPasswordResetController.
  password_reset_route_keys = [
    "POST /api/v1/auth/dev-ai/password-reset/request",
    "OPTIONS /api/v1/auth/dev-ai/password-reset/request",
    "POST /api/v1/auth/dev-ai/password-reset/confirm",
    "OPTIONS /api/v1/auth/dev-ai/password-reset/confirm",
  ]

  # The set key is the route key itself, so adding a feature never changes the address of an existing route.
  # Public legal document read (PR 263 in platform-services): GET for the FE, with its OPTIONS preflight. Always on, no switch.
  # Authorization is the same as the other public Dev AI routes (the route resource sets none). Same identity integration.
  legal_route_keys = ["GET /api/v1/auth/dev-ai/legal/current", "OPTIONS /api/v1/auth/dev-ai/legal/current"]

  route_keys = toset(concat(
    var.api_route_keys,
    local.legal_route_keys,
    var.disconnect_enabled ? local.disconnect_route_keys : [],
    var.dev_ai_google.enabled ? local.google_route_keys : [],
    var.dev_ai_password_reset.enabled ? local.password_reset_route_keys : [],
  ))

  # Blank counts as unset, the same as the app.
  terms_set = try(trimspace(var.dev_ai_terms), "") != "" && try(trimspace(var.dev_ai_privacy_notice_version), "") != ""

  log_group = "/aws/lambda/${local.name}"
  log_arn   = "arn:aws:logs:${var.aws_region}:${var.aws_account_id}:log-group:${local.log_group}"

  alias_name = "live"

  # Always-set keys. The Dev AI switches are off unless the Owner turns them on.
  base_environment = {
    PLATFORM_ENVIRONMENT                                = "dev"
    PLATFORM_IDENTITY_ACCOUNT_STATUS_REGION             = var.aws_region
    PLATFORM_IDENTITY_ACCOUNT_STATUS_TABLE              = var.account_status_table_name
    PLATFORM_IDENTITY_HANDOFF_TABLE                     = var.handoff_table_name
    PLATFORM_IDENTITY_ACCOUNT_STATUS_CLOCK_SKEW_SECONDS = tostring(var.account_status_clock_skew_seconds)
    PLATFORM_IDENTITY_DEVAIAUTH_ENABLED                 = tostring(var.dev_ai_auth.enabled)
    PLATFORM_IDENTITY_DISCONNECT_ENABLED                = tostring(var.disconnect_enabled)
    PLATFORM_IDENTITY_DEVAI_CONSENTCONFIRM_ENABLED      = tostring(var.dev_ai_auth.consent_confirm_enabled)
  }

  # Dev AI app settings, from runbook dev-ai-auth-config.md. Keys whose value is null are dropped, so the app fails closed at startup and the precondition below catches it at plan.
  # Secret settings hold only the Secret ARN created here. The value is fetched on first use and is never in this map.
  devai_env = local.devai_on ? { for k, v in {
    PLATFORM_IDENTITY_STORE                           = "dynamodb"
    PLATFORM_IDENTITY_DEVAIAUTH_ENVIRONMENT           = var.dev_ai_auth.environment
    PLATFORM_IDENTITY_DEVAIAUTH_SIGNUPENABLED         = tostring(var.dev_ai_signup_enabled)
    PLATFORM_IDENTITY_DEVAIAUTH_EMAILLOGIN_ENABLED    = var.dev_ai_email_login_enabled == null ? null : tostring(var.dev_ai_email_login_enabled)
    PLATFORM_IDENTITY_DEVAIAUTH_IDENTITYTABLE         = var.identity_table_name
    PLATFORM_IDENTITY_DEVAIAUTH_ISSUER                = var.dev_ai_auth.issuer
    PLATFORM_IDENTITY_DEVAIAUTH_AUDIENCE              = var.dev_ai_auth.audience
    PLATFORM_IDENTITY_DEVAIAUTH_SIGNINGSECRETID       = one(aws_secretsmanager_secret.devai_signing[*].arn)
    PLATFORM_IDENTITY_DEVAIAUTH_EMAILKEYSECRETID      = one(aws_secretsmanager_secret.devai_email_hmac[*].arn)
    PLATFORM_IDENTITY_DEVAIAUTH_EMAILKEYID            = var.dev_ai_auth.email_key_id
    PLATFORM_IDENTITY_DEVAIAUTH_SAMESITE              = var.dev_ai_auth.same_site
    PLATFORM_IDENTITY_DEVAIAUTH_SENDER                = var.dev_ai_auth.sender
    PLATFORM_IDENTITY_DEVAIAUTH_SESFROMADDRESS        = var.ses_from_address
    PLATFORM_IDENTITY_DEVAIAUTH_VERIFICATIONMAIL      = var.dev_ai_auth.verification_mail
    PLATFORM_IDENTITY_DEVAIAUTH_PENDINGWINDOWSECONDS  = tostring(var.dev_ai_auth.pending_window_seconds)
    PLATFORM_IDENTITY_DEVAIAUTH_CODETTLSECONDS        = tostring(var.dev_ai_auth.code_ttl_seconds)
    PLATFORM_IDENTITY_DEVAIAUTH_MAXATTEMPTS           = tostring(var.dev_ai_auth.max_attempts)
    PLATFORM_IDENTITY_DEVAIAUTH_RESENDCOOLDOWNSECONDS = tostring(var.dev_ai_auth.resend_cooldown_seconds)
    PLATFORM_IDENTITY_DEVAIAUTH_ATTEMPTLOCKOUTSECONDS = tostring(var.dev_ai_auth.attempt_lockout_seconds)
    PLATFORM_IDENTITY_DEVAIAUTH_TOKENCLOCKSKEWSECONDS = tostring(var.dev_ai_auth.token_clock_skew_seconds)
  } : k => v if v != null } : {}

  # Indexed origin list: the app reads ALLOWEDORIGINS_0, _1, ...
  origins_env = local.devai_on ? { for i, o in var.dev_ai_auth.allowed_origins : "PLATFORM_IDENTITY_DEVAIAUTH_ALLOWEDORIGINS_${i}" => o } : {}

  # Consent routes (G4/G2). Client values are Owner decisions; nothing is defaulted here.
  consent_env = local.devai_on && var.dev_ai_auth.consent_confirm_enabled ? merge(
    { for k, v in { PLATFORM_IDENTITY_DEVAI_FEORIGIN = var.dev_ai_auth.fe_origin } : k => v if v != null },
    { for i, c in var.dev_ai_auth.consent_clients : "PLATFORM_IDENTITY_DEVAI_CONSENTCLIENTS_${i}_CLIENTID" => c.client_id },
    { for i, c in var.dev_ai_auth.consent_clients : "PLATFORM_IDENTITY_DEVAI_CONSENTCLIENTS_${i}_NAME" => c.name },
    { for i, c in var.dev_ai_auth.consent_clients : "PLATFORM_IDENTITY_DEVAI_CONSENTCLIENTS_${i}_SCOPESCAP" => c.scopes_cap },
  ) : {}

  # Google login (RPL-557). With Dev AI off nothing is added. With Dev AI on, ENABLED is always set; the other three keys only when enabled.
  google_env = local.devai_on ? merge(
    { PLATFORM_IDENTITY_DEVAIAUTH_GOOGLE_ENABLED = tostring(var.dev_ai_google.enabled) },
    var.dev_ai_google.enabled ? {
      PLATFORM_IDENTITY_DEVAIAUTH_GOOGLE_CLIENTID       = var.dev_ai_google.client_id
      PLATFORM_IDENTITY_DEVAIAUTH_GOOGLE_CLIENTSECRETID = one(aws_secretsmanager_secret.devai_google_client[*].arn)
      PLATFORM_IDENTITY_DEVAIAUTH_GOOGLE_REDIRECTURI    = var.dev_ai_google.redirect_uri
    } : {}
  ) : {}

  # Terms, disconnect audience and password reset (RPL-557, RPL-631). Every key is absent until its input is set, so the defaults change no environment.
  signup_settings_env = local.devai_on ? merge(
    # RPL-673: sent only when true. Absent means the app default (off); a blank value would fail startup.
    var.dev_ai_email_signup_enabled == true ? { PLATFORM_IDENTITY_DEVAIAUTH_EMAILSIGNUP_ENABLED = "true" } : {},
    local.terms_set ? {
      PLATFORM_IDENTITY_DEVAIAUTH_TERMS                = var.dev_ai_terms
      PLATFORM_IDENTITY_DEVAIAUTH_PRIVACYNOTICEVERSION = var.dev_ai_privacy_notice_version
    } : {},
    var.dev_ai_disconnect_audience != null ? { PLATFORM_IDENTITY_DEVAIAUTH_DISCONNECTAUDIENCE = var.dev_ai_disconnect_audience } : {},
    var.dev_ai_password_reset.enabled ? {
      PLATFORM_IDENTITY_DEVAIAUTH_PASSWORDRESET_ENABLED        = "true"
      PLATFORM_IDENTITY_DEVAIAUTH_PASSWORDRESET_DAILYMAILLIMIT = tostring(var.dev_ai_password_reset.daily_mail_limit)
    } : {},
  ) : {}

  # Document hub account check (RPL-633). The key is absent while off (the app default is off), so the default changes no environment.
  document_hub_check_env = var.document_hub_account_check_enabled ? { PLATFORM_IDENTITY_DOCUMENTHUBACCOUNTCHECK_ENABLED = "true" } : {}

  environment = merge(var.extra_environment, local.base_environment, local.devai_env, local.origins_env, local.consent_env, local.google_env, local.signup_settings_env, local.document_hub_check_env)

  secret_arns = concat(
    aws_secretsmanager_secret.devai_signing[*].arn,
    aws_secretsmanager_secret.devai_email_hmac[*].arn,
    aws_secretsmanager_secret.upstash[*].arn,
    aws_secretsmanager_secret.devai_google_client[*].arn,
  )
}

# ---- Secrets: shells only. Values are injected by the Owner out-of-band; never in Terraform state or code.
resource "aws_secretsmanager_secret" "devai_signing" {
  count                   = local.on
  name                    = "ranikun/dev/identity/devai-signing-key"
  description             = "Dev AI JWT signing key, separate from every other signing key. Value set out-of-band by the Owner."
  recovery_window_in_days = 7
}

# Email index HMAC key. Separate from the signing key (the app refuses equal secret IDs and equal values). Name is a Writer proposal; the Owner may rename it before apply.
resource "aws_secretsmanager_secret" "devai_email_hmac" {
  count                   = local.on
  name                    = "ranikun/dev/identity/devai-email-hmac-key"
  description             = "Dev AI email index HMAC key, separate from the signing key. Value set out-of-band by the Owner."
  recovery_window_in_days = 7
}

resource "aws_secretsmanager_secret" "upstash" {
  count                   = var.identity_lambda_enabled && var.create_upstash_secret ? 1 : 0
  name                    = "ranikun/dev/identity/upstash"
  description             = "Upstash connection secret. Value set out-of-band by the Owner."
  recovery_window_in_days = 7
}

# Google OAuth client secret (RPL-557). Shell only, no secret version. Created only when dev_ai_google.create_secret is true.
resource "aws_secretsmanager_secret" "devai_google_client" {
  count                   = var.identity_lambda_enabled && var.dev_ai_google.create_secret ? 1 : 0
  name                    = "ranikun/dev/identity/devai-google-oauth-client"
  description             = "Dev AI Google OAuth client secret. Value set out-of-band by the Owner. Format: the app accepts SecretBinary (raw bytes) or a Base64-encoded SecretString only; decoded value must be at least 32 bytes. A plain-text SecretString fails at startup (fail-closed)."
  recovery_window_in_days = 7
}

resource "aws_cloudwatch_log_group" "identity" {
  count             = local.on
  name              = local.log_group
  retention_in_days = var.log_retention_days
}

# ---- New identity table (optional). PITR and deletion protection on; on-demand billing, no always-on capacity.
resource "aws_dynamodb_table" "identity" {
  # Independent of identity_lambda_enabled: switching the Lambda off must never plan a destroy of this table.
  count                       = var.create_identity_table ? 1 : 0
  name                        = var.identity_table_name
  billing_mode                = "PAY_PER_REQUEST"
  hash_key                    = "pk"
  range_key                   = "sk"
  deletion_protection_enabled = true

  attribute {
    name = "pk"
    type = "S"
  }
  attribute {
    name = "sk"
    type = "S"
  }
  ttl {
    attribute_name = "ttl"
    enabled        = true
  }
  point_in_time_recovery {
    enabled = true
  }
  server_side_encryption {
    enabled = true
  }
  lifecycle {
    prevent_destroy = true
    precondition {
      condition     = var.identity_table_name != null
      error_message = "identity_table_name is required when create_identity_table is true (no default; Owner value)."
    }
  }
}

# ---- Execution role
data "aws_iam_policy_document" "assume" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["lambda.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "identity" {
  count                = local.on
  name                 = "${local.name}-exec"
  assume_role_policy   = data.aws_iam_policy_document.assume.json
  permissions_boundary = var.permissions_boundary_arn
}

# One inline policy per concern. No Query, Scan, Delete, wildcard resource, kms:Sign or IAM action anywhere.
data "aws_iam_policy_document" "logs" {
  statement {
    sid       = "LogsOwnGroupOnly"
    actions   = ["logs:CreateLogStream", "logs:PutLogEvents"]
    resources = ["${local.log_arn}:*"]
  }
}

# Transactions (refresh rotation, registration, status writes) call ConditionCheckItem on this table, so it is not optional.
# No dynamodb:TransactWriteItems IAM action exists. TransactWriteItems is authorized per item by ConditionCheckItem, PutItem, UpdateItem and DeleteItem
# (AWS Service Authorization Reference, DynamoDB API-to-action table, checked 2026-12-17). Only the item actions are granted here.
data "aws_iam_policy_document" "account_status" {
  statement {
    sid       = "AccountStatusTableItemAccess"
    actions   = ["dynamodb:GetItem", "dynamodb:PutItem", "dynamodb:UpdateItem", "dynamodb:ConditionCheckItem"]
    resources = [local.table_arn.account_status]
  }
}

data "aws_iam_policy_document" "handoff" {
  statement {
    sid       = "HandoffTableWriteOnly"
    actions   = ["dynamodb:PutItem"]
    resources = [local.table_arn.handoff]
  }
}

# Attached by identity_lambda_enabled and a known table name, whether this root created the table or not.
data "aws_iam_policy_document" "identity_table" {
  statement {
    sid       = "IdentityTableItemAccess"
    actions   = ["dynamodb:GetItem", "dynamodb:PutItem", "dynamodb:UpdateItem", "dynamodb:ConditionCheckItem"]
    resources = [coalesce(local.table_arn.identity, "arn:aws:dynamodb:${var.aws_region}:${var.aws_account_id}:table/unset")]
  }
}

data "aws_iam_policy_document" "secrets" {
  statement {
    sid       = "ReadIdentitySecretsOnly"
    actions   = ["secretsmanager:GetSecretValue"]
    resources = length(local.secret_arns) > 0 ? local.secret_arns : ["arn:aws:secretsmanager:${var.aws_region}:${var.aws_account_id}:secret:ranikun/dev/identity/none"]
  }
}

data "aws_iam_policy_document" "ses" {
  statement {
    sid     = "SendFromApprovedAddressOnly"
    actions = ["ses:SendEmail"]
    # SES also authorizes the default configuration set attached to the identity (RPL-550). Both ARNs exact, no wildcard.
    resources = [
      coalesce(var.ses_identity_arn, "arn:aws:ses:${var.aws_region}:${var.aws_account_id}:identity/unset"),
      coalesce(var.ses_configuration_set_arn, "arn:aws:ses:${var.aws_region}:${var.aws_account_id}:configuration-set/unset"),
    ]
    condition {
      test     = "StringEquals"
      variable = "ses:FromAddress"
      values   = [coalesce(var.ses_from_address, "unset@invalid")]
    }
  }
}

resource "aws_iam_role_policy" "logs" {
  count  = local.on
  name   = "logs"
  role   = one(aws_iam_role.identity[*].id)
  policy = data.aws_iam_policy_document.logs.json
}

resource "aws_iam_role_policy" "account_status" {
  count  = local.on
  name   = "dynamodb-account-status"
  role   = one(aws_iam_role.identity[*].id)
  policy = data.aws_iam_policy_document.account_status.json
}

resource "aws_iam_role_policy" "handoff" {
  count  = local.on
  name   = "dynamodb-handoff"
  role   = one(aws_iam_role.identity[*].id)
  policy = data.aws_iam_policy_document.handoff.json
}

resource "aws_iam_role_policy" "identity_table" {
  count  = local.devai_on && var.identity_table_name != null ? 1 : 0
  name   = "dynamodb-identity"
  role   = one(aws_iam_role.identity[*].id)
  policy = data.aws_iam_policy_document.identity_table.json
}

resource "aws_iam_role_policy" "secrets" {
  count  = local.on
  name   = "secrets-read"
  role   = one(aws_iam_role.identity[*].id)
  policy = data.aws_iam_policy_document.secrets.json
}

resource "aws_iam_role_policy" "ses" {
  count  = var.identity_lambda_enabled && var.ses_identity_arn != null ? 1 : 0
  name   = "ses-send"
  role   = one(aws_iam_role.identity[*].id)
  policy = data.aws_iam_policy_document.ses.json
}

# ---- Function. SnapStart applies to published versions only, so API traffic goes through the alias.
resource "aws_lambda_function" "identity" {
  count                          = local.on
  function_name                  = local.name
  role                           = one(aws_iam_role.identity[*].arn)
  runtime                        = "java21"
  handler                        = "com.ranikunlabs.platform.core.lambda.StreamLambdaHandler::handleRequest"
  architectures                  = ["x86_64"]
  memory_size                    = var.lambda_memory_mb
  timeout                        = var.lambda_timeout_seconds
  reserved_concurrent_executions = var.lambda_reserved_concurrency
  publish                        = true

  filename         = var.lambda_filename
  s3_bucket        = var.lambda_s3_bucket
  s3_key           = var.lambda_s3_key
  source_code_hash = var.lambda_source_code_hash

  snap_start {
    apply_on = "PublishedVersions"
  }

  environment {
    variables = local.environment
  }

  # No vpc_config: Non-VPC by design (no NAT, no ENI cold start).

  lifecycle {
    precondition {
      condition     = (var.lambda_filename != null) != (var.lambda_s3_bucket != null && var.lambda_s3_key != null)
      error_message = "Set exactly one artifact source: lambda_filename, or lambda_s3_bucket with lambda_s3_key."
    }
    precondition {
      condition     = var.lambda_source_code_hash != null
      error_message = "lambda_source_code_hash is required so a new artifact publishes a new version."
    }
    precondition {
      condition     = var.account_status_clock_skew_seconds != null
      error_message = "account_status_clock_skew_seconds is an Owner decision with no default here; set it (10 to 30). App versions without a default fail at startup when it is unset."
    }
    precondition {
      condition     = var.api_id != null
      error_message = "api_id (the existing DEV HTTP API) is required when enabled."
    }
    precondition {
      condition     = var.ses_identity_arn == null || var.ses_from_address != null
      error_message = "ses_from_address is required when ses_identity_arn is set."
    }
    # Dev AI: every Owner value must be present before the feature can be switched on. Nothing defaults.
    precondition {
      condition = !var.dev_ai_auth.enabled || (
        var.dev_ai_auth.environment != null &&
        var.dev_ai_auth.issuer != null &&
        var.dev_ai_auth.audience != null &&
        var.dev_ai_auth.email_key_id != null &&
        var.dev_ai_auth.sender != null &&
        var.dev_ai_auth.pending_window_seconds != null &&
        var.dev_ai_auth.code_ttl_seconds != null &&
        var.dev_ai_auth.max_attempts != null &&
        var.dev_ai_auth.resend_cooldown_seconds != null &&
        length(var.dev_ai_auth.allowed_origins) > 0 &&
        var.identity_table_name != null
      )
      error_message = "dev_ai_auth.enabled needs the Owner values: environment, issuer, audience, email_key_id, sender, the four time/count values, allowed_origins and identity_table_name."
    }
    # RPL-673: email signup needs Dev AI on and email login on. Null means not stated, so it is refused too.
    precondition {
      condition     = var.dev_ai_email_signup_enabled == null ? !var.dev_ai_auth.enabled : true
      error_message = "dev_ai_email_signup_enabled is required while dev_ai_auth.enabled (RPL-673). Set it to true or false explicitly."
    }
    precondition {
      condition     = var.dev_ai_email_signup_enabled != true || (var.dev_ai_auth.enabled && var.dev_ai_email_login_enabled == true)
      error_message = "dev_ai_email_signup_enabled = true needs dev_ai_auth.enabled = true and dev_ai_email_login_enabled = true (RPL-673)."
    }
    # RPL-673: email login must be stated, never left to the app default. A missing key could close login at apply.
    precondition {
      condition     = !var.dev_ai_auth.enabled || var.dev_ai_email_login_enabled != null
      error_message = "dev_ai_email_login_enabled is required while dev_ai_auth.enabled (RPL-673). Set it to true explicitly; a missing value would drop PLATFORM_IDENTITY_DEVAIAUTH_EMAILLOGIN_ENABLED."
    }
    precondition {
      condition     = !var.dev_ai_auth.enabled || var.dev_ai_auth.sender != "ses" || (var.ses_identity_arn != null && var.ses_from_address != null)
      error_message = "dev_ai_auth.sender = ses needs ses_identity_arn and ses_from_address (one value, used by both the SES IAM condition and the app)."
    }
    precondition {
      condition     = !var.dev_ai_auth.consent_confirm_enabled || (var.dev_ai_auth.fe_origin != null && length(var.dev_ai_auth.consent_clients) > 0)
      error_message = "consent_confirm_enabled needs fe_origin and at least one consent client. An empty client table makes every consent request 400."
    }
    precondition {
      condition     = !var.disconnect_enabled || var.dev_ai_auth.enabled
      error_message = "disconnect_enabled needs dev_ai_auth.enabled = true (the disconnect route uses the Dev AI JWT checks)."
    }
    precondition {
      condition     = !var.dev_ai_google.enabled || var.dev_ai_auth.enabled
      error_message = "dev_ai_google.enabled needs dev_ai_auth.enabled = true (the Google login runs inside the Dev AI auth app)."
    }
    # The app refuses to start with Google on and no FE origin. The origin key is set only with consent_confirm_enabled (consent_env above).
    precondition {
      condition     = !var.dev_ai_google.enabled || (var.dev_ai_auth.consent_confirm_enabled && var.dev_ai_auth.fe_origin != null)
      error_message = "dev_ai_google.enabled needs dev_ai_auth.consent_confirm_enabled = true and dev_ai_auth.fe_origin set (the app fails at startup without the FE origin)."
    }
    # The app starts without terms but answers every signup with 503, so an open signup without terms is refused here.
    precondition {
      condition     = !(var.dev_ai_auth.enabled && var.dev_ai_signup_enabled) || local.terms_set
      error_message = "dev_ai_signup_enabled = true needs dev_ai_terms and dev_ai_privacy_notice_version (without them the app answers every signup with 503)."
    }
    precondition {
      condition     = !var.dev_ai_google.enabled || local.terms_set
      error_message = "dev_ai_google.enabled needs dev_ai_terms and dev_ai_privacy_notice_version (the app fails at startup without them)."
    }
    precondition {
      condition     = !var.dev_ai_google.enabled || var.dev_ai_disconnect_audience != null
      error_message = "dev_ai_google.enabled needs dev_ai_disconnect_audience = devai-identity-disconnect (the app fails at startup without it)."
    }
    precondition {
      condition     = var.dev_ai_disconnect_audience == null || !(var.dev_ai_google.enabled || var.disconnect_enabled) || var.dev_ai_auth.audience != var.dev_ai_disconnect_audience
      error_message = "dev_ai_auth.audience must differ from dev_ai_disconnect_audience (the app fails at startup when they are equal)."
    }
    precondition {
      condition     = !var.dev_ai_password_reset.enabled || var.dev_ai_auth.enabled
      error_message = "dev_ai_password_reset.enabled needs dev_ai_auth.enabled = true (the reset runs inside the Dev AI auth app)."
    }
    precondition {
      condition     = !var.document_hub_account_check_enabled || var.dev_ai_auth.enabled
      error_message = "document_hub_account_check_enabled needs dev_ai_auth.enabled = true (the check uses the Dev AI token verification)."
    }

    # Code belongs to the release tool (docs/dev-lambda-release.md 12.8), not to this root. Without this, the next plan
    # after a release would point the function back at the artifact in the variables (old code, old version).
    # Environment, role, memory, timeout and reserved concurrency stay managed here.
    ignore_changes = [filename, s3_bucket, s3_key, source_code_hash]
  }

  depends_on = [
    aws_cloudwatch_log_group.identity,
    aws_iam_role_policy.logs,
    aws_iam_role_policy.account_status,
    aws_iam_role_policy.handoff,
    aws_iam_role_policy.secrets,
  ]
}

resource "aws_lambda_alias" "live" {
  count            = local.on
  name             = local.alias_name
  function_name    = one(aws_lambda_function.identity[*].function_name)
  function_version = one(aws_lambda_function.identity[*].version)

  # apply publishes new versions but does not move live (docs/dev-lambda-release.md 12.8 item 3). The release tool and the
  # operator move live, one published version at a time.
  lifecycle {
    ignore_changes = [function_version]
  }
}

# Document hub account check (RPL-633). Only the document hub role invokes it, by its own policy. No API route and no resource
# permission point here. The app picks the check by this alias name, so the version must be a build that knows it.
# Nothing moves this alias after it is created: neither apply nor the release tool moves it. Each time live is moved, an operator
# decides whether this alias moves too (docs/dev-lambda-release.md 12.7). Do not create it by hand (it would conflict with this
# resource). Its first function_version is the version published by the apply that creates it (12.8 item 4).
resource "aws_lambda_alias" "document_hub" {
  count            = var.identity_lambda_enabled && var.document_hub_account_check_enabled ? 1 : 0
  name             = "document-hub"
  function_name    = one(aws_lambda_function.identity[*].function_name)
  function_version = one(aws_lambda_function.identity[*].version)

  # Terraform does not move this alias after creation (docs/dev-lambda-release.md 12.7, 12.8). Live moves do not move it either.
  lifecycle {
    ignore_changes = [function_version]
  }
}

# ---- API Gateway: new integration and routes on the existing HTTP API. Payload 1.0 matches the AwsProxyRequest handler.
resource "aws_apigatewayv2_integration" "identity" {
  count                  = local.on
  api_id                 = var.api_id
  integration_type       = "AWS_PROXY"
  integration_method     = "POST"
  integration_uri        = one(aws_lambda_alias.live[*].invoke_arn)
  payload_format_version = "1.0"
  timeout_milliseconds   = 30000
}

resource "aws_apigatewayv2_route" "identity" {
  for_each  = var.identity_lambda_enabled ? local.route_keys : toset([])
  api_id    = var.api_id
  route_key = each.value
  target    = "integrations/${one(aws_apigatewayv2_integration.identity[*].id)}"
}

resource "aws_lambda_permission" "api" {
  count         = local.on
  statement_id  = "AllowDevHttpApiInvokeAlias"
  action        = "lambda:InvokeFunction"
  function_name = one(aws_lambda_function.identity[*].function_name)
  qualifier     = one(aws_lambda_alias.live[*].name)
  principal     = "apigateway.amazonaws.com"
  source_arn    = "arn:aws:execute-api:${var.aws_region}:${var.aws_account_id}:${var.api_id}/*/*/api/v1/auth/dev-ai/*"
}
