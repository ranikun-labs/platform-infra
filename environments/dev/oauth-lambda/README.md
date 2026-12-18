# DEV OAuth Lambda foundation (RPL-447, Draft)

Local candidate only. Nothing here has been planned or applied (no credentials). Apply, SSM parameter values and deploy are Owner gates.

## Scope: who creates what

| Item | Created by | Why |
|---|---|---|
| Execution role `dev-platform-oauth-exec` (tag `RanikunRuntime=password-dev`) and its policies | this root | `oauth-lambda-deploy.sh` never writes IAM. It aborts unless the role exists with that tag. |
| OAuth state table `dev-platform-oauth-state` with `grantId-index`, `uid-index` | this root (optional switch) | Not found in `develop` or in the RPL-446 root (#103). New. |
| Separate consent table | this root, only if `consent_table_name` differs | Share or split is an Owner decision (OAUTH-LAMBDA.md A-2). Default is one shared table, as in the app. |
| Function `dev-platform-oauth`, its log group, code package | `server/deploy/oauth-lambda-deploy.sh` (run locally by the Owner) | The script pins name, tags and package (git HEAD). Creating the function here too would create a second owner for the same resource. |
| API route / custom domain `oauth.devai...` | follow-up (not here) | The script creates no Function URL on purpose. A route needs the function to exist first. |
| Gateway rate limiting | RPL-450 (operations session) | Not set here. |
| SSM parameters (provider JWK, cookie keys) | Owner, out-of-band | Values never enter Terraform or Git. This root only gets the names and grants `ssm:GetParameter`. |
| GitHub OIDC deploy role statements (OAUTH-LAMBDA.md section 4) | operations session / administrator path (DEC-085) | IAM trust and deploy-role changes are not made from this root. |

Reused, not managed here: account status table (`dev-platform-account-status`), Identity handoff table (`dev-platform-identity-handoff`). Same names as the RPL-446 root; confirm against the live account.

## Switches (all default false or null)

- `oauth_lambda_enabled = false`: no role, no policy.
- `create_oauth_state_table = false`, `create_consent_table = false`: no table. Independent of the role switch, `prevent_destroy` and deletion protection on, PITR and SSE on.
- Owner values with no default: `oauth_provider_jwk_param_name`, `oauth_cookie_keys_param_name` (the plan fails when enabled without them).
- `ssm_kms_key_arn`: null uses the AWS managed key `alias/aws/ssm`, which needs no IAM grant. Set it only if the SecureStrings use a customer key.

## Permissions (least privilege)

- State table, prefixes `AccessToken# RefreshToken# AuthorizationCode# Grant# RevokeRetry# RevokedChain# Session# Interaction# LoginInteraction# DisconnectInteraction# DisconnectOp#`: Get, Put, Update, Delete, ConditionCheck, limited by `dynamodb:LeadingKeys`.
- Consent prefixes `Consent# AuthTx# ClientEpoch#`: Get, Update, ConditionCheck only (the code sends no Put or Delete).
- Query on `grantId-index` and `uid-index` only. `userCode-index` excluded (no device flow). `revoke-retry-index` is not created or granted: the scheduled drain is not wired into the handler (OAUTH-LAMBDA.md E18). Add both with the drain.
- Account status table: GetItem, ConditionCheckItem. No write.
- Handoff table: UpdateItem only. Identity keeps the write (PutItem).
- `ssm:GetParameter` on the two named parameters. `kms:Decrypt` on one key via SSM, only if a key ARN is given.
- Logs: CreateLogStream, PutLogEvents on `/aws/lambda/dev-platform-oauth:*`.
- Not granted: `LoginOnce#` (removed by DEC-168), any Identity table, Scan, Batch*, `ssm:*`, `kms:*`, IAM.
- Run `terraform test`: it checks the exact action sets, no wildcard resources, no `LoginOnce#`, 11 and 3 prefixes, zero resources when off.

## Known gaps (UNKNOWN, not guessed)

1. Whether `dynamodb:LeadingKeys` is evaluated for every item inside `TransactWriteItems`. If not, the prefix limit does not hold for transactions. Check with one real DEV rotation and code issue after apply.
2. Whether `ReturnValues: ALL_NEW` on the handoff `UpdateItem` needs more than `dynamodb:UpdateItem`. Believed not; verify on the first login.
3. With a split consent table: which table the `Grant#` backlink Put lands on inside the consent transaction. Not tested upstream (split test NOT_RUN). Keep the shared table for the first DEV E2E.
4. `uid-index` and `grantId-index` key attributes follow `dynamo-adapter.mjs` (`uid`, `grantId` as top-level string attributes). A real E2E against DynamoDB with these indexes has not run (local E2E uses DynamoDB Local with all permissions).

## Before apply (Owner)

1. Serverless independence: this role, tables and the function need no ECS service, Aurora or Redis. Confirm after deploy with ECS desired count 0 and Aurora stopped: login start, consent, token, refresh and disconnect must still work. Any call to the ECS Gateway, Aurora or Redis from this path is a defect.
2. Create the two SSM SecureString parameters (names given to this root) with values the Owner generates. Never put the values in chat, Git or tfvars.
3. Account status and handoff tables exist with the expected names and keys (`accountId`, `nonceHash`).
4. Permissions boundary: `permissions_boundary_arn` only after the operations session created it (DEC-085).
5. Artifact: built by the deploy script from git HEAD of oh-my-ai (`server/oauth`, nodejs22.x, arm64). The function gets `OAUTH_*` environment variables from the script; the table names must match this root's outputs.
6. Plan is NOT_RUN here. Review a real plan first, then apply in the order: state table, role and policies, SSM values, deploy script, route follow-up.

```bash
cd environments/dev/oauth-lambda
terraform init -backend-config="bucket=<state-bucket>" -backend-config="region=<region>"
terraform plan -var aws_region=<region> -var aws_account_id=<dev-account> \
  -var oauth_lambda_enabled=true -var create_oauth_state_table=true \
  -var oauth_provider_jwk_param_name=<ssm-name> -var oauth_cookie_keys_param_name=<ssm-name> -out=oauth.tfplan
```

Local checks: `terraform fmt -check -recursive`, `terraform init -backend=false`, `terraform validate`, `terraform test`.
