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

0. **Stop check before any value is written.** List every principal that can call `ssm:GetParameter*` on `/ranikun/dev/ecs-wake/hmac`. Include broad read-only policies and administrator roles. If a principal other than the wake role has no need to read the key, first add an explicit deny for that path. Otherwise encrypt the parameter with a customer-managed KMS key and continue only after that. With a customer-managed key, the IAM grant stays `key/*` with the same two conditions (`kms:ViaService=ssm` and `kms:EncryptionContext:PARAMETER_ARN` set to the parameter ARN). The restriction then comes from the key policy: it must allow only the wake role and the Owner. If the key policy does not delegate to IAM, put the wake role directly in the key policy. Not verified in AWS (NOT_RUN).
1. Create the SecureString at `/ranikun/dev/ecs-wake/hmac` out-of-band. Keep the value out of git, tfvars, state, logs and process arguments (see "Entering the value").
2. Plan the default input. Expect only the code-hash update.
3. Set `hmac_secret_source = "ssm"` and plan. Expect the env to swap (`WAKE_SECRET_ID` out; `WAKE_HMAC_SOURCE` and `WAKE_SSM_PARAMETER_NAME` in) and the IAM statements to swap (Secrets Manager read out; SSM read and KMS decrypt in). Expect no delete on `aws_secretsmanager_secret.wake`. The destroy gate must pass.
4. Apply. Then check with a signed request (see "Signed check").

### Permission ceiling (boundary)

If a permissions boundary is attached, it must also allow `ssm:GetParameter` on the parameter ARN and `kms:Decrypt` on the key (with the same conditions). A boundary that omits either one silently denies the SSM read, and every request then returns 500 (fail closed). Check this before step 3.

### Entering the value

Keep the value out of argv and shell history. The value must have no trailing newline: use `printf '%s'`, not `echo`. A trailing newline makes the HMAC mismatch, so every call returns 401 (fail closed, nothing leaks).

First creation (no `--overwrite`, so an existing parameter is never replaced by accident):

```
read -rs -p 'HMAC key: ' WAKE_KEY; echo
printf '%s' "$WAKE_KEY" | aws ssm put-parameter --name /ranikun/dev/ecs-wake/hmac --type SecureString --value file:///dev/stdin
unset WAKE_KEY
```

Replacement (rotation) only, as a separate step that the Owner approves: the same command with `--overwrite` added.

`file:///dev/stdin` for `--value` was checked with aws CLI 2.44.7 using a fake value and a local address. No real AWS call was made, so the real put is NOT_RUN. If another CLI build rejects it, use the fallback: `umask 077`, write the value to a new file under `/dev/shm`, pass `file:///dev/shm/<file>`, then remove the file with `shred -u` and `unset` the variable.

Warning: do not enable the aws CLI `cli_history` feature while entering the value. It can record the value.

### Signed check

The key is read into the environment, and python reads it from there, so it never appears in argv.

```
read -rs -p 'WAKE_KEY: ' WAKE_KEY; echo; export WAKE_KEY
export TS=$(date +%s) BODY='{"service":"carelog"}'
export SIG=$(python3 -c 'import hmac,hashlib,os; print(hmac.new(os.environ["WAKE_KEY"].encode(), (os.environ["TS"]+"."+os.environ["BODY"]).encode(), hashlib.sha256).hexdigest())')
curl -s -o /dev/null -w '%{http_code}\n' -H "X-Wake-Timestamp: $TS" -H "X-Wake-Signature: $SIG" -H 'content-type: application/json' --data "$BODY" "$WAKE_URL"
unset WAKE_KEY SIG
```

A correct key returns 202 and starts the services, which costs DEV compute. A wrong key returns 401 and starts nothing. An unreadable, empty or malformed parameter returns 500. The handler never falls back to Secrets Manager.

Rollback: set `hmac_secret_source = "secretsmanager"` and apply. The Secrets Manager secret still holds the key, so the switch can be reversed while it exists.

Deleting the old Secrets Manager secret is a separate Owner gate. Propose it only after the SSM path passes the signed-request checks above in DEV and the rollback window has passed. Terraform keeps `aws_secretsmanager_secret.wake` for both switch values. The test `ssm_source_reads_one_exact_parameter` pins this.
