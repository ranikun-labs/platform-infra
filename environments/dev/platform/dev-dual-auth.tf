# DEV-only dual-auth wiring. Every map below is empty unless var.dev_dual_auth.enabled, so the default plan is unchanged.
# Values follow the integration E2E (platform-infra 9248971, run 45533488756). Guards live in platform-services f9adfd3.
# Pinned constants: the Gateway guard requires issuer/audience/purpose/skew/lifetime exactly as below, and its
# maximum token lifetime (300) must equal the Core access-token TTL.
locals {
  dual_auth_on = var.dev_dual_auth.enabled

  # DEV_AI_FE_ORIGIN and the gateway CORS key exist only when devai_fe_origin is set (merge adds them to the opt-in map).
  devai_core_env    = var.devai_fe_origin == "" ? {} : { DEV_AI_FE_ORIGIN = var.devai_fe_origin }
  devai_gateway_env = var.devai_fe_origin == "" ? {} : { PLATFORM_GATEWAY_DEV_AI_CORS_ALLOWED_ORIGIN = var.devai_fe_origin }

  core_dual_env = local.dual_auth_on ? merge({
    SPRING_PROFILES_ACTIVE                                           = "finance-reference,dev"
    PLATFORM_ENVIRONMENT                                             = "dev"
    PLATFORM_IDENTITY_AUTH_ENABLED                                   = "true"
    PLATFORM_IDENTITY_FINANCE_REFERENCE_ENABLED                      = "true"
    PLATFORM_IDENTITY_FINANCE_REFERENCE_SIGNUP_ENABLED               = "true"
    PLATFORM_IDENTITY_FINANCE_REFERENCE_DEV_DUAL_AUTH_ENABLED        = "true"
    PLATFORM_IDENTITY_FINANCE_REFERENCE_JWT_ISSUER                   = "urn:ranikunlabs:identity:finance:reference"
    PLATFORM_IDENTITY_FINANCE_REFERENCE_JWT_AUDIENCE                 = "finance-journal-reference"
    PLATFORM_IDENTITY_FINANCE_REFERENCE_JWT_ACCESS_TOKEN_TTL_SECONDS = "300"
    PLATFORM_IDENTITY_CARELOG_REGISTRATION_ENABLED                   = "true"
    PLATFORM_IDENTITY_CARELOG_ENROLLMENT_ENABLED                     = "true"
    PLATFORM_IDENTITY_CARELOG_ENROLLMENT_BASE_URL                    = var.carelog_enrollment_origin
    PLATFORM_IDENTITY_CARELOG_ENROLLMENT_CONNECT_TIMEOUT             = "5s"
    PLATFORM_IDENTITY_CARELOG_ENROLLMENT_READ_TIMEOUT                = "10s"
    PLATFORM_IDENTITY_PRODUCT_CLAIMS_ENABLED                         = "true"
    PLATFORM_IDENTITY_PRODUCT_CLAIMS_BASE_URL                        = var.carelog_claims_origin
    PLATFORM_IDENTITY_REDIS_TLS_ENABLED                              = tostring(var.dev_dual_auth.redis_tls_enabled)
    # RPL-437: wait up to 60s for Aurora 0 ACU resume on first DB connect. Effective only after the platform-services change is deployed.
    PLATFORM_IDENTITY_DATASOURCE_INITIALIZATION_FAIL_TIMEOUT = "60000"
    # RPL-437: Flyway-only connection path (PLATFORM_IDENTITY_FLYWAY_DATASOURCE_*) bypasses Hikari. Flyway backs off 1,2,4,8,16s
    # (cap connect-retries-interval, default 120s): 5 retries wait up to 31s. The legacy-schema guard retries its first connection with the same value (platform-services RPL-437).
    SPRING_FLYWAY_CONNECT_RETRIES = "5"
    # RPL-537: DevAI FE consent-confirm flow stays off in DEV. Spring relaxed binding of this key is from code reading, NOT verified at runtime.
    PLATFORM_IDENTITY_DEVAI_CONSENTCONFIRM_ENABLED = "false"
  }, local.devai_core_env) : {}

  core_dual_secrets = local.dual_auth_on ? {
    PLATFORM_IDENTITY_FINANCE_REFERENCE_JWT_SIGNING_KEY = var.dev_dual_auth.jwt_signing_key_secret_arn
    PLATFORM_IDENTITY_CARELOG_ENROLLMENT_CREDENTIAL     = var.dev_dual_auth.carelog_enrollment_secret_arn
    PLATFORM_IDENTITY_PRODUCT_CLAIMS_SERVICE_SECRET     = var.dev_dual_auth.product_claims_secret_arn
  } : {}

  gateway_dual_env = local.dual_auth_on ? merge({
    SPRING_PROFILES_ACTIVE                                        = "finance-trusted-context-reference"
    PLATFORM_ENVIRONMENT                                          = "dev"
    PLATFORM_GATEWAY_CARELOG_REGISTRATION_ENABLED                 = "true"
    PLATFORM_GATEWAY_CARELOGREGISTRATIONALLOWEDORIGINS            = join(",", var.carelog_registration_allowed_origins)
    PLATFORM_GATEWAY_FINANCE_BE_URI                               = "http://${var.dev_dual_auth.finance_service_name}.${var.namespace_name}:${var.dev_dual_auth.finance_container_port}"
    PLATFORM_GATEWAY_FINANCE_TRUSTED_CONTEXT_ENABLED              = "false"
    PLATFORM_GATEWAY_FINANCE_REFERENCE_ENABLED                    = "true"
    PLATFORM_GATEWAY_FINANCE_REFERENCE_ISSUER                     = "urn:ranikunlabs:identity:finance:reference"
    PLATFORM_GATEWAY_FINANCE_REFERENCE_AUDIENCE                   = "finance-journal-reference"
    PLATFORM_GATEWAY_FINANCE_REFERENCE_PURPOSE                    = "access"
    PLATFORM_GATEWAY_FINANCE_REFERENCE_CLOCK_SKEW_SECONDS         = "30"
    PLATFORM_GATEWAY_FINANCE_REFERENCE_MAX_TOKEN_LIFETIME_SECONDS = "300"
    PLATFORM_GATEWAY_REDIS_TLS_ENABLED                            = tostring(var.dev_dual_auth.redis_tls_enabled)
    PLATFORM_GATEWAY_UPSTREAM_UNAVAILABLE_MARKER_ENABLED          = "true"
  }, local.devai_gateway_env) : {}

  gateway_dual_secrets = local.dual_auth_on ? {
    PLATFORM_GATEWAY_FINANCE_REFERENCE_JWT_VERIFICATION_KEY = var.dev_dual_auth.jwt_signing_key_secret_arn
    PLATFORM_GATEWAY_FINANCE_TRUSTED_CONTEXT_SERVICE_SECRET = var.dev_dual_auth.finance_trusted_context_secret_arn
  } : {}
}
