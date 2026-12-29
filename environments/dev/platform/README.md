# DEV platform root

Local candidate only; no AWS resources have been created. Configure the S3 backend bucket and region at initialization. State uses `dev/platform/terraform.tfstate`, encryption and S3 lockfiles; provision and authorize the backend separately. Set the mandatory DEV account ID; the provider rejects other accounts. Pass shared root outputs explicitly: VPC, public/private subnets, cluster ARN, namespace ID and matching namespace name. No root reads another state. Provide an issued regional ACM certificate, approved ALB ingress CIDRs, and the verified Gateway readiness path. ALB sends all HTTPS requests to Gateway on 8080 and probes 9091. Verify Cloudflare origin restrictions, route precedence, OAuth and readiness before use.

Gateway and Core are private Fargate services with Cloud Map discovery. Platform owns Gateway-to-Core and ALB-to-Gateway rules. Shared owns database and Valkey ingress rules: pass the platform service security group outputs to its approved ingress maps, and do not grant platform permission to mutate shared security groups. Product roots own their Gateway-to-product rules. The Gateway baseline config sets its application and management ports and the Core auth URI from the service name and namespace; Core's application port is 8081. Configure all remaining real application settings, product routes, secrets and approved authentication explicitly. Verify the static DNS and route contract against deployed application versions; reference authentication is off by default. `dev_dual_auth.enabled` is a DEV-only opt-in that runs one Core for Carelog auth plus Finance reference auth and adds the Gateway Finance route with its JWT and trusted-context settings. Inputs are Secrets Manager ARNs plus `carelog_enrollment_origin`. The Carelog enrollment and product-claims secrets must match Carelog's values, and the Finance trusted-context secret must match the finance root's `dev_trusted_context` secret. Core and Gateway guards reject production markers, but do not enable this outside DEV.

- `carelog_claims_origin` is the HTTPS origin of the same Carelog TLS listener (port 8443). Core's product claims GET goes there too; the listener allows only enrollment PUT and claims GET. It feeds `PLATFORM_IDENTITY_PRODUCT_CLAIMS_BASE_URL`. `core_truststore` is the digest-pinned Core trust-init image (built FROM the exact Core image digest with the public Carelog CA baked in). Core reads the derived truststore through `JAVA_TOOL_OPTIONS`, and the app starts only after the init container succeeds. The Gateway's Carelog backend (`PLATFORM_GATEWAY_CARELOG_BE_URI`) stays at its `gateway_runtime` value. Stacked on the dev-carelog branch: the `modules/ecs-service` extensions must merge first.
- Carelog host (one source): `carelog_enrollment_origin` and `carelog_claims_origin` must equal the Carelog output `carelog_private_https_origin`, which is `<service_name>.<namespace_name>:8443`. Live DEV `service_name` is `ranikun-carelog-dev-api` (carelog `service_name_override`). This root checks the namespace suffix and the port only. The exact host is checked by the runbook gate against the Carelog planned output, because this root cannot read Carelog state.
- **Pending decision (not resolved here):** Core `f9adfd3` rejects non-loopback `http` for enrollment (`CarelogEnrollmentProperties.java`, `requiredBaseUri`). A DEV `http://` Carelog origin will therefore fail at Core. Choose either a DEV-only Core code relaxation or a private HTTPS origin before enabling. Terraform accepts both schemes, so it does not enforce this.
- `redis_tls_enabled` has no default: it is required when `dev_dual_auth.enabled` is true. Set it to match the Valkey endpoint actually in use. `true` requires a TLS-verified endpoint; see the note below.
- With the opt-in, `SPRING_PROFILES_ACTIVE` is set by dual-auth for Core (`finance-reference,dev`) and Gateway (`finance-trusted-context-reference`). These maps are merged after `runtime.environment`, so any runtime profile value is replaced, not combined.
- With the opt-in, the root also validates that required keys are present (names only): Gateway `PLATFORM_GATEWAY_CARELOG_BE_URI`, `PLATFORM_GATEWAY_REDIS_HOST`, `PLATFORM_GATEWAY_REDIS_PORT`, `PLATFORM_GATEWAY_REDIS_KEY_PREFIX`, and secrets `PLATFORM_GATEWAY_INTERNAL_SECRET`, `PLATFORM_GATEWAY_JWT_VERIFICATION_SECRET`; Core `PLATFORM_IDENTITY_REDIS_HOST`, `PLATFORM_IDENTITY_REDIS_PORT`, `PLATFORM_IDENTITY_DATASOURCE_URL`, `PLATFORM_IDENTITY_DATASOURCE_USERNAME`, `PLATFORM_IDENTITY_DATASOURCE_PASSWORD`, `PLATFORM_IDENTITY_JWT_SECRET_KEY` (environment or secrets). Canonical names only; legacy aliases are not accepted here.

Managed Valkey requires TLS. The currently production-wired Platform Core Identity Redis client has not been verified to use TLS, so keep managed Valkey off until separately approved TLS-capable Core and Gateway releases are verified against it. An existing separately verified private cache may be used instead when its connection and security contracts are approved. Do not point the current unverified client at the managed TLS endpoint.

The module creates a baseline task definition and uses it for the first service by default. A previously registered first revision may instead be supplied, but must have the correct Fargate awsvpc configuration, container name, roles and ports. Release automation owns subsequent revisions and must apply baseline changes to newly registered revisions. Terraform ignores subsequent task definition and desired count changes; setting either input later does not update a running service. For a controlled first deployment, both desired counts default to zero; apply platform, then pass its service security groups to shared and apply the approved database/Valkey rules. Once dependencies and runtime configuration are verified, manually set desired counts to one. Manual ECS desired-count changes also support a controlled 0→1 experiment. Coordinate across services and verify work, outbox, drain, readiness and Aurora recovery first. There is no automatic scheduler or request-driven startup: authentication, leases, concurrency, in-flight work, readiness, and shutdown contracts have not been verified.

Audit messaging is disabled unless `audit_contract` names an accepted contract, nonempty alarm actions, and existing producer and consumer roles whose names begin with the DEV platform name prefix. Product-owned producers must receive their own queue-scoped send policy from their owner root, not through this platform role policy. Enabling it creates encrypted SQS/DLQ, role policies and alarms; it does not deploy or claim an active consumer. Establish retry/visibility, idempotency, outbox recovery, redrive and alert ownership before enabling. The age alarm threshold is a 300-second starting value to review against the accepted contract.

Idle scale-to-zero (`idle_scale_to_zero_enabled`, default false; overlay `dev-idle-scale-to-zero.auto.tfvars.example`) is a DEV-only opt-in. Two metric filters on the Gateway log group feed one alarm: `GatewayAccessRequests` counts Reactor Netty access-log lines (`reactor.netty.http.server.AccessLog`, enabled through `JAVA_TOOL_OPTIONS`) excluding `/actuator/` health and scrape requests, and `GatewayHealthProbeLines` counts the same logger restricted to `/actuator/` paths (`reactor.netty.http.server.AccessLog` AND `/actuator/`). The alarm is `IF(health_probes > 0 AND FILL(requests, 0) == 0, 1, 0)` over 10 one-minute periods (DEV, `idle_evaluation_minutes = 10` in the module call), with `treat_missing_data = notBreaching`. Scale-in therefore requires the access log itself to be writing probe lines and no non-health requests. A silent, broken or stopped access log, or an app or tunnel log without access lines, never scales services down. When it fires, a single alarm sets Gateway, Core, Carelog and Finance to desired count 0 through `ExactCapacity 0` policies. The module never scales up. Carelog and Finance are referenced by service name (`idle_scale_to_zero_peer_services`) because their state lives in other roots, so those services must exist before enabling. Verify the log line format and the alarm state after the first DEV apply.

Operational notes for idle scale-to-zero:
- **Health check must hit the management port over HTTP.** The guard depends on the Gateway container health check sending an HTTP request to `/actuator/...` on 9091 (the compose check does `curl 127.0.0.1:9091/actuator/health/readiness`). The live `gateway_runtime.health_check` command is not in this repo, so verify it. A non-HTTP check produces no probe lines, so the alarm never fires (fail-safe, but scale-to-zero stays inert).
- **Residual risk:** if `JAVA_TOOL_OPTIONS` is removed, the access log stops and the guard goes missing, so the alarm cannot fire. That is the intended fail-safe. Keep the runtime override refused (validated in `services.tf`) and confirm the access-log line after each Gateway task-definition change.
- **ECS deployments are not held automatically.** The alarm sets desired count to 0 on the service, and a rolling deployment with no user traffic can look idle for 10 minutes. Before a deploy or service-level maintenance, set `idle_scale_to_zero_alarm_actions_enabled = false` and apply (the alarm keeps evaluating). After the rollout, set it back to `true` and apply. A terraform apply restores the variable value, so do not rely on a CLI-only hold. `aws cloudwatch disable-alarm-actions --alarm-names <name>` is only a temporary pause and is reset by the next apply.
- **Manual wake-up is not automated.** After scale-down, start the services manually (for example `aws ecs update-service --desired-count 1`). Health probes produce log lines but no non-health requests, so a woken stack with no user traffic is set back to 0 about 10 minutes later. Wake the Gateway with a real request, because traffic that reaches Core or Carelog directly is not counted.

## Committed pinned inputs (`dev-pinned.tfvars`)

- **Gateway 없이 제품 서버만 켜진 경우 (RPL-201).** `idle_scale_to_zero_gateway_absent_enabled`(기본 false)를 켜면 Gateway 작업이 없고 Core·Carelog·Finance 중 하나라도 켜진 상태가 10분 이어질 때도 모두 0으로 줄인다. 이 조건은 기존 idle 알람과 분리된 별도 알람(`<prefix>-gateway-absent-scale-to-zero`, 12분 중 10분 이상 조건)이며, 기존 알람 식은 바뀌지 않는다. 꺼짐이면 이 알람은 만들어지지 않는다.
  - Gateway 없이 제품 서버를 시험하기 전에는 `idle_scale_to_zero_alarm_actions_enabled = false`를 먼저 적용한다. 시험이 끝나면 `true`로 되돌린다.
  - Gateway가 이 ECS 서비스가 아닌 곳에서 돌면 켜지 않는다. 그 경우 Gateway 작업이 없어 실제 사용자가 있어도 제품 서버가 꺼진다.
  - 켜기 전 실측 항목: 지표 지연 분(늦게 도착하는 ECS 지표), 데이터가 없는 지표의 FILL 결과, 행동을 멈춘 채 ALARM이 되는지, 기존 조건 회귀 없음, 0대 직후 다시 깨웠을 때 바로 꺼지지 않는지.
- `environments/dev/platform/dev-pinned.tfvars` sets `idle_scale_to_zero_enabled = true`. It is committed on purpose so the DEV plan never turns this safety input off by omission.
- The plan action (`.github/actions/dev-terraform-plan`, called from the `plan` job in `dev-platform-plan.yml`) passes it **last** (after the secret tfvars) when `pinned_vars` is set, so the secret cannot override it. If the file is missing, the plan fails.
- `scripts/dev-terraform plan platform ...` also passes it last when the file exists.
- Config values only. Never put passwords, tokens, or keys in this file.

## DevAI FE origin: `devai_fe_origin` (RPL-537)

- Value: the exact https origin of the DevAI frontend (scheme and host, optional port; no path, wildcard, query or trailing slash). Empty (default) sets nothing.
- It applies only through `dev_dual_auth`. The validation rejects a non-empty value when dual-auth is off.
- Core env: `DEV_AI_FE_ORIGIN` (only when set). Same `dev_dual_auth` map as `PLATFORM_IDENTITY_AUTH_ENABLED`.
- Gateway env: `PLATFORM_GATEWAY_DEV_AI_CORS_ALLOWED_ORIGIN` (only when set).
- Core env always (inside dual-auth): `PLATFORM_IDENTITY_DEVAI_CONSENTCONFIRM_ENABLED = "false"`.
  - The key name follows Spring relaxed binding from code reading. It is NOT verified at runtime. Check the Core startup log or config after the first DEV apply.
- Beta Lambda `BETA_ALLOWED_ORIGINS`: NOT set in Terraform. This repo defines no beta function environment (`beta-devai-iam.tf` is definitions only). The handler deploy script (oh-my-ai #485) sets it.
  - Its value must equal `devai_fe_origin`. Mismatch breaks beta CORS. An empty value fails closed (no CORS headers).
- Committed value: `dev-pinned.tfvars` sets `devai_fe_origin = "https://devai.ranikunlabs.com"` (Owner decision relayed 2026-12-17, V0.1 launch domain). This is not a secret.
  - The pinned file is passed last by the DEV plan. If DEV dual-auth is off, the DEV plan fails on this value by design.
- Dependency and deploy order (A99-R2-m01):
  - Core consumes `DEV_AI_FE_ORIGIN` and the consent-confirm flag only in platform-services #101 (RPL-447, branch `claude/rpl-447-devai-consent-handoff`). #101 is not merged yet.
  - Required order: merge platform-services #101, build and deploy the Core image to DEV, then apply this change (#99).
  - Applying #99 earlier is harmless: the deployed Core ignores these keys.
  - The Gateway already consumes `PLATFORM_GATEWAY_DEV_AI_CORS_ALLOWED_ORIGIN` in the deployed image.

## OAuth Lambda SSM read (RPL-448)

- The OAuth Lambda role `dev-platform-oauth-exec` may read exactly two SSM SecureString parameters (AWS managed key `alias/aws/ssm`): `/dev/platform/oauth/provider-jwk` and `/dev/platform/oauth/cookie-keys`. Statements: `OauthSsmParamRead` (`ssm:GetParameter` on those two ARNs) and `OauthSsmKmsDecrypt` (`kms:Decrypt` on `key/*` only via `ssm.<region>.amazonaws.com`, bound to the two parameter ARNs by `kms:EncryptionContext:PARAMETER_ARN`).
- No `GetParameters`, `GetParametersByPath`, or wildcard parameter path. No other U-10 role and no beta role gets ssm/kms.
- The parameters are created out of band (never in Terraform state). Lambda environment variables (set by the function deploy, not here):
  - `OAUTH_PROVIDER_JWK_PARAM=/dev/platform/oauth/provider-jwk`
  - `OAUTH_COOKIE_KEYS_PARAM=/dev/platform/oauth/cookie-keys`
- The ceiling is in release-boundaries (`dev-platform-lambda`, `LambdaOauthSsmParamRead` and `LambdaOauthSsmKmsDecrypt`). Apply that boundary first (administrator local apply, Owner Gate), then platform.
- Known limitation: whether the `kms:EncryptionContext:PARAMETER_ARN` condition matches live SSM decrypt calls is UNKNOWN until tested in DEV.

## OAuth revoke-retry schedule (RPL-448 M-20, on in `dev-pinned.tfvars`)

`revoke-retry-schedule.tf` calls the OAuth function every 15 minutes to finish token revocations that failed. Apply it only after the server with the scheduled entry is deployed with its switch off. Order, alarms, cost and rollback: [runbook](../../../docs/runbooks/dev-oauth-revoke-retry.md).

## DevAI MCP Private Beta: table and Lambda roles (off by default)

- What this adds, only when `beta_infra_enabled = true`:
  - one DynamoDB table `dev-platform-devai-beta` (partition key `pk` only, no GSI, on-demand with the M-14 caps, TTL attribute `ttl`, PITR on, deletion protection on, AWS-owned key);
  - four Lambda execution roles `dev-platform-devai-beta-{apply,operator,invite-accept,signup-link}-exec` with the platform Lambda permissions boundary, one inline policy each, and their `/aws/lambda/<function>` log groups (14 days).
- Transactions: item calls inside TransactGetItems are denied for every role. Inside TransactWriteItems they are denied for apply and signup_link. invite_accept may run TransactWriteItems only through its own Put (`BetaSignupTicket#`) and Update (`BetaApplication#`) Allows (RPL-529, see the invite_accept section below). The operator's exception is RPL-523. Deny names are real IAM actions only (PartiQLSelect, PartiQLInsert, PartiQLUpdate, PartiQLDelete).
- Access is allow-listed by key prefix (`dynamodb:LeadingKeys`): `BetaApplication#`, `BetaInviteToken#`, `BetaInviteSend#`, `BetaSignupTicket#`. Every role carries an explicit Deny for Query, batch, transaction, PartiQL, table admin, and any other table. Scan and DeleteItem are denied for apply, invite_accept and signup_link. The operator is the only exception (#475): Scan is table-wide, and DeleteItem is limited to the four prefixes above (RPL-525). invite_accept reads tokens with GetItem on `BetaInviteToken#*` (RPL-525 F87-m01). The beta roles never reference the oauth-state, account-status, snapshot-session-revocation or identity-handoff tables.
- SES is optional. `beta_ses_identity_arn`, `beta_ses_configuration_set_arn` and `beta_ses_from_address` are validated as all set or all empty. The identity and configuration set ARNs must share this DEV account and region. When set, only the operator role gets `ses:SendEmail` and `ses:SendRawEmail` on the identity ARN and its configuration set ARN only, with `ses:FromAddress` pinned. No wildcard resource or action. When empty, no SES statement exists.
- Effective permission is the role policy AND the beta permissions boundary `dev-platform-beta-lambda` (release-boundaries, output `beta_lambda_boundary_arn`). It is separate from the shared `dev-platform-lambda`, which is unchanged. The beta boundary allows only: the beta table `GetItem`, `PutItem`, `UpdateItem` (no index); SES send on `notify.ranikunlabs.com` and `dev-platform-beta-invite` with `ses:FromAddress = invite@notify.ranikunlabs.com`; and the beta functions' own log groups. Changing the identity, configuration set or FROM address needs a matching boundary change too. Creating the boundary is an administrator local apply of release-boundaries (Owner Gate).
- Off by default: with `beta_infra_enabled = false` the plan creates nothing. The policy JSON outputs are still computed for review.
- Enabling needs the Owner Apply gate. Do not set `beta_infra_enabled = true` in any environment without it. Enabling also needs `beta_permissions_boundary_arn` (release-boundaries output `beta_lambda_boundary_arn`), or the plan fails on purpose.
- Before enabling, run U-10 in two steps:
  1. IAM policy simulator: an allow/deny matrix per role, covering each allowed action and key prefix and each explicit Deny. It must match the matrix in `tests/beta-devai.tftest.hcl`.
  2. One live DEV call, after the Owner Apply gate.
- Not in this change: the Lambda functions themselves, the invocation path, alarms, and any SNS topic. Until the function PR lands, the roles have no caller.
- Verification counts (#73), kept separate on purpose:
  - New AWS resources created by merging this change: 0. Nothing is applied.
  - Platform root plan with `beta_infra_enabled = false`: 0 resource changes (outputs may be added).
  - release-boundaries plan: 1 addition, `aws_iam_policy.beta_lambda` (`dev-platform-beta-lambda`). It is not 0. The shared `dev-platform-lambda` policy: no change.
  - The full plan of each root is therefore not 0 across the repo. Each root's count is stated above.
- Teardown: deletion protection blocks `terraform destroy` of the table. Turn it off in a separate reviewed change first. This is intentional.

### Runbook: PITR 복원 시

- Scope: any PITR restore of `dev-platform-devai-beta`.
- Step 0 (hold): no service (Lambda or endpoint) may be connected to the restored table until safety is confirmed and recorded with Owner approval. The beta Lambda functions stay off until then.
- Step 1 (invalidate every invite and signup credential): after any restore, invalidate all of them, consumed or not:
  - every `BetaInviteToken#` item.
  - every `BetaSignupTicket#` item.
  - invite-issued state on `BetaApplication#` items.
- Step 2 (re-reconcile role and permission assignments): applications rejected or revoked after the restore point must be re-applied as revoked before anything else. A restore can bring back an approved state that was later revoked. Role and permission assignments must also be re-reconciled before the feature is re-enabled.
- Step 3 (reissue): reissue invites through the operator flow only after steps 1 and 2 are done and recorded.
- This is an operator-run, one-off procedure with Owner approval. It adds no new infrastructure.
- PITR stays enabled. These conditions remain in force after every restore; the restore risk is not accepted unconditionally.

### Known limitations

- PITR 복원 시 소비된 초대 토큰이 부활할 수 있다. PITR은 계속 켜 둔다(Owner 결정, 2026-12-14). 이 위험은 무조건 수용된 것이 아니다. 어떤 복원이든 뒤에는 모든 초대·가입 티켓·토큰을 무효화하고, 역할·권한 배정을 재조정한 뒤에야 기능을 다시 켠다. 이 조건은 계속 유효하다.

## Beta invite SES sending domain (`ses-notify.tf`, RPL-426)

- Location: this root, not `shared`. The only consumer is the beta Lambda role (`beta-devai-iam.tf`, #73). `shared` is reserved for network and physical DB in the ownership doc.
- Gate: `notify_ses_enabled` (default `false`). Off creates no SES resources, so merging this change alone changes nothing in DEV.
- Creates, when enabled: identity `notify.ranikunlabs.com` (Easy DKIM, RSA_2048_BIT), custom MAIL FROM `mail.notify.ranikunlabs.com` (`USE_DEFAULT_VALUE` on MX failure), configuration set (reputation metrics on, suppression for BOUNCE and COMPLAINT, sending on) with a CloudWatch event destination (SEND, DELIVERY, BOUNCE, COMPLAINT, REJECT). The identity uses the configuration set as its default.
- Not created: DNS records (Cloudflare, entered by the Owner), SNS (M-20), receiving rules, any mail server.
- From address: `invite@notify.ranikunlabs.com` (output `notify_ses_from_address`).
- Reply-To: `beta_reply_to_address` (sensitive, default empty, PII). SES has no identity-level Reply-To, so the app sets Reply-To on each send. Future contract, not implemented in this change: the #73 send Lambda would read this value from its environment. No function here reads it yet. It is never an output and must not appear in the repo.
- Outputs: `notify_ses_identity_arn` (for #73 `beta_ses_identity_arn`), `notify_ses_configuration_set_arn` (for #73 `beta_ses_configuration_set_arn`), `notify_ses_dns_records` (6 records, non-sensitive, `null` while disabled), `notify_ses_configuration_set_name`.
- PITR: unchanged. This change does not touch the beta DynamoDB table.
- Not managed here: SES sending limits or production access. Those are account-level and must be checked in the console before real invites go out.

Owner steps:

1. `notify_ses_enabled = true` is committed in `dev-pinned.tfvars`, which the plan action passes last (after the secret tfvars). No secret change is needed. `beta_reply_to_address` is optional (default empty, unused) and, if set, goes in `DEV_PLATFORM_TFVARS_JSON` only, never in the repo.
2. Merging that pinned change is a main push on a platform path, so it starts the plan (this root has no manual plan trigger). Expected with beta off: 4 SES resources to add, 0 change, 0 destroy. Review the plan (no secret values are printed), then approve the apply.
3. Enter every record from `notify_ses_dns_records` in DNS (Cloudflare). Wait for the identity to verify before sending.

## DevAI API domains: `devai-api-domains.tf` (RPL-523, off by default)

Adds the public entry points `api.devai.ranikunlabs.com` and `oauth.devai.ranikunlabs.com`. Off by default: `devai_api_domains_enabled = false` creates nothing (tests: `tests/devai-api-domains.tftest.hcl`, mock provider only). No AWS change happens from this PR; apply, Cloudflare DNS and enabling are Owner Gates.

### What it creates (on, all inputs set)
- Two new regional HTTP APIs, separate from the Wake API `ranikun-dev-availability` (unchanged): `<name_prefix>-devai-api-domains` (api host) and `<name_prefix>-devai-oauth-domains` (oauth host). Default execute-api endpoint disabled on both; each has a `$default` stage with throttling (burst 20, 10 req/s, variables).
- One ACM certificate for both hosts (DNS validation). Terraform does not create validation records and has no `aws_acm_certificate_validation`. Records are the output `devai_api_domain_validation_records`.
- Routes (each only when its input is set):
  - Beta, three exact POST routes onto two public Lambdas (`devai_beta_function_arns`, map keyed `apply`, `invite_accept`; replaces the old single `devai_beta_function_arn`): `POST /beta/apply` → apply, `POST /beta/invite` and `POST /beta/invite/accept` → invite_accept. Paths and methods follow oh-my-ai #475 `server/beta/http-handlers.mjs` (all POST, JSON body). Payload 2.0. No `ANY`, no `{proxy+}`: other methods and subpaths get API Gateway 404. The map must be empty (no beta routes) or hold both keys; a partial map fails variable validation. `signup_link` is refused: the signup-link public path is not opened until a separate PR based on the #112 contract. No route is created for the signup-link function.
  - `ANY /api/v1/auth/{proxy+}` → HTTP_PROXY `https://<devai_gateway_origin_host>/api/v1/auth/{proxy}`. Only this path goes to the Gateway.
  - OAuth API only: `$default` → AWS_PROXY Lambda (`<env>-platform-oauth`, ARN built from `aws_region` and `aws_account_id`; created when `devai_oauth_route_enabled = true` or `devai_oauth_function_arn` is set). The api host's API has no `$default`, so an unmatched api path gets API Gateway's default 404 and never reaches the OAuth Lambda.
- Lambda permissions: one per beta route, `source_arn = <api execution ARN>/*/POST/beta/<exact path>` (statement ids `AllowDevaiApiBetaApply`, `...Invite`, `...InviteAccept`), so a route can invoke only its own function and only with its own method and path. The OAuth permission is `<OAuth API execution ARN>/*/*`, scoped to the OAuth API. The beta source_arn value is unknown at plan time with the mock provider, so it is checked by code review, not by test.
- Custom domain names and API mappings only when `devai_certificate_issued = true` (a pending certificate makes the domain name fail).

### Beta CORS (RPL-523, review INF95-R2-N01, plan B)
- Why: the FE sends JSON `POST` with `credentials: "include"`, so browsers send an `OPTIONS` preflight to the beta paths.
- API Gateway CORS stays OFF: neither HTTP API has `cors_configuration`. An API-wide CORS block would override Core per-path CORS (platform-services #98) and break its no-credentials contract. Test `beta_options_routes_exact_and_api_has_no_cors` pins it.
- Instead, exact `OPTIONS /beta/apply`, `OPTIONS /beta/invite`, `OPTIONS /beta/invite/accept` routes reuse the POST integrations (apply, invite_accept), with no authorizer and one Lambda permission each (`<api execution ARN>/*/OPTIONS/beta/<path>`, statement ids `...Options`). No OPTIONS route exists for any other path.
- The beta Lambda answers CORS (handler contract from MCP Main, not verified in this repo):
  - Allowed origins come from the Lambda env var `BETA_ALLOWED_ORIGINS` (comma-separated, exact match). Empty means no CORS headers (fail-closed). Not `DEV_AI_FE_ORIGIN`, which belongs to the Identity API.
  - `OPTIONS` with an exact-match `Origin`: 204 with 6 CORS headers (`Max-Age` 300). Mismatched or missing `Origin`: 403 without CORS headers. No store calls.
  - If `BETA_PUBLIC_API` is off, OPTIONS returns 404 like POST, with no CORS headers.
  - `POST` success and error responses get `Access-Control-Allow-Origin`, `Allow-Credentials` and `Vary` only on an exact `Origin` match. Other methods stay 405.
- Owner-confirmed DEV candidate for the origin value: `https://devai.ranikunlabs.com`. Infra does not set Lambda env vars (the deploy script, #485, does).
- Unchanged: OAuth, MCP, Identity, operator paths, and the `/api/v1/auth/{proxy+}` Gateway route (Core handles its own CORS). `Authorization` is not allowed on beta paths.

### Enablement order (Owner Gate)
1. `devai_api_domains_enabled = true`, `devai_certificate_issued = false`. Read `devai_api_domain_validation_records`.
2. Register the validation CNAMEs in Cloudflare. Wait for ISSUED.
3. `devai_certificate_issued = true`. Read `devai_api_domain_targets` and register the CNAMEs in Cloudflare.

### Entry-point rules (Owner direction)
- `/beta/*` and oauth use direct Lambda integration only. No SCG hop.
- MCP and Snapshot existing Lambda entry points (function URLs) are reused. This PR creates none of them, and no duplicate Lambda route is added.
- No new ALB, NAT or always-on ECS. API Gateway CORS is off; beta CORS is answered by the Lambda (see 'Beta CORS').
- `/api/v1/auth/*` is a proxy with a 30-second integration timeout. It does not wait for ECS or Aurora to start. With 0 Gateway tasks the request fails at once. The FE wakes the stack through the existing Wake API (`ranikun-dev-availability`) and retries.

### Gateway-0-tasks behavior: status code vs FE contract (UNKNOWN until measured)
- FE contract expects `503` when the Gateway is down.
- What the HTTP_PROXY integration returns with 0 tasks: NOT verified. The AWS docs pages checked (HTTP API troubleshooting, HTTP integrations) rendered without the status text, so no official status-code citation was confirmed in this session. The Tunnel side can also return a Cloudflare error page (not an API Gateway code) when no connector is online.
- Action: measure in DEV with the Gateway at 0 tasks. Until then FE must treat any 5xx (502/503/504) from this route as "stack down, wake and retry". Do not hard-code 503.

### Gateway bypass (open, TODO)
- The Gateway origin is a Cloudflare Tunnel hostname. Anyone who knows that hostname can reach the Gateway without the API.
- No parameter-mapping header check is added. Two options, neither done here:
  - Cloudflare Access service token: keep the secret in Cloudflare; no secret in Terraform state. Recommended.
  - Shared secret header via API Gateway parameter mapping: the value must sit in Terraform state or code (stage variable or literal), so state exposure. Not chosen.
- Cloudflare checklist (outside this repo): the Tunnel ingress allows only `/api/v1/auth/*`; all other paths return 404. Confirm the Tunnel hostname is not publicly listed for other paths.

### Known boundary issues (decide before enabling)
- Resolved (RPL-523 review, Owner decision): OAuth has its own HTTP API. The api host's API has no `$default`, so unmatched api paths return API Gateway's default 404. Test `api_host_has_no_default_route_and_oauth_api_has_only_default` pins it.
- Resolved (RPL-523, Owner decision 2026-12-16): the beta route is split per function. Deliberate reading of review INF95-m02: every function that has a public route must be present when beta is on (apply and invite_accept), so partial activation fails. signup-link has no route yet (not in #475, FE `/beta/signup/state` proposal dropped after MCP Main confirmed no handler). CORS: no `cors_configuration` is set; the 3 beta paths get exact OPTIONS routes answered by the Lambda (see 'Beta CORS'). The FE does send a preflight (JSON POST with credentials).

### Logs
- Beta Lambda log groups stay owned by Terraform (`beta-devai-iam.tf`, 14 days). Recommendation: keep this. Lambda creates the log group automatically if it is missing, and Terraform ownership keeps retention and naming under review. The OAuth Lambda log group is not declared here (script-created function).

### Cost (rationale; not a measured number)
- Fixed monthly cost of the off state: 0 (no resources).
- On, no traffic: no hourly API charge. HTTP API is billed per request, ACM public certificates are free. Seoul per-request unit price: UNKNOWN (the pricing page fetched here shows generic per-million rates, not the Seoul rate). Check the Seoul rate before enabling.
- Resource count when on, all inputs set: 18 without an issued certificate (ACM certificate 1, HTTP APIs 2, stages 2, integrations 4, routes 5, Lambda permissions 4). With `devai_certificate_issued = true`: 22 (adds 2 custom domain names and 2 API mappings). The operator grant adds 1 only when both its ARN and the Owner principal are set.

### Other UNKNOWN
- Actual DEV plan counts (CI Plan) are reported in the PR.

### Operator invocation boundary (Owner decision, code evidence)
- `dev-platform-devai-beta-operator` has no API Gateway route, no Function URL, and no public integration. Test `beta_route_rejects_the_operator_function` pins it (precondition fails the plan if the beta route points at the operator).
- Owner direct invoke: `aws_lambda_permission.devai_operator_owner` (lambda:InvokeFunction, IAM principal only). Created only when both `devai_operator_function_arn` and `devai_owner_principal_arn` are set.
- Exact-name allow-list (RPL-523 INF85-M01 / 85-01, #85 Delta): no pattern matching. The operator is refused by name, so an empty `devai_operator_function_arn` cannot bypass it.
  - Each `devai_beta_function_arns[key]` must exactly equal that key's function: `apply` → `...:function:<env>-platform-devai-beta-apply`, `invite_accept` → `-invite-accept`. Another beta function under the wrong key, or the operator under any key, is refused. Keys other than apply and invite_accept fail variable validation.
  - The OAuth ARN is `arn:aws:lambda:<aws_region>:<aws_account_id>:function:<env>-platform-oauth` (`local.devai_oauth_allowed_arn`, from `local.u10_lambda_functions.oauth`). `devai_oauth_route_enabled = true` (in `dev-pinned.tfvars`) uses it, so no account ID is committed. An explicit `devai_oauth_function_arn` still wins but must equal that ARN. The old pilot name `ranikun-remote-harness-pilot-oauth` is refused.
  - Both are preconditions on the integrations (computed from env, region and account). Variable validation cannot compare against them.
  - Tests: `beta_empty_operator_input_still_rejects_operator_name`, `beta_rejects_name_outside_allow_list`, `beta_rejects_suffix_bypass_of_an_approved_name`, `beta_rejects_other_prefix_with_an_approved_suffix`, `beta_accepts_exact_invite_accept_name`, `beta_both_gives_three_routes_two_integrations_three_permissions`, `beta_partial_map_is_refused`, `beta_map_with_empty_value_is_refused`, `beta_refuses_signup_link_key_until_its_route_is_decided`, `beta_rejects_mismatched_arn_for_key`, `beta_rejects_unknown_key`, `beta_off_with_arns_set_creates_nothing`, `oauth_rejects_old_pilot_function_name`, `oauth_accepts_dev_platform_oauth_only`, `oauth_empty_operator_input_still_rejects_operator_name`, `oauth_rejects_beta_function_name`, `oauth_rejects_other_prefix_with_oauth_suffix`, `oauth_rejects_suffix_bypass_of_the_approved_name`.
- Known limitation (RPL-523 #85 finding 85-02, Owner decision 2026-12-15): the Apply CI role (`github-terraform-apply`, AdministratorAccess) and any other administrator-level role in the same account can invoke the operator function. This change does not block it, because changing the Apply role or its boundary is out of scope here. The operator function's resource policy allows only the Owner principal.
  - Follow-up: RPL-525 (explicit Deny on operator Invoke in the Apply role boundary). Activation gate: the operator function must not be enabled (`devai_operator_function_arn` set in any environment) until RPL-525 is merged.

| Caller | Can invoke operator? | Evidence in this repo | Live account check |
|---|---|---|---|
| Public Beta Lambdas (apply, invite-accept, signup-link) | No | Operator is not in any route or resource policy; `beta-devai-iam.tf` role policies allow only the beta table and own log group, no `lambda:InvokeFunction` | UNKNOWN (not verified in a real account) |
| OAuth Lambda | No | Its execution role is outside this root; no resource policy grants it | UNKNOWN |
| MCP / Snapshot existing Lambda entry points | No | Reused, not created here; no permission on the operator added | UNKNOWN |
| Apply CI role (`github-terraform-apply`, AdministratorAccess) | Yes, not blocked (known limitation 85-02, follow-up RPL-525) | Administrator access covers `lambda:InvokeFunction`. The operator's resource policy does not block it | UNKNOWN |
| Owner IAM principal | Yes (only via the permission above) | `devai_owner_principal_arn` | n/a |

### invite_accept TransactWriteItems (RPL-529)
- Changed: the invite_accept role no longer denies `TransactWriteItems`. Its `DenyTransactionalItemCalls` keeps `TransactGetItems` only. Its Allow statements are unchanged (already exact: PutItem on `BetaSignupTicket#*`, GetItem and UpdateItem on `BetaApplication#*`). No Allow for a transaction action was added. DynamoDB checks transaction items against the item actions.
- Effective rights for invite_accept (role policy AND beta boundary `dev-platform-beta-lambda`), as of this change:
  - A transaction made of a Put on `BetaSignupTicket#*` and Update on `BetaApplication#*` is allowed. The boundary, as described above, allows PutItem and UpdateItem on the beta table, so this is effective.
  - Items outside those two prefixes, Scan, Query, and other tables: denied.
  - `DeleteItem`, `ConditionCheckItem`: no Allow. A transaction that needs one of them fails.
  - `TransactGetItems`: still denied.
- Not changed: apply and signup_link still deny both transaction values. The boundary is not changed by this PR (release-boundaries is not touched).
- Read path (RPL-525 F87-m01): invite_accept has GetItem on `BetaInviteToken#*` (statement `InviteAcceptTokenGet`). Its only write Allows are PutItem on `BetaSignupTicket#*` and UpdateItem on `BetaApplication#*`.
- Transaction exception (RPL-525 F87-m01): invite_accept has no `TransactWriteItems` deny. Its `DenyTransactionalItemCalls` keeps `TransactGetItems` only. The operator has the same exception (RPL-523), so the F87-m01 note "invite_accept only" is incomplete. apply and signup_link keep both transaction values denied.
- Unverified: the invite_accept function code is not in this repository. Its transaction shape (which items, and no condition check) is not verified against code. A search of oh-my-ai found no transactional call in the beta invite code at HEAD 1435099. Confirm this before the function is enabled.

### TTL and retention
- The beta table already has TTL enabled on attribute `ttl` (`beta-devai-dynamodb.tf`, TTL block). No change was needed in this PR.
- The retention split 90/90/30 is not defined in this repository. UNKNOWN: Owner must confirm which rows map to which TTL value before any writer sets `ttl`.

### Permission boundary change: operator Deny lifted (Owner decision, oh-my-ai #475)
- Changed: the operator role alone may Scan and DeleteItem on the beta table. Its explicit Deny on those two is lifted. Scan keeps one table-wide Allow (Owner decision, kept). DeleteItem is limited by `dynamodb:LeadingKeys` to `BetaApplication#*`, `BetaInviteToken#*`, `BetaSignupTicket#*` and `BetaInviteSend#*` (RPL-525, statement `OperatorDeleteItemPrefixes`). A DeleteItem on any other key is denied. GetItem, PutItem and UpdateItem stay under their existing key-prefix conditions (RPL-523 INF85-m01 / 85-03: an unconditioned Allow for them would widen access, since the boundary already allows those three).
- Operator transactions (RPL-523 B475-DM01): the operator's `DenyTransactionalItemCalls` drops the `TransactWriteItems` value and keeps `TransactGetItems`. No `TransactWriteItems` Allow is added: it is not an IAM action, so an Allow would be inert.
- Effective rights for the operator (role policy AND beta boundary `dev-platform-beta-lambda`), as of this change:
  - `GetItem`, `PutItem`, `UpdateItem`: allowed only under the operator's key-prefix conditions. This includes a write transaction (`TransactWriteItems`) built from those Put/Update items. The boundary allows these three. This is effective now, before any boundary change.
  - `TransactGetItems`: still denied.
  - `Scan`: the operator role allows it table-wide, and the boundary now allows `Scan` on the beta table (release-boundaries, RPL-525 A, applied 2026-12-16). Operator Scan is effective.
  - `DeleteItem`: the operator role allows it only on the four prefixes above, and the boundary now allows `DeleteItem` on the beta table (RPL-525 A, applied 2026-12-16). Operator delete (#475) is effective on those four prefixes only.
  - `ConditionCheckItem`: no Allow. Denied. A transaction that needs a condition check fails.
  - Other tables: denied (`DenyAllOtherTables`).
- Boundary: `dev-platform-beta-lambda` was widened separately in release-boundaries (RPL-525 A, PR #92, applied 2026-12-16). It now allows `Scan` and `DeleteItem` on the beta table. This root does not change it.
- Unchanged: the public beta roles (apply, invite_accept, signup_link) have no DeleteItem Allow and keep Scan and DeleteItem denied. apply and signup_link keep `DenyTransactionalItemCalls` for both `TransactWriteItems` and `TransactGetItems`. invite_accept changes only its transaction deny (see the invite_accept section). Every role keeps the other Deny statements and the other-table Deny.
- Effective rights are the AND with the beta permissions boundary (`dev-platform-beta-lambda`). The boundary now allows Scan and DeleteItem on the beta table (RPL-525 A, applied 2026-12-16), so the operator's table-wide Scan and four-prefix DeleteItem are effective. The public roles stay denied by their explicit Deny. The transaction change above is effective as well (see the effective-rights list).
- Boundary status (RPL-523 #85 finding 85-03 / B475-DM01): `dev-platform-beta-lambda` is an existing policy (`release-boundaries/main.tf`, `aws_iam_policy.beta_lambda`, `prevent_destroy`). This root only takes its ARN as input, so this change does not modify it.
  - Current state (RPL-525 A, applied 2026-12-16): the boundary allows `Scan` and `DeleteItem` on the beta table. The operator's table-wide Scan and four-prefix DeleteItem are effective, together with the prefix-scoped Put and Update (including write transactions). No known limitation remains for these actions. The public roles stay denied by their explicit Deny.
- Tests: `tests/beta-devai.tftest.hcl` (`beta_denies_present_in_every_role`, `beta_allowed_action_and_prefix_matrix_per_role`) pins the public roles' denies, the operator's lifted deny, the four-prefix DeleteItem, and the exact rendered Allow set (action, resource, condition) for each role (RPL-525 F87-m02).
- Wake work is not part of this change.

## DevAI MCP domain: `devai-mcp-domain.tf` (RPL-521, off by default)

Adds the public entry point `mcp.devai.ranikunlabs.com` for the MCP Lambda (`<env>-platform-mcp-resource`, the U-10 `mcp_resource` role). Off by default: `devai_mcp_domains_enabled = false` creates nothing (tests: `tests/devai-mcp-domain.tftest.hcl`, mock provider only). The change is additive: no existing certificate, API, route or Lambda resource changes. Apply, Cloudflare DNS and enabling are Owner Gates.

### What it creates (on)
- One ACM certificate for `mcp.devai.ranikunlabs.com` only (DNS validation, no SAN). The DevAI certificate (`aws_acm_certificate.devai_api`) is not changed.
- One new regional HTTP API `<name_prefix>-devai-mcp-domains`, default execute-api endpoint disabled, `$default` stage with the shared throttling variables.
- Only when `devai_mcp_route_enabled = true` (in `dev-pinned.tfvars`; the ARN is built from `aws_region` and `aws_account_id`) or `devai_mcp_function_arn` is set (an explicit value must equal `<env>-platform-mcp-resource`, else the plan fails): one `ANY /mcp` route, one AWS_PROXY integration (payload 2.0, 29000 ms) and one Lambda permission scoped to `<API execution ARN>/*/*/mcp`.
- Domain name and API mapping only when `devai_mcp_certificate_issued = true`.

### Enablement order (Owner Gate)
1. `devai_mcp_domains_enabled = true`, `devai_mcp_certificate_issued = false`, and `devai_mcp_route_enabled = true` once the MCP function is deployed. Read `devai_mcp_domain_validation_records`.
2. Owner registers the validation CNAME in Cloudflare (DNS only). Wait for ISSUED.
3. `devai_mcp_certificate_issued = true`. Read `devai_mcp_domain_target` and register the `mcp` CNAME in Cloudflare with the grey cloud (DNS only, proxy off). The proxy must stay off: with it on, the source IP that the MCP rate limit uses is the Cloudflare edge, not the client.

### ChatGPT domain verification path (RPL-605, off by default)
- Switch `devai_mcp_verify_route_enabled` (default false, file `devai-mcp-verify-route.tf`): one exact `GET /.well-known/openai-apps-challenge` route on the existing MCP integration, plus one permission per target that allows only that path. `ANY /mcp` is unchanged.
- Token: not in this repository. The MCP server reads it from its own configuration; without it the server answers 404.
- Enabling order: 1) deploy the server code, 2) set the token in server configuration, 3) set the switch to true (plan adds 2 while only the unqualified permission exists; with both permissions present the add count is 3), 4) `GET https://<mcp host>/.well-known/openai-apps-challenge` returns the token.
- Turning it off removes 2 resources (the route and the permission) before live switching, and 3 with both permissions present. Needs a separate Owner approval.
- After live switching, a new version publish and the live alias move are needed so the server configuration reaches the public path.

### Owner manual steps (not in this repo)
- Cloudflare: 1 validation CNAME (from `devai_mcp_domain_validation_records`), then 1 `mcp` CNAME to `devai_mcp_domain_target` after ISSUED. Both DNS only.
- Lambda environment values are set by the MCP deploy path, not by Terraform (see the MCP deploy blocker in the RPL-521 PR): `REMOTE_HARNESS_ALLOWED_HOSTS=mcp.devai.ranikunlabs.com`, `OAUTH_RESOURCE_ID=https://mcp.devai.ranikunlabs.com/mcp`.

### Not done here (NOT_RUN)
- No `terraform apply`, no DNS change, no real-state plan diff (mock provider only). Existing-resource diff 0 is checked by reading the change (new files only) and by the existing test suites, not against DEV state.
- Host header value and the MCP function name in DEV are UNKNOWN until verified (`devai-api-domains.tf` pattern).

## DEVAI grant operator role: `devai-grant-operator.tf` (RPL-537, on in `dev-pinned.tfvars`)

Purpose: a CLI-only IAM role so the Owner can run the Dev AI grant CLI (platform-services PR #100, `dev-ai-grant-cli`) against DEV with only the permissions that CLI uses. Owner decision 2026-12-16: V0.1 Owner E2E minimum scope. No existing role (Admin, SSO, Lambda roles) is changed. No new service or compute.

- Switch: `devai_grant_operator_enabled` (default `false`, committed `true` for DEV together with the identity table name). Off plans 0 resources. The account-specific inputs are left empty and the plan reads them from AWS, so the secret tfvars does not change. Metadata reads only; the plan role's `ReadOnlyAccess` covers them. An input that is set wins.
  - Trusted principal: the admin SSO role under `/aws-reserved/sso.amazonaws.com/`. The plan fails unless exactly one name matches. Same checks as a given value: this account only, SSO role only, no wildcard, no root. Terraform cannot look a role up by its attached policy, so the match is by name.
  - Boundary: built from the account ID and the fixed name. The plan fails if the policy does not exist. It does not check that the policy is up to date, so apply `release-boundaries` first.
  - Email HMAC secret: looked up by name. The value is not read.
  - Aurora host and database: not set. The DynamoDB mode does not read them, so no parameter is created. Setting them needs the two names in the plan role exception first (`github-terraform-apply`).
  - If a lookup fails, the DEV plan fails for every platform change.
- `suspend`, `unsuspend` and `withdraw` (platform-services RPL-626) use the same actions as `revoke`. IAM cannot separate the commands: whoever holds the role can also grant, and can withdraw an account, which cannot be undone.
- Role: `dev-platform-devai-grant-operator`, path `/`, max session 3600 s. Trust: `sts:AssumeRole` from exact SSO role ARNs, given in `devai_grant_operator_trusted_principal_arns` or looked up (validated: `AWSReservedSSO_*` roles only, no wildcard, no root). The Owner's admin permission set role is under `/aws-reserved/sso.amazonaws.com/ap-northeast-2/` (its name, hash and account are not written here). MFA / SourceIdentity conditions are NOT added (UNKNOWN whether the SSO session carries them).
- Boundary: new `/dev-boundary/dev-platform-devai-grant-operator` in `release-boundaries` (same PR). The shared `dev-platform-lambda` ceiling is for Lambda roles and would have to widen for a human-assumed role, so a separate boundary is the smaller blast radius. Ceiling: `ssm:GetParameter` on `/dev/platform/devai-grant/*`, `dynamodb:GetItem`/`UpdateItem` on `dev-platform-account-status`. RPL-446 adds `dynamodb:PutItem` and `dynamodb:ConditionCheckItem` on the identity table, only when `identity_lambda_identity_table_name` is set (the boundary root's existing variable, same table). With that variable set, the ceiling also has the `find-account` and `revoke` actions in the table below.
- Inline policy: `ssm:GetParameter` on the exact ARNs of the parameters that are created; `dynamodb:GetItem` + `dynamodb:UpdateItem` on `dev-platform-account-status` (the grant path's `mirror.read` and `replaceDevAiIfUnchanged`). The DynamoDB mode actions are in the table below. No handoff table action: the CLI never calls it. Explicit Deny: SSM write/label/tag actions on `/dev/platform/devai-grant/*`, `iam:*`, `sts:AssumeRole` (no chaining), and `dynamodb:*`/`ssm:*`/`rds-db:connect` on `*prod*` ARNs.
- SSM parameters (String), created only when on, the Aurora pair only when both values are given: `/dev/platform/devai-grant/{aws-account-id, operator-role-arn, region, aurora-host, aurora-database, account-status-table, handoff-table, identity-table}`. The DynamoDB mode of the CLI (platform-services PR #111) reads six of them and not the Aurora pair; the JPA mode is unchanged. `operator-role-arn` is stored in role ARN form `arn:aws:iam::<acct>:role/dev-platform-devai-grant-operator` (Owner-confirmed). Aurora host and database come from variables `devai_grant_aurora_host` / `devai_grant_aurora_database` (the cluster lives in the shared root; take them from its outputs, do not duplicate).
- Not done: Aurora permissions (no `rds-db:connect`, no database secret: IAM DB auth is off on the live cluster and the CLI reads the DB user and password from its own environment, whose source is UNKNOWN; added in a follow-up after approval), security groups / network reachability to Aurora, apply, and the grant itself.
- Apply order: (1) administrator local apply of `release-boundaries` with `identity_lambda_identity_table_name` set (input name only; the table does not have to exist yet). Without it the ceiling cuts off the DynamoDB mode. Outputs: `identity_lambda_boundary_arn` for step 2 and `devai_grant_operator_boundary_arn` for step 3. (2) `identity-lambda`, which uses that boundary and creates the email HMAC secret. If it is already applied with the secret, it needs no new apply for this role. (3) `github-terraform-apply`, administrator local apply: lets the CI plan role read the six parameters. Without it the first platform apply works, but every later platform plan fails with AccessDenied. (4) platform plan/apply by the normal Owner gate, then plan again and expect no change. Expected plan: off = 0; on = 8 adds (1 role, 1 role policy, 6 parameters; the lookups are reads). With the Aurora pair it is 10.
- Commands and actions in DynamoDB mode (checked against platform-services dev `9fcd94f`, and PR #146 `10af1fd` for the revoke check on `ACCT#*`). `TransactWriteItems` has no IAM action of its own; each item is authorized by its own action.

  | Action | Resource | find-account | grant | revoke |
  | --- | --- | :-: | :-: | :-: |
  | `ssm:GetParameter` | the exact `devai-grant` parameters | O | O | O |
  | `dynamodb:GetItem` | account-status | O | O | O |
  | `dynamodb:UpdateItem` | account-status | | O | O |
  | `dynamodb:ConditionCheckItem` | account-status | | | O |
  | `dynamodb:GetItem` | identity, `EMAIL#*` keys only | O | | |
  | `dynamodb:PutItem` | identity, `ACCT#*` keys and the audit row attributes only (`pk`, `sk`, `action`, `at`, `actor`, `reason`) | | O | O |
  | `dynamodb:ConditionCheckItem` | identity, `REVOKE_PENDING#*` keys (grant), and `ACCT#*` keys with the key attributes only (`pk`, `sk`; revoke: the profile row exists, only when the account has no access value yet) | | O | O |
  | `dynamodb:UpdateItem` | identity, `REVOKE_PENDING#*` keys only | | | O |
  | `secretsmanager:GetSecretValue` | `ranikun/dev/identity/devai-email-hmac-key`, exact ARN (the boundary pins the 6-character suffix with `??????`) | O | | |

  Known limitation: DynamoDB has no IAM condition key for the sort key, so the audit write is limited by partition key (`ACCT#`) and attribute names, not by sort key. The CLI itself writes only new audit rows.

  The `ACCT#` condition check writes nothing and may name only the key attributes `pk` and `sk`, so its condition cannot test the value of any other attribute. A request without a key or without attribute names is denied. Remaining limits: whether IAM also refuses a request that asks for the existing row to be returned when the check fails is UNKNOWN, and the tests here do not reproduce the real AWS evaluation. Confirm both with the test account right after the role is switched on.

  Use only the rows of the test account for these checks. If any of these requests is not denied, or a normal command fails, switch the role off at once and report to the Owner.

  IAM alone cannot fully rule out that an existing row in the same account partition changes, or that a response includes a previous value.

  Before the role is switched on: the Owner acceptance of 2026-12-16 covers only the account-status table, not this limitation. Get a separate Owner acceptance, or move the audit rows to their own partition key. Right after it is switched on, use the test account to confirm that the normal commands pass and that refused requests are denied.

  No KMS action: the tables and the secret use AWS managed keys. If one of them moves to a customer managed key, add `kms:Decrypt` on that key in both roots. `modules/test-iam-eval/requests.json` lists the allowed and refused requests, and both roots test against it.
- Trust account check: every trusted ARN must be in the same account as the caller identity (plan-time precondition; cross-account is rejected). Before Apply the Owner confirms that the account has one admin SSO role and who is assigned to it.
- Records: the CLI writes who and why in the same transaction as the change. Direct table access by people is recorded by `environments/dev/operator-audit` while it is on.
- operator-role-arn: PR #100 (HEAD 9618d85) compares partition, account and role name of the STS caller, so the IAM role ARN form stored here matches.
- Known limitation: the role holds `dynamodb:UpdateItem` on the account-status table, so an operator session can also write that table outside the CLI. The CLI's own gates (target check, grant rules) do not apply to direct calls. Owner accepted this on 2026-12-16 (Order question box): only a trusted Owner assumes this role, limited to the Owner-only Permission Set; no separate Lambda or management API.
