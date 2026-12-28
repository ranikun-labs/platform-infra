# DEV ecs-wake root

Wake Lambda, its URL, role and secret. With `ecs_wake_enabled = false` (the default) this root plans **no** resources, so a plan with the default input would **destroy** the live wake resources (8 of them).

## Committed pinned input (`dev-pinned.tfvars`)

- `environments/dev/ecs-wake/dev-pinned.tfvars` sets `ecs_wake_enabled = true`. It is committed on purpose, so a missing or secret input cannot turn the live wake off.
- The plan action (`.github/actions/dev-terraform-plan`) passes it **last** (after the secret tfvars) when `pinned_vars` is set, from a caller plan job. The secret cannot override it. If the file is missing, the plan fails. There is no ecs-wake caller workflow yet.
- `scripts/dev-terraform plan ecs-wake ...` is not supported (the script covers only shared, platform, carelog, finance, identity-lambda, devai-alarms, operator-audit, document-hub). Add the pinned file manually to any operator plan of this root: pass `-var-file=environments/dev/ecs-wake/dev-pinned.tfvars` **last**.
- Config values only. Never put passwords, tokens, or keys in this file.

## Destroy guard

Any plan that deletes or replaces a resource fails (PR and push alike). The gate is `.github/scripts/plan_destroy_gate.sh`. Its test fixture reproduces the 8-resource delete from `ecs_wake_enabled = false`. Proceeding needs the Owner's explicit `allow_destroy` decision.

## Key source switch (RPL-636)

`hmac_secret_source` picks the one store that holds the HMAC key. Default `secretsmanager` is the current behavior. `ssm` reads the SecureString at `/ranikun/dev/ecs-wake/hmac`. The name is fixed in `main.tf`, not a variable. Terraform never creates or reads the value. The Owner writes it out-of-band in the same format as the Secrets Manager value (plain string, or `{"current","previous"}`).

Default plan: only the Lambda code hash changes (in-place handler update). Nothing is deleted or replaced, and the env and IAM statements do not change. A real plan is NOT_RUN here; it needs the DEV plan with `dev-pinned.tfvars` passed last.

Switch order (each step needs its own Owner approval):

1. Create the SecureString at `/ranikun/dev/ecs-wake/hmac` out-of-band. Keep the value out of git, tfvars, state and logs.
2. Plan the default input. Expect only the code-hash update.
3. Set `hmac_secret_source = "ssm"` and plan. Expect the env to swap (`WAKE_SECRET_ID` out; `WAKE_HMAC_SOURCE` and `WAKE_SSM_PARAMETER_NAME` in) and the IAM statements to swap (Secrets Manager read out; SSM read and KMS decrypt in). Expect no delete on `aws_secretsmanager_secret.wake`. The destroy gate must pass.
4. Apply. Then check with a signed request. Read the key from your shell; never write it to a file.

```
TS=$(date +%s); BODY='{"service":"carelog"}'
SIG=$(printf '%s.%s' "$TS" "$BODY" | openssl dgst -sha256 -hmac "$WAKE_KEY" | sed 's/^.* //')
curl -s -o /dev/null -w '%{http_code}\n' -H "X-Wake-Timestamp: $TS" -H "X-Wake-Signature: $SIG" -H 'content-type: application/json' --data "$BODY" "$WAKE_URL"
```

A correct key returns 202 and starts the services, which costs DEV compute. A wrong key returns 401 and starts nothing. An unreadable or malformed parameter returns 500. The handler never falls back to Secrets Manager.

Rollback: set `hmac_secret_source = "secretsmanager"` and apply. The Secrets Manager secret still holds the key, so the switch can be reversed while it exists.

Deleting the old Secrets Manager secret is a separate Owner gate. Propose it only after the SSM path passes the signed-request checks above in DEV and the rollback window has passed. Terraform keeps `aws_secretsmanager_secret.wake` for both switch values. The test `ssm_source_reads_one_exact_parameter` pins this.
