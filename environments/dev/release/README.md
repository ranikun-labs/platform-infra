# DEV release prerequisites

Each owner directory has an independent S3 backend key (`dev/release/<owner>/terraform.tfstate`). Configure the backend bucket and region as for the existing DEV roots. These roots create ECR repositories and GitHub publisher/deployer roles independently of ECS, so an image can be published before the service's first task definition is created. Do not apply without verifying the DEV account, region, state backend, cluster and service naming with the owner.

The account-wide `token.actions.githubusercontent.com` IAM OIDC provider must already exist and be managed by a single separate owner. Supply its exact ARN as `github_oidc_provider_arn`; verify it accepts the `sts.amazonaws.com` audience. No root here creates or modifies that shared provider. Each role trusts only its hard-coded GitHub repository and `dev-<workload>-publish` or `dev-<workload>-deploy` environment. Configure and protect those exact GitHub environments before enabling releases. Platform's `name_prefix` must match the existing platform root; `cluster_name` must match the existing DEV ECS cluster. Account and region are explicit, and the provider rejects another account.

`terraform output -json workloads` exposes each workload's ECR repository name, URL and ARN, publisher and deployer role ARNs, ECS service name and task family. Configure the corresponding repository/environment variables `DEV_AWS_ACCOUNT_ID`, `AWS_REGION`, `DEV_ECR_REPOSITORY` (the exact `ecr_repository_name` for that workload from the output), `DEV_PUBLISHER_ROLE_ARN`, `DEV_DEPLOYER_ROLE_ARN`, `DEV_ECS_CLUSTER`, `DEV_ECS_SERVICE`, `DEV_ECS_CONTAINER`, and `DEV_ECS_TASK_FAMILY`. The container and family match the service name. Follow the release workflow's environment placement and protection requirements.

Images have immutable tags and scan on push. No lifecycle policy deletes images: retain rollback digests and make any future cleanup a separately reviewed operation. Destroying a nonempty repository fails. Deployer can register task definitions only for its exact task family and pass only the service's existing task and execution roles to ECS. It can update only its exact ECS service to a revision of that family, including an earlier revision for rollback. It can list the family's revisions and read their tags, and can tag only at registration with `ranikun:td-source=release` (`ecs:TagResource` with `ecs:CreateAction=RegisterTaskDefinition` and the request-tag condition), so it cannot stamp the Terraform baseline tag. `ecs:ListTaskDefinitions` has no resource-level support and is wildcard. Whether the external permissions boundary allows these actions is not verified by this repository. DescribeTaskDefinition requires a wildcard resource because AWS does not support resource-level permissions for that read. Protect deployment environments accordingly. Release roles cannot manage infrastructure, delete ECR images or mutate other ECS services.


## Exact caller OIDC subjects before release bootstrap

Every root now requires `github_oidc_subjects`, keyed by its workloads (`gateway`/`core`, `carelog`, or `finance`), with exact `publish` and `deploy` values. No value defaults to a derived string. Capture only filtered `sub`, `aud`, issuer, repository IDs, environment and workflow metadata from an authorized diagnostic in each actual caller environment; do not print or store a JWT. A default diagnostic must not publish an image or assume AWS credentials.

Current GitHub repository metadata independently identifies owner `211108135`, Platform repository `1327477262`, Carelog `981081375`, and Finance `1331151117`. The module validates each supplied subject against those immutable IDs, its fixed repository name and exact `dev-<workload>-publish`/`deploy` environment, then uses `StringEquals` for that whole supplied subject. It does not accept a legacy name-only subject, `repo:*`, another product, or an environment swap. If the actual issuer format changes, stop for a separately reviewed contract delta rather than widen trust.

Shared-plan run [44665177083](https://github.com/ranikun-labs/platform-infra/actions/runs/44665177083), attempt 2, actually emitted `repo:ranikun-labs@211108135/platform-infra@1416285118:environment:dev-plan` and authenticated successfully. That observes the shared-plan token only. Application publisher/deployer subjects with analogous ID-bearing prefixes remain inferred until captured from their own caller environments, including when invoking the SHA-pinned reusable workflow. Test fixtures using the expected pattern are not live claim evidence. Repository metadata IDs do not by themselves prove an OIDC `sub` value or an existing IAM policy.

After separate review/merge, plan each release root with confirmed values and existing account/provider/backend ownership. This source change does not modify live IAM trust, create ECR repositories, publish an image, dispatch a workflow or apply Terraform. Publisher-only dispatch after its own prerequisites uses the tested SHA of the calling repository's `dev` deploy branch and `deploy_enabled=false` (this repository does not force a branch: the publish job requires `test_sha` to equal the caller run's `github.sha`, and the stale-commit gate compares against `dev` tip); Platform uses `deploy=false` with the selected service. First digests seed the initial ECS task definition. The deploy workflow handles both states: when the service's desired count is 0 (DEV idle), it registers the new revision and points the service at it without setting desired count (`deploy_mode=dormant`), so the revision starts on the next wake and is not verified at runtime in that run; when desired count is greater than 0, it runs the stability wait and rollback.

## DB_APPLIED_SHA_<SERVICE> 운영 절차

DEV 배포 워크플로는 마이그레이션 게이트가 켜진 서비스(`migration_path_regex`)에서 **운영자가 확인한 마이그레이션 적용 SHA**와 배포 대상 SHA를 비교한다. 직전 push와 비교하지 않는다. 이 값을 관리하는 절차다.

1. **누가 갱신하는가**: 운영자 한 명만 갱신한다. 배포 파이프라인과 개발자는 갱신하지 않는다.
2. **언제 갱신하는가**: 해당 SHA의 DB 마이그레이션을 실제로 실행해 결과를 확인한 뒤에만 갱신한다. 실행 전에 바꾸면 미적용 DDL이 배포될 수 있다.
3. **어떤 값을 넣는가**: 마이그레이션을 실행한 커밋 SHA(40자리 전체 SHA)다. 배포 브랜치의 조상(ancestor)이어야 한다. 조상이 아니면 워크플로가 배포를 건너뛴다.
4. **어디에 설정하는가**: 호출 레포(서비스 저장소)의 repository variable `DB_APPLIED_SHA_<SERVICE>`다. 호출부는 `db_applied_sha: ${{ vars.DB_APPLIED_SHA_<SERVICE> }}`로 넘긴다.
5. **값이 비었거나 조상이 아니면**: 배포가 건너뛰어진다(publish는 수행). 알림은 "DB migration changed — run migration manually then re-run deploy"이며, 값이 비었을 때도 같은 알림이 나온다.
6. **호출부 연결**: 호출부(서비스 저장소 워크플로)에 `db_applied_sha`와 `migration_path_regex`를 연결하는 작업은 RPL-251이 맡는다. 이 README는 값의 의미와 운영 절차만 정의하며, 호출부는 아직 이 입력을 넘기지 않는다.

db_applied_sha가 유효한 조상이어도, db_applied_sha..배포 SHA 사이에 마이그레이션 경로(migration_path_regex) 변경이 있으면 배포를 건너뛴다. 이때는 마이그레이션을 실행한 뒤 변수를 새 SHA로 갱신하고 deploy를 다시 실행한다.

순서: 마이그레이션 실행 확인 → 저장소 변수 갱신 → 배포 재실행.
