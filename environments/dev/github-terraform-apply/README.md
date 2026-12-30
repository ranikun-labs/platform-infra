# DEV Terraform CI role (one-time administrator bootstrap)

Rule for the DEV tfvars secrets (`DEV_SHARED_TFVARS_JSON`, `DEV_PLATFORM_TFVARS_JSON`): configuration values only. Never put passwords, tokens, or keys in them. Keep secrets in their own secret store and reference them by name or ARN.

**Owner 결정(2026-12-03, 린 운영; 2026-12-08 C안으로 PR 경로 개정): DEV CI 역할 1개(`ranikun-dev-terraform-ci`), `AdministratorAccess`. AWS 자격은 main push의 plan(`dev-plan`)과 Owner 승인 후 apply(`dev-infra-apply`)에서만 받는다. Pull request 실행은 AWS 자격이 없다.** 결정 기록: [docs/decisions/0001-dev-ci-single-admin-role.md](../../../docs/decisions/0001-dev-ci-single-admin-role.md). 범위: main에서 Owner가 승인한 apply까지. apply는 실행마다 `dev-infra-apply` Owner 승인 후에만 된다. PROD 전 최소 권한으로 복귀한다.

This root creates one OIDC role. It is applied **once, by an administrator, by hand**. CI never plans or applies this root. Its state key (`dev/github-terraform-apply/terraform.tfstate`) is not granted to the CI role by any S3 policy in this repository, because there is none: the role has administrator access, so the isolation of this root's state is an operator rule, not an IAM boundary.

## Role

| Role (repo variable) | Used by | Trust `sub` (GitHub environment) | Permissions |
| --- | --- | --- | --- |
| DEV CI (`DEV_TERRAFORM_CI_ROLE_ARN`) | `plan` job on pushes to `main` (`dev-plan`, lock writes and `plans/` writes). 후속 변경(RPL-499): 트리거 기준은 `dev`로 바뀐다. 전환 순서와 동결 구간은 `docs/dev-terraform-operator.md` | `repo:ranikun-labs@211108135/platform-infra@1416285118:environment:dev-plan` | AdministratorAccess |
| DEV CI | `apply` job after approval (`dev-infra-apply`, main only until the operations session changes the environment policy to `dev`; 후속 변경 RPL-499) | `repo:ranikun-labs@211108135/platform-infra@1416285118:environment:dev-infra-apply` | AdministratorAccess |
| GitHub repo settings state (`ranikun-dev-github-settings-state`, `dev-github-settings` environment) | settings state read/write (`dev/github-repo-settings`), and the approved settings plan files under `plans/github-settings/` (Put and Get only, platform-infra#68) | `repo:ranikun-labs@211108135/platform-infra@1416285118:environment:dev-github-settings` | Inline policy only: state object and lock, own-prefix ListBucket, `plans/github-settings/*` Put and Get |
| DEV plan-only (`ranikun-dev-terraform-plan`, RPL-499, DEV only) | `plan` job after the workflow switch (`dev-plan`) | `repo:ranikun-labs@211108135/platform-infra@1416285118:environment:dev-plan` | ReadOnlyAccess, with explicit Deny on IAM writes, `sts:AssumeRole`, state writes, reads outside the state keys, data-body reads and secret/SSM values (six named SSM parameters excepted). Allowed: state read, lock write, `plans/` write |

- `aud` = `sts.amazonaws.com`. Trust has no `ref` condition. The two `sub` values are one `StringEquals` list (OR), each exact, no wildcard, all for this repository only. Pull request runs and `workflow_dispatch` have no trusted subject, so they get no AWS credentials (2026-12-08 C안).
- The `sub` carries immutable IDs in the form GitHub issues (owner 211108135, repository 1416285118). They are derived in `main.tf`, not taken as input.
- The GitHub OIDC provider is **reused** (`github_oidc_provider_arn`), not created here.
- **IAM does not separate the two jobs.** The workflow separates them: the plan job runs only on a push to `main` (`if`), and no `pull_request` trigger reaches an AWS step. See Known limits.

**Required before the role is used (Owner settings in GitHub):**

1. `dev-infra-apply`: deployment branch policy = `main` only, required reviewer = Owner. 후속 변경(RPL-499): 운영 세션이 `dev`로 바꾼다(DEC-085 티켓). 워크플로 전환만으로는 바뀌지 않는다. 이 정책이 `main`인 동안 `dev` 실행은 거부된다. An environment sub has no ref in it, so this policy is the only thing that keeps other branches and pull requests out of the approval path.
2. `dev-plan`: deployment branch policy = `main` only (후속 변경 RPL-499: 운영 세션이 `dev`로 바꾼다, DEC-085 티켓), and required reviewer = Owner (recommended; see Known limits). Without the reviewer, any change that reaches `main` runs with the administrator role and no approval.
3. `dev-plan` holds the tfvars secrets (`DEV_SHARED_TFVARS_JSON`, `DEV_PLATFORM_TFVARS_JSON`, same names, values set separately per environment, configuration values only). Delete the copies in `dev-plan-pr` (Owner): no job reads them now.

## Plan-only role (RPL-499, DEV only)

**Why:** until now the `dev-plan` job (main push plan) got the admin role. The plan only needs read access, the state lock and the `plans/` upload. The plan-only role `ranikun-dev-terraform-plan` (`aws_iam_role.plan`) gives the plan job just that. It is DEV only. PROD is not covered.

- Trust: the same OIDC provider (reused), `aud` `sts.amazonaws.com`, one subject `environment:dev-plan`.
- Permissions: `ReadOnlyAccess` (AWS managed), plus an inline policy.
- **The effective limit is the explicit Deny, not the Allow.** `ReadOnlyAccess` grants `s3:Get*` and `s3:List*` on every bucket, so the inline Allow for state alone limits nothing. The Deny statements close that:
  - `s3:GetObject*` denied on every object (any bucket) except the state objects `dev/platform`, `dev/shared` and their `.tflock` objects.
  - `s3:ListBucket` on the state bucket denied unless the prefix is `dev/platform`, `dev/shared`, or `env:/` (the backend's workspace listing prefix). A request without a prefix is denied.
  - `s3:PutObject` and `s3:DeleteObject` denied on the state bucket except the two `.tflock` objects and `plans/`. The lock objects get Put and Delete through an Allow. `plans/` gets Put only.
- Explicit Deny also covers: IAM write actions and `iam:PassRole`, `sts:AssumeRole`, `secretsmanager:GetSecretValue`, SSM value reads (`ssm:GetParameter*`, except the six names below), and data-body reads: `kms:Decrypt`, DynamoDB `GetItem`/`BatchGetItem`/`Query`/`Scan`/`PartiQLSelect`/`GetRecords` (Streams; `ExecuteStatement` is an API name, not an IAM action, so it is not listed), CloudWatch Logs `GetLogEvents`/`FilterLogEvents`/`StartQuery`/`GetQueryResults`, `ec2:GetPasswordData`, ECR `BatchGetImage`/`GetDownloadUrlForLayer`, `sqs:ReceiveMessage`, Kinesis `GetRecords`/`GetShardIterator`, `athena:GetQueryResults`.
- Boundary: the same `ci_boundary`. It allows everything except its own Deny statements: edits to the boundary policies, changes to the CI role itself, and the RPL-636 SSM reads (see "IAM write cap"). The inline Deny statements are the real limit for this role; they already deny those SSM reads.
- Lock: the backend uses `use_lockfile = true`, so the lock is `<state key>.tflock`. There is no DynamoDB lock table. Checked in `environments/dev/{platform,shared}/versions.tf`.
- Secrets: no resource or data source in the `platform` and `shared` roots or `modules/` reads a secret value. The Deny is unconditional. `platform` looks up one secret ARN by name (metadata only).
- SSM (RPL-557): Terraform reads every `aws_ssm_parameter` it owns with `ssm:GetParameter` on each plan. `platform` owns six under `/dev/platform/devai-grant/`: `account-status-table`, `aws-account-id`, `handoff-table`, `identity-table`, `operator-role-arn`, `region`. They are plain `String` values, not secrets. Only `ssm:GetParameter` on these six exact names is left out of the Deny.
  - Still denied: every other name, `GetParameters`, `GetParametersByPath`, `GetParameterHistory`.
  - Apply order: this root **before** the parameters are created. Otherwise every later `platform` plan fails with AccessDenied. To take the exception back, remove the parameters first.
  - A new `aws_ssm_parameter` in `platform` or `shared` needs its exact name added here first. A test compares this list with the operator parameters.
  - Expected plan of this change: `0 to add, 1 to change, 0 to destroy` (`aws_iam_role_policy.plan`). Pass the same variable values as the last apply of this root, above all `plan_role_split_enabled`: leaving it out after the split puts the plan job back into the admin trust. Any change to `aws_iam_role.ci`: stop.
- Data-body reads: the data sources in `platform` and `shared` read metadata only (caller identity, policy documents, IAM role and policy lookups, `DescribeSecret`). The Denies do not break refresh of those roots, as far as code shows. Live plan is the real check.
- KMS: the state bucket uses SSE-S3 (AES256). No KMS key is needed to read state, so `kms:Decrypt` is denied. The value comes from `s3api get-bucket-encryption` on 2026-12-11, as reported by the coordinator. This writer session made no AWS call, so it was not re-checked here.

**Known limits (not removed by this change):**

- `dev-plan` is still trusted by any job in that environment on a main push. A bad merge to `main` can read what the allowed set and `ReadOnlyAccess` expose. It cannot write. Mitigation: the `dev-plan` environment's required reviewer and branch policy.
- `lambda:GetFunction` and `ecs:DescribeTaskDefinition` can expose environment variables. Refresh needs them, so they stay allowed. Check the task definitions and Lambda environments for plain-text secrets before the workflow switch.
- The Deny list is enumerated, so actions not in it stay open. Known remaining gaps: `s3:ListBucket` on other buckets (key names exposed), `s3-object-lambda:GetObject`, `logs:StartLiveTail` (UNKNOWN: not verified whether ReadOnlyAccess grants it), `codecommit:GetFile`/`GetBlob`, `glacier:GetJobOutput`, `ec2:GetConsoleOutput`.
- The new role can Put and Delete the `.tflock` that the apply job uses, so it could delete the lock of a running apply. Only the apply job should hold this lock. The Owner must not run a plan while an apply is in progress.

**Switch order (each step is a separate Owner action). The G labels are the same in the PR body.**

- **G1:** Apply this root with `plan_role_split_enabled = false` (default). This creates the plan role. The admin trust is unchanged. Check that the plan shows only additions to the plan role and no change to `aws_iam_role.ci`.
- **G2:** Set the GitHub repository variable `DEV_PLAN_ROLE_ARN` to the `plan_role_arn` output.
  - **Mandatory check (private comparison):** compare the full ARN of the G1 output and of the variable inside one private shell. Do not echo, print, paste, or log either value (the ARN contains the account ID). Record only `MATCH` or `MISMATCH` in the PR or run log. Do not run it with `set -x` or `bash -x`.

    ```bash
    role_out=$(terraform output -raw plan_role_arn); rc_out=$?
    role_var=$(gh variable get DEV_PLAN_ROLE_ARN --repo ranikun-labs/platform-infra); rc_var=$?
    if [[ $rc_out -ne 0 || $rc_var -ne 0 || -z "$role_out" || -z "$role_var" ]]; then
      echo "ERROR: could not read plan role ARN (command failed or value empty). Stop. Do not run G3."
      unset role_out role_var rc_out rc_var
      exit 1
    fi
    if [[ "$role_out" == "$role_var" ]]; then echo MATCH; else echo MISMATCH; fi
    unset role_out role_var rc_out rc_var
    ```

    - `MISMATCH`: stop. Do not run G3. Find which value is wrong (Owner) and set the variable again.
- **G3:** Merge the workflow switch PR (RPL-499 PR-B). It changes the `role_arn` of the plan jobs in `dev-platform-plan.yml` and `dev-shared-plan.yml` to `vars.DEV_PLAN_ROLE_ARN`. Merge it only after G2. Otherwise the plan job fails at the role step.
- **Live checks (after G1, before G3; NOT_RUN in the writer PR):** run them with credentials of the plan role only:

| Check | Expected |
| --- | --- |
| `iam:PutRolePolicy` on any role | Denied |
| `s3:PutObject` on `dev/platform/terraform.tfstate` | Denied |
| `sts:AssumeRole` on the admin role | Denied |
| `s3:GetObject` on another root's state (for example `dev/finance/terraform.tfstate`) | Denied |
| `s3:ListBucket` on the state bucket with no prefix, and with `dev/carelog/` | Denied |
| `s3:ListBucket` with prefix `dev/platform/` | Allowed |
| `s3:ListBucket` with prefix `env:/` (backend workspace listing, `Workspaces()`) | Allowed |
| `dynamodb:PartiQLSelect` on any table | Denied |
| `dynamodb:Scan` on any table | Denied |
| `ssm:GetParameter` on `/dev/platform/devai-grant/region` | Allowed (not found before the platform apply) |
| `ssm:GetParameter` on `/dev/platform/oauth/cookie-keys`, `ssm:GetParametersByPath` on `/dev/platform/devai-grant` | Denied |
| `logs:GetLogEvents` on any log group | Denied |
| `ec2:DescribeInstances` / `ecs:DescribeServices` (describe) | Allowed |
| `s3:PutObject` on `<state key>.tflock` | Allowed |
| `s3:DeleteObject` on `<state key>.tflock` | Allowed |
| A main-push plan of `platform` and `shared` | Passes (refresh does not hit a Deny) |

- **G4:** Run a main-push plan and confirm it passes with the plan role.
  - **Mandatory check:** the job log step `Verify identity is the DEV CI role` must print `Verified assumed role: assumed-role/ranikun-dev-terraform-plan`. If it prints any other name, or the step fails, stop. Do not run G5. Fix G2 first.
- **G5:** Apply with `plan_role_split_enabled = true`. This removes `dev-plan` from the admin trust, so only `dev-infra-apply` can assume the admin role.

**G5 exit gate (all must hold, record each result in the PR or the run log):**

1. **Admin role denies the plan job.** A dev-plan OIDC token must get `AccessDenied` (`Not authorized to perform sts:AssumeRoleWithWebIdentity`) on `ranikun-dev-terraform-ci`.
   - Account binding (run first, read-only): set `EXPECTED_AWS_ACCOUNT_ID` in the private shell from the DEV account record. Never echo it or commit it. Then `aws sts get-caller-identity --output json | python3 -I .github/scripts/check_g5_admin_trust.py caller` must print `PASS`. `FAIL` means the session is in another account: stop.
   - Trust read (read-only, run after the account binding; same private `EXPECTED_AWS_ACCOUNT_ID`): `aws iam get-role --role-name ranikun-dev-terraform-ci --query Role.AssumeRolePolicyDocument --output json | python3 -I .github/scripts/check_g5_admin_trust.py trust`
     - It prints only fixed check texts, then `PASS` or `FAIL`. No ARN, account ID or subject is printed. It requires exactly one Allow statement, the GitHub OIDC provider, `sts:AssumeRoleWithWebIdentity`, `aud` `sts.amazonaws.com`, and the exact `dev-infra-apply` subject. Any wildcard or extra statement fails.
     - Pass: `dev-infra-apply` present and `dev-plan` absent (`PASS`, exit 0). Fail: `dev-plan` still present or `dev-infra-apply` missing (`FAIL`, exit 1). On fail: stop. Do not run further G5 steps and do not apply any change automatically. Identify the cause, then escalate to the Owner.
   - Method (no new role): an Owner-approved one-off workflow in a separate PR, not this PR. This PR does not add the step, because the plan job must not reference `DEV_TERRAFORM_CI_ROLE_ARN` (checked by a test).
     - It runs once on a main push in environment `dev-plan`, using the existing OIDC provider and the existing `DEV_TERRAFORM_CI_ROLE_ARN` variable.
     - Step: `aws-actions/configure-aws-credentials` with `role-to-assume` = that variable. This step is expected to fail.
     - Pass: the step fails with the authorization error above. Fail: the step succeeds. On fail: stop. Do not run further G5 steps and do not apply any change automatically. Identify the cause, then escalate to the Owner.
     - Then remove the one-off workflow in a separate PR.
   - CloudTrail check (read-only): only `AssumeRoleWithWebIdentity` events whose `requestParameters.roleArn` is exactly `arn:aws:iam::<EXPECTED_AWS_ACCOUNT_ID>:role/ranikun-dev-terraform-ci` and whose subject is environment `dev-plan` count. Same-named roles in other accounts are ignored. Events for other roles (for example `ranikun-dev-terraform-plan`) are ignored.
     - Command: `aws cloudtrail lookup-events --lookup-attributes AttributeKey=EventName,AttributeValue=AssumeRoleWithWebIdentity --start-time <G5 time> --output json | python3 -I .github/scripts/check_g5_admin_trust.py cloudtrail`
     - Pass: prints `PASS` (at least one such event, every one with `errorCode` `AccessDenied`). Fail: prints `FAIL` (any such event without `AccessDenied`). `NO_EVIDENCE` is not a pass: the denied attempt is not in CloudTrail yet, so re-check later. `UNKNOWN` (exit 3) means an event is missing fields or has an unparseable subject; it is not a pass either. On fail: stop, as in the failure handling below.
   - Static proof only (in CI): `SplitTrustContractTest` in `test_plan_destroy_gate.py` checks that the split branch of `ci_subjects` drops `dev-plan`. It does not check live IAM.
2. **Plan role still works.** A main-push plan after G5 passes, and the G4 log line shows `assumed-role/ranikun-dev-terraform-plan`.
3. **Apply path still works.** A main push with a real change goes through `dev-infra-apply` to the admin role, and the apply job passes its identity check. If the plan has no change, the apply is skipped, and this check is NOT_RUN. Do not count a skipped apply as a pass.
4. **Old admin sessions from dev-plan expire.** Trust changes do not revoke credentials already issued. Confirm the admin role's max session duration with `aws iam get-role --role-name ranikun-dev-terraform-ci --query Role.MaxSessionDuration --output text`. The expected value is `3600` (`aws_iam_role.ci`, `max_session_duration` in main.tf). Any session issued before the G5 apply therefore ends at most 3600 s after issue. Wait at least one hour after the G5 apply, then check CloudTrail for no `AssumeRoleWithWebIdentity` success on `ranikun-dev-terraform-ci` (admin role only, exact `roleArn` match) from the dev-plan subject after the G5 time.

**Failure handling for the plan-only role split (no automatic restore, no scripted rollback apply):**

1. Stop. Make no further change to the admin role trust or `plan_role_split_enabled`.
2. Identify the cause from the log and the live IAM state (read-only).
3. Escalate to the Owner. Any change to the admin role trust needs a separate Owner approval for that one action.
4. Recover only if the cause requires it. Recovery is a new, reviewed change, not a re-run of a stored command.

Note: `plan_role_split_enabled = false` puts the `dev-plan` trust back on the admin role. That re-opens the admin path the split closes, so it is never an automatic step.

## oh-my-ai deploy role (RPL-400, moved from CloudFormation)

**Why:** the GitHub OIDC deploy role of the oh-my-ai remote-harness Lambda pilot was created by a CloudFormation stack. DEC-085 says IAM is managed from this repository only. This change moves ownership of that one role to this root without recreating it. It is an ownership move only: no permission is added or removed. Owner decision: 2026-12-16, OIDC IAM single-source move approved. Apply and CloudFormation release are separate Owner gates (below).

| Item | Value |
| --- | --- |
| Role | the live CloudFormation-generated name (`omai_deploy_role_name`, kept as is; the ARN in the oh-my-ai environment variable `AWS_DEPLOY_ROLE_ARN` must not change) |
| Trust | reused GitHub OIDC provider, `aud` `sts.amazonaws.com`, one exact `sub`: `repo:ranikun-labs@211108135/oh-my-ai@1253020391:environment:lambda-pilot` |
| Permissions | one inline policy `remote-harness-lambda-pilot-deploy` (7 statements). No managed policy, no boundary, no tags (live has none) |
| Code | `omai-deploy-role.tf` (role, policy), `imports.tf` (2 import blocks), outputs `omai_deploy_*` |
| Not managed here | the exec role (`<function>-<region>-exec`), the OIDC provider, the Lambda, the CloudFormation stack itself |

**Live vs template (read-only check on 2026-12-16):** the deployed stack template, the repository template, the live role and this Terraform code agree. Role description, max session 3600, trust document, the policy name and all 7 statements (Sid, actions, resources, the `iam:PassedToService` condition) match. No drift. The deploy stack parameters are `CreateOidcProvider=false` and `CreateExecRole=false`, so the stack owns only the deploy role. Checked by comparing the rendered policy with the live policy after masking the account ID (`tests/rendered/omai_deploy_*.json`).

**Which root applies it:** this root, by an administrator locally (the existing pattern: `ranikun-dev-terraform-ci` and the state role are applied the same way). This root is not in any CI workflow: plan and apply happen only by an administrator locally. That operating rule is the real guard. It is not an IAM boundary: the admin CI role has AdministratorAccess and can write this root's state (see "Remaining bypasses" item 5 under "IAM write cap"), and the imported role has no permissions boundary and sits at path `/`, outside `/dev-boundary/`. Nothing in IAM stops a CI job from touching it, so no workflow may be added for this root.

**Expected plan (admin local, step a):** `2 to import, 0 to add, 0 to change, 0 to destroy` for `aws_iam_role.omai_deploy` and `aws_iam_role_policy.omai_deploy`. Any `will be created`, `will be updated`, `replace` or `destroy` on these two: stop, do not apply. Other resources of this root may show their own pending changes that predate this PR (for example the plan-only role steps G1 to G5). Read them separately. This PR does not change them.

**Migration plan. Each step is a separate Owner gate. Verify after each step that the role ARN and the trust document are unchanged** (`aws iam get-role --role-name <name> --query 'Role.[Arn,AssumeRolePolicyDocument]'`; compare in a private shell, do not paste the account ID).

- **a. Merge this PR, then plan.** Administrator local plan (same commands as "One-time bootstrap" step 4, with the private tfvars file). Expect the import-only plan above. Stop on anything else.
- **b. Apply the import (Owner "적용해").** The apply writes state only. It does not call any IAM write if the plan is import-only. Verify ARN, trust and the policy document are unchanged.
- **c. Release from CloudFormation (oh-my-ai repo, two Owner gates):**
  1. oh-my-ai PR: set `DeletionPolicy: Retain` (and `UpdateReplacePolicy: Retain`) on `DeployRole` only, with no other template change. Owner updates the stack with that template. Verify the role is unchanged.
  2. Owner deletes the stack `oh-my-ai-remote-harness-github-deploy`. The role is retained. Check in the delete preview and the stack events that `DeployRole` shows `DELETE_SKIPPED`. Do not delete before step 1 is applied: without Retain, stack deletion deletes the role and cuts off the Lambda deploy workflow. Verify ARN and trust again, then run the workflow once (`remote-harness-lambda-deploy`, status only).
  3. Later cleanup in oh-my-ai: remove the template and its references (`server/deploy/README.md`, tests). Not part of this change.
- **d. No double management.** Freeze every edit of `github-oidc-deploy-role.yaml` and every stack update from the moment of step b until step c.2 is done. During that window the only allowed stack action is the Retain update in c.1, which changes no IAM property. Policy changes (for example the OAuth statements of `server/deploy/OAUTH-LAMBDA.md` section 4) wait until step c.2, then go in as a separate Terraform PR.
- **e. Rollback.**
  - Before b: close the PR. Nothing changed.
  - After b, before c.2: the role is still in the stack. Remove the two resources from state without destroying them (`terraform state rm aws_iam_role_policy.omai_deploy aws_iam_role.omai_deploy`, administrator, Owner gate), then revert this PR. Never `terraform destroy` or apply a plan that deletes them.
  - After c.1 (Retain set), before c.2: same as above. The stack still lists the role.
  - After c.2 (stack deleted): the role exists only in Terraform. To go back, import it into a new CloudFormation stack (resource import) from a reviewed template, as a new Owner decision. In an incident, the live role keeps working in both states because the role is never recreated.

**Known limits:** this root also holds other roles, so its plan must be read as a whole. `terraform state rm` and stack deletion are manual Owner actions, not automated. The OAuth statements are not in this change.

## IAM write cap (RPL-404)

**What this is:** a mistake guard for the DEV CI role. It stops the CI role from editing the `/dev-boundary/` and `/ci-boundary/` policies, and from changing its own boundary, trust and policies, when a normal merge contains an error.

**What this is not:** a defence against a malicious or compromised merge. The CI role still has `AdministratorAccess`, and the remaining bypasses below are open. The real defence is in the follow-up ticket RPL-417: a condition-based boundary and blocking of IAM users and organization actions.

The CI role carries the permissions boundary `policy/ci-boundary/ranikun-dev-terraform-ci-boundary` (`aws_iam_policy.ci_boundary`, path `/ci-boundary/`). Effective rights = AdministratorAccess ∩ boundary.

- `Allow *` on `*`: nothing the shared and platform roots need is narrowed.
- Denied on `policy/dev-boundary/*` and `policy/ci-boundary/*`: `iam:CreatePolicy`, `CreatePolicyVersion`, `DeletePolicy`, `DeletePolicyVersion`, `SetDefaultPolicyVersion`, `TagPolicy`, `UntagPolicy`. The release boundaries and the CI boundary itself are covered.
- Denied on the CI role itself (`role/ranikun-dev-terraform-ci`): `PutRolePermissionsBoundary`, `DeleteRolePermissionsBoundary`, `AttachRolePolicy`, `DetachRolePolicy`, `PutRolePolicy`, `DeleteRolePolicy`, `UpdateAssumeRolePolicy`.
- Denied parameter reads (RPL-636): `ssm:GetParameter*` on `parameter/ranikun/dev/*`, and `ssm:GetParametersByPath` on every parameter path. The CI-applied roots (`platform`, `shared`) own no parameter there. `/dev/platform/devai-grant/*` stays readable.
- Checked with `aws iam simulate-custom-policy` on the rendered document (`tests/rendered/ci_boundary.json`). The policy-edit Deny and the self-role Deny are `explicitDeny`. `CreateRole`, `AttachRolePolicy` on another role, `ecs:UpdateService` and `s3:GetObject` are `allowed`.
- The shared and platform roots create no policy under `/dev-boundary/` or `/ci-boundary/`, and they touch the CI role only as a reader. No action they need hits a Deny.

**Remaining bypasses (this PR does not block them):**

1. A new role with no boundary: CI creates the role (`iam:CreateRole`), attaches `AdministratorAccess` (`AttachRolePolicy` on another role is allowed), and assumes it.
2. Other roles' boundaries and policies: CI can remove the release roles' boundaries (`DeleteRolePermissionsBoundary`), attach or inline policies to them, and edit their trust (`UpdateAssumeRolePolicy`). `PassRole` is not denied either.
3. IAM users and access keys: CI can create a user, attach admin, and make a long-lived access key outside any role boundary.
4. Organization actions: the upper bound is `Allow *`, so organization actions are not denied.
5. Bootstrap state: CI can write the state of this root (`dev/github-terraform-apply`). That state controls the next admin apply.

**Closing these:**

- A condition-based boundary (for example `iam:PermissionsBoundary` on `CreateRole`), and blocking users and organization actions. This is RPL-417. It is not in this PR because it needs its own review: every role the platform root creates would need the boundary, or the platform apply fails.
- SCP: **not applicable to this account.** This account is the Organization management account, so an SCP cannot be attached here. An SCP is possible only after the account is split into a member account. Do not plan on SCP as the fix until that split happens.

**Apply (Owner approval "적용해", administrator local apply, same steps as the one-time bootstrap):** the plan shows 3 add, 1 change, 0 destroy. The change is `aws_iam_role.ci` (`permissions_boundary`) only. The adds are `aws_iam_policy.ci_boundary` (path `/ci-boundary/`) and the GitHub repo settings state role (`aws_iam_role.github_settings_state` and its inline policy). The state role was pending before this PR. It is included in the same approval, so review it there too.

**Rollback:** revert this PR, then have an administrator apply the reverted root locally. That removes `permissions_boundary` and deletes the `/ci-boundary/` policy. Do not use `aws iam delete-role-permissions-boundary` (emergency only), because it leaves Terraform state out of sync. If used in an emergency, run a follow-up plan straight after to bring state back in line.

## Plan artifact (no public artifact)

The plan job stores the reviewed plan in the state bucket, not in a GitHub artifact:

- Key: `plans/<root>/<run_id>-<run_attempt>.tfplan`. Each attempt writes a new key.
- The plan job's job output carries the SHA-256 of the file. The apply job downloads the object, checks the SHA-256 against that output, and applies only that file.
- The GitHub job summary and logs show addresses, actions, and changed attribute **names** only. No values.
- Apply log (`.github/scripts/filter_apply_log.sh`): on success the job prints only the `Apply complete!` summary. The Outputs block is never printed. On failure it prints each `Error:` block with its body, so a cause such as a state lock conflict is visible in the job log. The filter is tested by `test_apply_log_filter.py`.
- Known risk: an `Error:` body can contain a value (for example, a `Lock Info` `Info` field or a provider message that echoes an attribute). The failure path accepts that risk so that the cause can be diagnosed from the job log. Do not paste a failure log into a ticket or chat without reading it first.
- The object is encrypted by the bucket's encryption setting. With one role, the bucket policy is the only other control on `plans/*`: it must not grant access beyond the CI role and the bucket owner.

External requirements (outside this repository; the bucket is not managed here):

1. Bucket `ranikun-dev-tfstate-<ACCOUNT_ID>` keeps its existing encryption, versioning, and public-access block.
2. Lifecycle for `plans/`: expire current and noncurrent objects after 7 days. Set it with `manage_plan_prefix_lifecycle = true` in this root, or by hand. **Enabling it through this root replaces the bucket's whole lifecycle configuration.** Read the existing rules first and merge them in before enabling. An expired plan makes the apply fail closed.
3. Bucket policy: no statement may grant access to `plans/*` beyond the CI role. Check it when you run the bootstrap.

## One-time bootstrap (Owner-approved local apply)

1. Confirm the account has the GitHub OIDC provider `token.actions.githubusercontent.com` and the state bucket `ranikun-dev-tfstate-<account-id>`.
2. Confirm the environment settings listed in "Required before the role is used".
3. Owner approves the one-time apply. Use an administrator session for the DEV account. Keep variable values in a private file outside the repository.
4. Initialize with the backend, then save and review the plan:

   ```bash
   cd environments/dev/github-terraform-apply
   terraform init -input=false -lockfile=readonly \
     -backend-config='bucket=ranikun-dev-tfstate-<ACCOUNT_ID>' \
     -backend-config='region=ap-northeast-2' \
     -backend-config='allowed_account_ids=["<ACCOUNT_ID>"]'
   terraform plan -input=false -var-file=/private/path/bootstrap.tfvars -out=/private/path/bootstrap.tfplan
   terraform show /private/path/bootstrap.tfplan   # review: 1 role, 1 policy attachment, the role's trust policy, no other changes
   ```

5. Apply the reviewed plan once: `terraform apply /private/path/bootstrap.tfplan`.
6. Set the repository variable from the output: `DEV_TERRAFORM_CI_ROLE_ARN` = `role_arn`. This is the only role variable. The workflows fail with `Missing repository variable DEV_TERRAFORM_CI_ROLE_ARN` until it is set.
7. Delete the private plan and tfvars files after use.

## oh-my-ai-fe Cloudflare deploy token (RPL-393)

- Role: `dev-devai-web-deploy` (`devai-web-deploy-role.tf`). Off by default. Trust: one exact subject, environment `devai-web` of `ranikun-labs/oh-my-ai-fe`. Permission: `ssm:GetParameter` on `/ranikun/dev/devai-web/cloudflare-deploy-token` and `kms:Decrypt` only through SSM for that parameter. Terraform never holds the token value.
- Owner steps (out of band, no value in code, tfvars, state, shell history or chat):
  1. In Cloudflare, create an account-owned API token with Workers edit permission for the Worker `devai` only. Do not add other zones or accounts.
  2. Enter it with a hidden prompt, then write the SecureString. Do not echo it:
     `read -rs DEVAI_CF_TOKEN; printf '%s' "$DEVAI_CF_TOKEN" | aws ssm put-parameter --name /ranikun/dev/devai-web/cloudflare-deploy-token --type SecureString --overwrite --value file:///dev/stdin; unset DEVAI_CF_TOKEN`
  3. Check the parameter exists by name only (`aws ssm describe-parameters --parameter-filters Key=Name,Values=/ranikun/dev/devai-web/cloudflare-deploy-token`). Do not print the value.
- Environments: `devai-web` (main, no reviewer, for normal deploys) and `devai-web-legal` (main, Owner 1 reviewer, admin bypass off, for deploys that change legal documents). Both are created by `devai_web_environment_enabled = true` in `environments/dev/github-repo-settings`. Only `devai-web` is trusted by the AWS role. `devai-web-legal` cannot assume it.
- Turn-on order (short):
  1. Store the token (step 2 above).
  2. Apply the role: `devai_web_github_repository_id` and `devai_web_deploy_enabled = true` in an administrator local plan. Check that only the role and its inline policy are created.
  3. Apply the environments: `devai_web_environment_enabled = true` through `dev-github-settings-apply.yml` (workflow_dispatch, runs only when the ref is `main`). This needs the code on `main` first (merge the PR, Owner gate).
  4. Set the GitHub repository variables `DEVAI_WEB_DEPLOY_ROLE_ARN`, `DEVAI_CLOUDFLARE_ACCOUNT_ID`, and last `DEVAI_WEB_RELEASE_ENABLED`. No Terraform module in this repo manages repository variables. The Owner sets them in the oh-my-ai-fe repository settings.
- Not verified in AWS or GitHub (NOT_RUN): no plan or apply has run against the live account or the live repository.

## Tests and checks (CI)

- `terraform fmt -check`, `terraform validate` and `terraform test` (`tests/trust.tftest.hcl`, mock provider, no AWS call) run in `terraform-validate.yml`.
- `tests/rendered/ci_trust.json` holds the trust document as Terraform renders it. `.github/scripts/test_bootstrap_policies.py` checks it: one allow, the STS audience, exactly the two environment subjects (`dev-plan`, `dev-infra-apply`), no wildcard, no `ref` condition.
- `tests/rendered/omai_deploy_trust.json` and `omai_deploy_policy.json` hold the oh-my-ai deploy role documents (RPL-400); `test_bootstrap_policies.py` checks the exact subject and the 7 statements.
- `tests/rendered/ci_boundary.json` holds the CI boundary (`CiRoleBoundaryTest`). The same test module checks the Deny lists, the paths and the absence of conditions.
- Re-render after changing `main.tf`: `python3 .github/scripts/render_bootstrap_policies.py` (set `TERRAFORM` to a binary other than `terraform` if needed). CI runs it with `--check` and fails on any difference.

## Known limits

- **PR runs have no AWS credentials (2026-12-08 C안).** PR validation is `terraform-validate.yml` only (fmt, validate, mocked tests, no AWS). Trade-off: no plan preview on PRs. AWS changes are reviewed in the `dev-plan` job summary after merge, and at the apply approval.
- **The main-push path is the remaining exposure.** The `dev-plan` job runs code from `main` with administrator rights and no approval. Its safety depends on settings this repository cannot verify (UNKNOWN, Owner to confirm): `dev-plan` deployment branch = `main` only, and `dev-plan` required reviewer.
  - Observed 2026-12-08 through the GitHub API: ruleset `protect-main` requires a pull request but **0 required approvals**. A writer can merge a workflow change to `main` and run it in `dev-plan` with no review. Recommended: 1 approval on `protect-main` or a required reviewer on `dev-plan` (Owner decision). The environment settings endpoint was not readable through the agent proxy, so `dev-plan` settings are UNKNOWN.
- The apply role's destroy guard is in the workflow (`plan_destroy_gate.sh`), not in IAM.
- Apply `GetSecretValue` is not denied (Owner decision, 2026-12-03). The control is the `dev-infra-apply` approval gate.
- **Privilege escalation and other bypasses** (see "IAM write cap", list of five): the boundary is a mistake guard only. A malicious or compromised merge to `main` can still reach administrator rights. RPL-417 (condition-based boundary, users, organization) closes these. SCP is not available because this account is the Organization management account.
- Before PROD: replace `AdministratorAccess` with a least-privilege policy per job, and split the role again (see the decision record's review conditions).
