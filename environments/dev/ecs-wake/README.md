# DEV ecs-wake root

Wake Lambda, its URL, role and secret. With `ecs_wake_enabled = false` (the default) this root plans **no** resources, so a plan with the default input would **destroy** the live wake resources (8 of them).

## Committed pinned input (`dev-pinned.tfvars`)

- `environments/dev/ecs-wake/dev-pinned.tfvars` sets `ecs_wake_enabled = true`. It is committed on purpose, so a missing or secret input cannot turn the live wake off.
- The plan action (`.github/actions/dev-terraform-plan`) passes it **last** (after the secret tfvars) when `pinned_vars` is set, from a caller plan job. The secret cannot override it. If the file is missing, the plan fails. There is no ecs-wake caller workflow yet.
- `scripts/dev-terraform plan ecs-wake ...` is not supported (the script covers only shared, platform, carelog, finance, identity-lambda, devai-alarms, operator-audit, document-hub). Add the pinned file manually to any operator plan of this root: pass `-var-file=environments/dev/ecs-wake/dev-pinned.tfvars` **last**.
- Config values only. Never put passwords, tokens, or keys in this file.

## Destroy guard

Any plan that deletes or replaces a resource fails (PR and push alike). The gate is `.github/scripts/plan_destroy_gate.sh`. Its test fixture reproduces the 8-resource delete from `ecs_wake_enabled = false`. Proceeding needs the Owner's explicit `allow_destroy` decision.
