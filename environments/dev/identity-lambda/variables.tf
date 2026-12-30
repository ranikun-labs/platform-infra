variable "aws_region" { type = string }

variable "aws_account_id" {
  type = string
  validation {
    condition     = can(regex("^[0-9]{12}$", var.aws_account_id))
    error_message = "aws_account_id must be a 12-digit DEV account ID."
  }
}

variable "identity_lambda_enabled" {
  description = "Create the Identity Lambda, role, policies, log group, secrets and API integration. Off by default: with false this root plans nothing."
  type        = bool
  default     = false
}

# ---- Existing tables (reused, not created here). Names come from the RPL-446 investigation; confirm against the live DEV account before plan.
variable "account_status_table_name" {
  description = "Existing DynamoDB account status table (reused). Lambda gets GetItem, PutItem, UpdateItem and ConditionCheckItem (transactions are authorized per item)."
  type        = string
  default     = "dev-platform-account-status"
}

variable "handoff_table_name" {
  description = "Existing DynamoDB identity handoff table (reused). Lambda gets PutItem only."
  type        = string
  default     = "dev-platform-identity-handoff"
}

# ---- Identity table (credential, login ID and refresh token store). Used whether this root creates it or it is reused.
variable "identity_table_name" {
  description = "Name of the Dev AI identity table. No default: the real name is an Owner-confirmed value. Required when identity_lambda_enabled and dev_ai_auth.enabled. When reused, the Lambda gets GetItem, PutItem, UpdateItem and ConditionCheckItem on it when dev_ai_auth.enabled, even if create_identity_table is false."
  type        = string
  default     = null
  validation {
    condition     = var.identity_table_name == null || can(regex("^[A-Za-z0-9_.-]{3,255}$", var.identity_table_name))
    error_message = "identity_table_name must be a table name (3-255 chars, letters, digits, _ . -)."
  }
}

# ---- New identity table (optional). Off until the contract that needs it is in force.
variable "create_identity_table" {
  description = "Create the table named by identity_table_name (pk/sk, ttl, PITR, deletion protection). Item-level grants do not depend on this flag."
  type        = bool
  default     = false
}

# ---- Lambda
variable "lambda_filename" {
  description = "Local path of the :app:lambdaZip artifact. Set exactly one of lambda_filename or lambda_s3_bucket+lambda_s3_key when enabled."
  type        = string
  default     = null
}

variable "lambda_s3_bucket" {
  type    = string
  default = null
}

variable "lambda_s3_key" {
  type    = string
  default = null
}

variable "lambda_source_code_hash" {
  description = "Base64 SHA-256 of the zip. Required, so a new artifact creates a new published version."
  type        = string
  default     = null
}

variable "lambda_memory_mb" {
  type    = number
  default = 1024
}

variable "lambda_timeout_seconds" {
  type    = number
  default = 30
}

variable "lambda_reserved_concurrency" {
  description = "Abuse and cost cap. Null leaves it unreserved (the account unreserved pool must stay >= 10). DEV initial candidate: 10 (Owner decision, set in tfvars, not here). Adjust after measured response time, throughput, cost and fault isolation."
  type        = number
  default     = null
  validation {
    condition     = var.lambda_reserved_concurrency == null ? true : (var.lambda_reserved_concurrency >= 1 && var.lambda_reserved_concurrency <= 50)
    error_message = "lambda_reserved_concurrency must be null or between 1 and 50 (0 would throttle every request)."
  }
}

variable "account_status_clock_skew_seconds" {
  description = "PLATFORM_IDENTITY_ACCOUNT_STATUS_CLOCK_SKEW_SECONDS. Clock skew allowance in seconds, also the margin added to token revocation times. 10 to 30 seconds. Required when enabled (Owner decision): older app versions have no default and fail at startup if unset, so this root never relies on the app default."
  type        = number
  default     = null
  # Same range as the app (IdentityAccountStatusProperties MIN/MAX_CLOCK_SKEW_SECONDS, contract O-2, RPL-559). Below 10 every app version refuses to
  # start; above 30 the versions with the upper bound do too. Change both together, or the plan passes and the app stops at startup.
  validation {
    condition     = var.account_status_clock_skew_seconds == null ? true : (var.account_status_clock_skew_seconds >= 10 && var.account_status_clock_skew_seconds <= 30)
    error_message = "account_status_clock_skew_seconds must be between 10 and 30 seconds. The app fails at startup outside this range."
  }
}

# ---- Dev AI authentication settings (Owner values). Everything is off by default and no value is guessed.
# Secret values never appear here: the signing and email HMAC keys are Secrets Manager shells created by this root, and the app receives only their ARNs.
variable "dev_ai_auth" {
  description = <<-EOT
    Dev AI auth app settings (PLATFORM_IDENTITY_DEVAIAUTH_*, DEVAI_*). enabled=false (default) sets only the off switches.
    Required when enabled: environment, issuer, audience, email_key_id, allowed_origins, sender, identity_table_name, and the four time/count values.
    Owner decisions with no default: issuer and audience strings, FE origins, clientIds, scopes, timing values.
    The DEV mailbox sender (sender=dev) is DEV only. environment accepts only "dev" in this root.
  EOT
  type = object({
    enabled                  = optional(bool, false)
    environment              = optional(string)
    issuer                   = optional(string)
    audience                 = optional(string)
    email_key_id             = optional(string)
    allowed_origins          = optional(list(string), [])
    same_site                = optional(string)
    sender                   = optional(string)
    verification_mail        = optional(string)
    pending_window_seconds   = optional(number)
    code_ttl_seconds         = optional(number)
    max_attempts             = optional(number)
    resend_cooldown_seconds  = optional(number)
    attempt_lockout_seconds  = optional(number)
    token_clock_skew_seconds = optional(number)
    consent_confirm_enabled  = optional(bool, false)
    fe_origin                = optional(string)
    consent_clients = optional(list(object({
      client_id  = string
      name       = string
      scopes_cap = string
    })), [])
  })
  default = {}

  validation {
    condition     = var.dev_ai_auth.environment == null || var.dev_ai_auth.environment == "dev"
    error_message = "dev_ai_auth.environment must be \"dev\" in this root. local, test, prod and every other value are refused."
  }
  validation {
    condition     = var.dev_ai_auth.sender == null ? true : contains(["dev", "ses"], var.dev_ai_auth.sender)
    error_message = "dev_ai_auth.sender must be dev or ses."
  }
  validation {
    # null = no key sent, so the app default (text) applies. Any other value must be one of the three formats the app knows.
    condition     = var.dev_ai_auth.verification_mail == null ? true : contains(["text", "html", "html-image"], var.dev_ai_auth.verification_mail)
    error_message = "dev_ai_auth.verification_mail must be null, text, html or html-image."
  }
  validation {
    condition     = var.dev_ai_auth.same_site == null ? true : contains(["Lax", "Strict", "None"], var.dev_ai_auth.same_site)
    error_message = "dev_ai_auth.same_site must be Lax, Strict or None. The app default is Lax."
  }
  validation {
    condition     = var.dev_ai_auth.email_key_id == null || can(regex("^[A-Za-z0-9_-]{1,32}$", var.dev_ai_auth.email_key_id))
    error_message = "dev_ai_auth.email_key_id must match [A-Za-z0-9_-]{1,32}."
  }
  validation {
    condition     = alltrue([for o in var.dev_ai_auth.allowed_origins : can(regex("^https://[A-Za-z0-9.-]+(:[0-9]+)?$", o))])
    error_message = "dev_ai_auth.allowed_origins must be exact https origins, no path, no wildcard."
  }
  validation {
    condition     = var.dev_ai_auth.fe_origin == null || can(regex("^https://[A-Za-z0-9.-]+(:[0-9]+)?$", var.dev_ai_auth.fe_origin))
    error_message = "dev_ai_auth.fe_origin must be one exact https origin, no path, no wildcard."
  }
  validation {
    condition = (
      (var.dev_ai_auth.pending_window_seconds == null ? true : var.dev_ai_auth.pending_window_seconds >= 1) &&
      (var.dev_ai_auth.code_ttl_seconds == null ? true : var.dev_ai_auth.code_ttl_seconds >= 1) &&
      (var.dev_ai_auth.max_attempts == null ? true : var.dev_ai_auth.max_attempts >= 1) &&
      (var.dev_ai_auth.resend_cooldown_seconds == null ? true : var.dev_ai_auth.resend_cooldown_seconds >= 1) &&
      (var.dev_ai_auth.attempt_lockout_seconds == null ? true : var.dev_ai_auth.attempt_lockout_seconds >= 1)
    )
    error_message = "Time and count values must be >= 1. 0 would remove the resend cooldown and open a bypass of the attempt cap."
  }
  validation {
    condition     = var.dev_ai_auth.token_clock_skew_seconds == null ? true : (var.dev_ai_auth.token_clock_skew_seconds >= 0 && var.dev_ai_auth.token_clock_skew_seconds <= 30)
    error_message = "dev_ai_auth.token_clock_skew_seconds must be between 0 and 30 (Owner decision, hard cap 30)."
  }
  validation {
    condition     = alltrue([for c in var.dev_ai_auth.consent_clients : length(c.client_id) > 0 && length(c.name) > 0 && length(c.scopes_cap) > 0])
    error_message = "Every consent client needs a non-empty client_id, name and scopes_cap. Real values are Owner decisions."
  }
  validation {
    condition     = !var.dev_ai_auth.consent_confirm_enabled || var.dev_ai_auth.enabled
    error_message = "consent_confirm_enabled needs dev_ai_auth.enabled = true."
  }
}

# The app treats a missing value as true (signup open), so this root always sends the key while Dev AI is on.
variable "dev_ai_signup_enabled" {
  description = "PLATFORM_IDENTITY_DEVAIAUTH_SIGNUPENABLED (RPL-450). false (default) closes new Dev AI accounts: signup, the signup email code request, and Google sign-in that would create an account. Login, refresh and logout of existing accounts keep working. Once the launch conditions are met and the Owner approves, set true and keep true in every later plan: signup stays open. Going back to false is an emergency measure (runbook dev-identity-lambda-e2e.md section 10)."
  type        = bool
  default     = false
  nullable    = false # null must mean closed, not a missing key
}

# Email login switch (RPL-673): PLATFORM_IDENTITY_DEVAIAUTH_EMAILLOGIN_ENABLED. The live DEV value is "true", set outside this root until now.
# No default on purpose: a missing value drops the key from the environment, and the next apply could close email login silently.
# Required while dev_ai_auth.enabled (precondition in main.tf). Set it explicitly in the DEV inputs.
variable "dev_ai_email_login_enabled" {
  description = "PLATFORM_IDENTITY_DEVAIAUTH_EMAILLOGIN_ENABLED (RPL-673). true keeps email login open (the live DEV value). Required while dev_ai_auth.enabled: no default, so a missing input fails at plan instead of closing login."
  type        = bool
  default     = null
}

# Email signup switch (RPL-673): PLATFORM_IDENTITY_DEVAIAUTH_EMAILSIGNUP_ENABLED. The app default is false (absent = off) and it refuses a blank value.
# So this root sends the key only when true. No default (null): while Dev AI is on, a missing value fails at plan instead of being read as off.
# Requires dev_ai_email_login_enabled = true (the app refuses signup on with login off).
variable "dev_ai_email_signup_enabled" {
  description = "PLATFORM_IDENTITY_DEVAIAUTH_EMAILSIGNUP_ENABLED (RPL-673). true sends the key as true; false sends no key (the app default, closed). Required while dev_ai_auth.enabled. Needs dev_ai_email_login_enabled = true. Changing it is an operations setting change (Owner confirmation); deploy the matching erasure tool first when turning it on."
  type        = bool
  default     = null
}

# Terms and privacy notice versions (RPL-557). The rules copy TermsCatalog.parse in platform-services: a value the app refuses at startup is refused here at plan.
variable "dev_ai_terms" {
  description = <<-EOT
    PLATFORM_IDENTITY_DEVAIAUTH_TERMS. Terms versions, oldest first, joined with ";". Each entry is version|yyyy-MM-dd|reagree or version|yyyy-MM-dd|notice.
    The date is the effective date at 00:00 Korea time. Never remove a past version. Null or blank (default) sends no key.
    Set together with dev_ai_privacy_notice_version. Required for dev_ai_signup_enabled and dev_ai_google.enabled.
    Whether a version is already in effect is not checked here: before the first effective date the app answers signup with 503.
    catalog (RPL-393): the app reads the legal document list instead of versions here. Set it together with dev_ai_privacy_notice_version, both exactly "catalog" (no spaces, same case).
  EOT
  type        = string
  default     = null
  validation {
    # The app switches to the catalog only when both values are exactly "catalog" (no trim, case-sensitive). One alone stops it at startup.
    condition     = (var.dev_ai_terms == "catalog") == (var.dev_ai_privacy_notice_version == "catalog")
    error_message = "dev_ai_terms and dev_ai_privacy_notice_version must both be exactly catalog, or neither (the app compares the exact text: no spaces, same case)."
  }
  validation {
    condition     = (try(trimspace(var.dev_ai_terms), "") == "") == (try(trimspace(var.dev_ai_privacy_notice_version), "") == "")
    error_message = "Set dev_ai_terms and dev_ai_privacy_notice_version together or leave both null (the app refuses to start with only one)."
  }
  validation {
    # formatdate parses the date, so 2026-02-30 is refused as well as a wrong shape. catalog is checked by the first validation and has no version list.
    condition = try(trimspace(var.dev_ai_terms), "") == "" || var.dev_ai_terms == "catalog" ? true : alltrue([
      for e in split(";", var.dev_ai_terms) :
      can(regex("^[A-Za-z0-9._-]{1,32}\\|[0-9]{4}-[0-9]{2}-[0-9]{2}\\|(reagree|notice)$", trim(e, " \t\r\n"))) &&
      can(formatdate("YYYY-MM-DD", "${split("|", e)[1]}T00:00:00Z"))
    ])
    error_message = "Each dev_ai_terms entry must be version|yyyy-MM-dd|reagree or version|yyyy-MM-dd|notice with a real calendar date, joined with ; and no trailing ;. A version is 1-32 chars of letters, digits, . _ -."
  }
  validation {
    # yyyy-MM-dd sorts as text, so "strictly later each time" is the same as "equal to its sorted distinct list".
    condition = try(trimspace(var.dev_ai_terms), "") == "" || var.dev_ai_terms == "catalog" ? true : try(
      length(distinct([for e in split(";", var.dev_ai_terms) : split("|", trim(e, " \t\r\n"))[0]])) == length(split(";", var.dev_ai_terms)) &&
      join(",", sort(distinct([for e in split(";", var.dev_ai_terms) : split("|", e)[1]]))) == join(",", [for e in split(";", var.dev_ai_terms) : split("|", e)[1]]),
      false
    )
    error_message = "dev_ai_terms versions must be unique and each effective date must be later than the one before."
  }
}

variable "dev_ai_privacy_notice_version" {
  description = <<-EOT
    PLATFORM_IDENTITY_DEVAIAUTH_PRIVACYNOTICEVERSION. Version of the privacy notice the signup screen shows. Set together with dev_ai_terms. Null or blank (default) sends no key.
    catalog (RPL-393): the app reads the legal document list for both terms and notice. Set this to exactly "catalog" only together with dev_ai_terms = "catalog".
  EOT
  type        = string
  default     = null
  validation {
    condition     = try(trimspace(var.dev_ai_privacy_notice_version), "") == "" ? true : can(regex("^[A-Za-z0-9._-]{1,32}$", var.dev_ai_privacy_notice_version))
    error_message = "dev_ai_privacy_notice_version must be 1-32 chars of letters, digits, . _ -."
  }
}

variable "dev_ai_disconnect_audience" {
  description = "PLATFORM_IDENTITY_DEVAIAUTH_DISCONNECTAUDIENCE. Audience of the disconnect-only Access. Exactly devai-identity-disconnect, or null (default, sends no key). Required for dev_ai_google.enabled. Independent of disconnect_enabled, which adds the handoff route."
  type        = string
  default     = null
  validation {
    condition     = var.dev_ai_disconnect_audience == null || var.dev_ai_disconnect_audience == "devai-identity-disconnect"
    error_message = "dev_ai_disconnect_audience must be null or exactly devai-identity-disconnect."
  }
}

variable "dev_ai_password_reset" {
  description = <<-EOT
    Password reset (RPL-631), PLATFORM_IDENTITY_DEVAIAUTH_PASSWORDRESET_*. Off by default: no key is sent (the app default is off) and no route is added.
    enabled: sends ENABLED=true and DAILYMAILLIMIT, and adds the password-reset request and confirm routes. Needs dev_ai_auth.enabled.
    daily_mail_limit: total reset mails per day. No default in the app or here (Owner value). A whole number of 1 or more, required when enabled.
  EOT
  type = object({
    enabled          = optional(bool, false)
    daily_mail_limit = optional(number)
  })
  default  = {}
  nullable = false
  validation {
    condition     = !var.dev_ai_password_reset.enabled || var.dev_ai_password_reset.daily_mail_limit != null
    error_message = "dev_ai_password_reset.enabled = true needs daily_mail_limit (the app fails at startup without it)."
  }
  validation {
    # Upper bound = Java Integer, the type the app reads.
    condition = var.dev_ai_password_reset.daily_mail_limit == null ? true : (
      var.dev_ai_password_reset.daily_mail_limit >= 1 && var.dev_ai_password_reset.daily_mail_limit <= 2147483647 &&
      floor(var.dev_ai_password_reset.daily_mail_limit) == var.dev_ai_password_reset.daily_mail_limit
    )
    error_message = "dev_ai_password_reset.daily_mail_limit must be a whole number of 1 or more."
  }
}

variable "disconnect_enabled" {
  description = "PLATFORM_IDENTITY_DISCONNECT_ENABLED. Off by default. Requires dev_ai_auth.enabled (checked in the Lambda precondition)."
  type        = bool
  default     = false
}

variable "document_hub_account_check_enabled" {
  description = "Document hub account check (RPL-633): sends PLATFORM_IDENTITY_DOCUMENTHUBACCOUNTCHECK_ENABLED=true and creates the document-hub alias. Off by default: no key, no alias. Needs dev_ai_auth.enabled and a platform-services build that contains the check."
  type        = bool
  default     = false
}

# Google login (RPL-557). Off by default: with enabled = false the Lambda gets no Google keys (or ENABLED=false when Dev AI is on).
# The client secret VALUE is never in Terraform. create_secret makes only the empty shell; the Owner injects the value out-of-band.
variable "dev_ai_google" {
  description = <<-EOT
    Google login settings (PLATFORM_IDENTITY_DEVAIAUTH_GOOGLE_*). Off by default.
    create_secret: creates the empty Secrets Manager shell ranikun/dev/identity/devai-google-oauth-client (no value).
    enabled: sets ENABLED=true and the CLIENTID, CLIENTSECRETID (shell ARN) and REDIRECTURI keys. Needs create_secret, client_id and dev_ai_auth.enabled.
    enabled also adds the Google signup-confirm and connect-confirm routes, and needs dev_ai_terms and dev_ai_disconnect_audience.
    client_id is not a secret. redirect_uri defaults to the DEV API callback and must be https.
  EOT
  type = object({
    create_secret = optional(bool, false)
    enabled       = optional(bool, false)
    client_id     = optional(string)
    redirect_uri  = optional(string, "https://api.devai.ranikunlabs.com/api/v1/auth/dev-ai/google/callback")
  })
  default = {}

  validation {
    condition     = can(regex("^https://", var.dev_ai_google.redirect_uri))
    error_message = "dev_ai_google.redirect_uri must start with https://."
  }
  validation {
    condition     = !var.dev_ai_google.enabled || var.dev_ai_google.create_secret
    error_message = "dev_ai_google.enabled = true needs create_secret = true (the client secret shell must exist for the app to read)."
  }
  validation {
    condition     = !var.dev_ai_google.enabled || try(length(trimspace(var.dev_ai_google.client_id)), 0) > 0
    error_message = "dev_ai_google.enabled = true needs a non-empty client_id."
  }
}

# ---- Lambda environment: exact allow-list of extra NON-secret keys. Intentionally EMPTY. Dev AI keys go through dev_ai_auth above.
variable "extra_environment" {
  description = "Additional NON-secret environment variables. EXACT allow-list of keys; the list is currently EMPTY because no extra key is needed (the required keys are set by this root). Spring relaxed binding makes pattern-based allow or deny lists bypassable, so a needed key must be added to the exact list in this validation in a reviewed change. Values are fixed into the SnapStart snapshot. Secrets stay in Secrets Manager."
  type        = map(string)
  default     = {}
  validation {
    # Exact key list, no regex. Empty on purpose.
    condition     = alltrue([for k in keys(var.extra_environment) : contains(tolist([]), k)])
    error_message = "extra_environment accepts only keys from the exact allow-list, which is empty. Add a needed key to the list in variables.tf through a reviewed change."
  }
  validation {
    condition     = alltrue([for v in values(var.extra_environment) : !can(regex("(?i)(://[^/@\\s]*@|[?&](token|key|secret|password|sig|signature|access_token)=)", v))])
    error_message = "extra_environment values must not embed credentials (scheme://user:pw@host) or query tokens (?token=, ?key=, ?secret=)."
  }
}

variable "permissions_boundary_arn" {
  description = "Exact dev-boundary policy ARN for the execution role (policy/dev-boundary/<name>). Created by the administrator path, never here (DEC-085). Null attaches none."
  type        = string
  default     = null
  validation {
    condition     = var.permissions_boundary_arn == null ? true : can(regex("^arn:aws:iam::[0-9]{12}:policy/dev-boundary/[A-Za-z0-9+=,.@_-]+$", var.permissions_boundary_arn))
    error_message = "permissions_boundary_arn must be an exact policy/dev-boundary/<name> ARN (no wildcards)."
  }
}

# ---- API Gateway (existing HTTP API reused)
variable "api_id" {
  description = "ID of the DEV HTTP API named \"<name_prefix>-devai-api-domains\" (aws_apigatewayv2_api.devai in environments/dev/platform/devai-api-domains.tf), the API behind the api host. Not the OAuth API (\"<name_prefix>-devai-oauth-domains\"). Required when enabled. A new integration and routes are added; the API itself is not managed here. That API already has \"ANY /api/v1/auth/{proxy+}\" (ECS Gateway proxy) when devai_gateway_origin_host is set; the more specific \"ANY /api/v1/auth/dev-ai/{proxy+}\" added here should win in API Gateway route matching (most specific match). UNKNOWN until measured on DEV: confirm a dev-ai request reaches this Lambda and a plain /api/v1/auth/ request still reaches the Gateway."
  type        = string
  default     = null
}

variable "api_route_keys" {
  description = <<-EOT
    Exact route keys sent to the Lambda. Only the paths listed here reach the Lambda; there is no catch-all.
    Default = the 18 paths of the Dev AI contract as implemented in platform-services (POST+OPTIONS for the 8 POST paths, GET for the 2 Google paths).
    The disconnect/handoff route is NOT in this list; it is added in locals only when disconnect_enabled is true.
    The Google signup-confirm, connect-confirm and password-reset routes are NOT in this list either; dev_ai_google.enabled and dev_ai_password_reset.enabled add them.
    Forbidden: ANY, {proxy+}, $default, wildcards, query strings. Methods allowed: GET, POST, PUT, PATCH, DELETE, OPTIONS.
  EOT
  type        = list(string)
  default = [
    "POST /api/v1/auth/dev-ai/signup",
    "OPTIONS /api/v1/auth/dev-ai/signup",
    "POST /api/v1/auth/dev-ai/email-verification/request",
    "OPTIONS /api/v1/auth/dev-ai/email-verification/request",
    "POST /api/v1/auth/dev-ai/email-verification/confirm",
    "OPTIONS /api/v1/auth/dev-ai/email-verification/confirm",
    "POST /api/v1/auth/dev-ai/session/login",
    "OPTIONS /api/v1/auth/dev-ai/session/login",
    "POST /api/v1/auth/dev-ai/session/refresh",
    "OPTIONS /api/v1/auth/dev-ai/session/refresh",
    "POST /api/v1/auth/dev-ai/session/logout",
    "OPTIONS /api/v1/auth/dev-ai/session/logout",
    "POST /api/v1/auth/dev-ai/consent/token",
    "OPTIONS /api/v1/auth/dev-ai/consent/token",
    "POST /api/v1/auth/dev-ai/consent/confirm",
    "OPTIONS /api/v1/auth/dev-ai/consent/confirm",
    "GET /api/v1/auth/dev-ai/google/start",
    "GET /api/v1/auth/dev-ai/google/callback",
  ]
  validation {
    # Exact method + exact-shape path under the dev-ai prefix. Rejects ANY, {proxy+}, $default, wildcards and query strings.
    condition     = alltrue([for r in var.api_route_keys : can(regex("^(GET|POST|PUT|PATCH|DELETE|OPTIONS) /api/v1/auth/dev-ai/[A-Za-z0-9_-]+(/[A-Za-z0-9_-]+)*$", r))])
    error_message = "Route keys must be 'METHOD /api/v1/auth/dev-ai/<exact path>' with METHOD in GET, POST, PUT, PATCH, DELETE, OPTIONS. ANY, {proxy+}, $default and wildcards are not allowed."
  }
}

variable "frontend_origins" {
  description = "Approved FE origins (https only). Real values are UNKNOWN here. API-level CORS belongs to the shared API owner and the app; this list is exposed as an output for that step and is never a wildcard."
  type        = list(string)
  default     = []
  validation {
    condition     = alltrue([for o in var.frontend_origins : can(regex("^https://[A-Za-z0-9.-]+(:[0-9]+)?$", o))])
    error_message = "Origins must be exact https origins without path or wildcard."
  }
}

# ---- SES (DEV verified identity only)
variable "ses_identity_arn" {
  description = "ARN of the DEV verified SES identity (existing notify domain/address). Null grants no SES permission. The app's SES sender (sender=ses) calls SendEmail only."
  type        = string
  default     = null
  validation {
    condition     = var.ses_identity_arn == null ? true : can(regex("^arn:aws:ses:[a-z0-9-]+:[0-9]{12}:identity/[^*]+$", var.ses_identity_arn))
    error_message = "ses_identity_arn must be one exact SES identity ARN."
  }
}

variable "ses_configuration_set_arn" {
  description = "ARN of the SES configuration set attached to the DEV notify identity as its default (RPL-550). SES checks ses:SendEmail on this ARN as well as the identity ARN, so it must be granted. Required with ses_identity_arn (same all-or-none rule as the beta operator role). Null grants no SES permission."
  type        = string
  default     = null
  validation {
    condition     = var.ses_configuration_set_arn == null ? true : can(regex("^arn:aws:ses:[a-z0-9-]+:[0-9]{12}:configuration-set/[^*/ ]+$", var.ses_configuration_set_arn))
    error_message = "ses_configuration_set_arn must be null or one exact SES configuration-set ARN, without wildcards."
  }
  validation {
    condition     = (var.ses_identity_arn == null) == (var.ses_configuration_set_arn == null)
    error_message = "Set ses_identity_arn and ses_configuration_set_arn together or leave both null."
  }
  validation {
    condition = var.ses_configuration_set_arn == null || var.ses_identity_arn == null || (
      try(split(":", var.ses_identity_arn)[3], "") == try(split(":", var.ses_configuration_set_arn)[3], "") &&
      try(split(":", var.ses_identity_arn)[4], "") == try(split(":", var.ses_configuration_set_arn)[4], "") &&
      try(split(":", var.ses_identity_arn)[4], "") == var.aws_account_id &&
      try(split(":", var.ses_identity_arn)[3], "") == var.aws_region
    )
    error_message = "The SES identity and configuration set ARNs must share one account and region, equal to aws_account_id and aws_region."
  }
}

variable "ses_from_address" {
  description = "The single SES From address. Used by both the ses:FromAddress IAM condition and the app setting PLATFORM_IDENTITY_DEVAIAUTH_SESFROMADDRESS. Required when ses_identity_arn is set or dev_ai_auth.sender is ses."
  type        = string
  default     = null
}

# ---- Secrets (definitions only; values are set out-of-band)
variable "create_upstash_secret" {
  description = "Create the Upstash secret shell. Default false (RPL-446 follow-up): the Dev AI auth code (platform-services branch feat/RPL-446-devai-auth-api, a7ca0e6) has no Upstash reference in any .java, yml or properties file (case-insensitive search); only two docs mention it (Valkey replacement runbook, RPL-536 POC result). Turn on only if a later contract needs it."
  type        = bool
  default     = false
}

variable "log_retention_days" {
  type    = number
  default = 30
}

variable "tags" {
  type = map(string)
  default = {
    Environment = "dev"
    ManagedBy   = "terraform"
    Service     = "identity-lambda"
  }
}
