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

### Carelog: SSM 단일 소스 (RPL-387)

Carelog DEV는 적용 SHA를 저장소 변수 대신 SSM String 파라미터 `/ranikun/dev/carelog/db-applied-sha` 한 곳에서 읽는다. 호출부는 `db_applied_sha_ssm_parameter`로 이 이름을 넘기고, 배포 job이 배포 역할(deployer)로 읽는다.

- **생성**: `environments/dev/release/carelog`가 파라미터를 만든다. 값은 `PLACEHOLDER-SEED-REQUIRED`이고, Terraform은 값을 관리하지 않는다(`ignore_changes`). 실제 SHA를 코드나 state에 넣지 않는다.
- **읽기 실패는 막힌다**: 읽기 실패, placeholder, 빈 값, 전부 0인 값, 40자리 SHA가 아닌 값이면 배포가 **실패(차단)** 한다. 건너뛰기(skip)가 아니다. 시드가 빠졌다는 신호이므로 고쳐야 한다.
- **입력 우선순위**: `db_applied_sha_ssm_parameter`가 있으면 `db_applied_sha`는 무시한다. 없으면 기존 `db_applied_sha` 경로를 그대로 쓴다(core·finance 호출부 무변경).
- **게이트가 꺼져 있으면 읽지 않는다**: `migration_path_regex`가 비었으면 파라미터를 읽지 않는다.
- **시드(Owner 승인 필요)**: 마이그레이션을 실행하고 결과를 확인한 뒤에만 Owner가 자기 AWS 세션(관리자 권한)으로 실행한다. 배포 역할로 실행하지 않는다.
  - `aws ssm put-parameter --name /ranikun/dev/carelog/db-applied-sha --type String --overwrite --value <검증된 40자리 SHA>`
  - 값은 배포 브랜치의 조상(ancestor)이어야 한다. 아니면 워크플로가 건너뛴다.
- **저장소 변수 제거 조건**: `DB_APPLIED_SHA_CARELOG`는 SSM 경로로 배포가 한 번 성공해 게이트를 통과한 **검증된 실행 뒤에만** 삭제한다. 그 전에는 두 값이 함께 남아 있어도 된다. 삭제 전 변수와 파라미터 값이 같은지 확인한다.
- **보류(deferred)**: Flyway 이미지의 ECR 미러링은 이번 범위가 아니다. 현재 Flyway 이미지는 외부 레지스트리 digest로 고정돼 있다.

### 공통 절차 (core·finance 등 저장소 변수 방식)

1. **누가 갱신하는가**: 운영자 한 명만 갱신한다. 배포 파이프라인과 개발자는 갱신하지 않는다.

1. **누가 갱신하는가**: 운영자 한 명만 갱신한다. 배포 파이프라인과 개발자는 갱신하지 않는다.
2. **언제 갱신하는가**: 해당 SHA의 DB 마이그레이션을 실제로 실행해 결과를 확인한 뒤에만 갱신한다. 실행 전에 바꾸면 미적용 DDL이 배포될 수 있다.
3. **어떤 값을 넣는가**: 마이그레이션을 실행한 커밋 SHA(40자리 전체 SHA)다. 배포 브랜치의 조상(ancestor)이어야 한다. 조상이 아니면 워크플로가 배포를 건너뛴다.
4. **어디에 설정하는가**: 호출 레포(서비스 저장소)의 repository variable `DB_APPLIED_SHA_<SERVICE>`다. 호출부는 `db_applied_sha: ${{ vars.DB_APPLIED_SHA_<SERVICE> }}`로 넘긴다.
5. **값이 비었거나 조상이 아니면**: 배포가 건너뛰어진다(publish는 수행). 알림은 "DB migration changed — run migration manually then re-run deploy"이며, 값이 비었을 때도 같은 알림이 나온다.
6. **호출부 연결**: 호출부(서비스 저장소 워크플로)에 `db_applied_sha`와 `migration_path_regex`를 연결하는 작업은 RPL-251이 맡는다. 이 README는 값의 의미와 운영 절차만 정의하며, 호출부는 아직 이 입력을 넘기지 않는다.

db_applied_sha가 유효한 조상이어도, db_applied_sha..배포 SHA 사이에 마이그레이션 경로(migration_path_regex) 변경이 있으면 배포를 건너뛴다. 이때는 마이그레이션을 실행한 뒤 변수를 새 SHA로 갱신하고 deploy를 다시 실행한다.

순서: 마이그레이션 실행 확인 → 저장소 변수 갱신 → 배포 재실행.

### Core·Finance: SSM 전환 준비 (RPL-636)

Core(`release/platform`)와 Finance(`release/finance`)에는 Carelog와 같은 방식의 파라미터를 코드로만 준비했다. 기본값은 꺼짐(`db_applied_sha_ssm_enabled = false`)이라 적용해도 자원이 생기지 않는다. AWS 적용과 값 기록은 아직 하지 않았다.

- 파라미터: `/ranikun/dev/core/db-applied-sha`, `/ranikun/dev/finance/db-applied-sha`. String, 자리표시 값(`PLACEHOLDER-SEED-REQUIRED`), 값은 `ignore_changes`, `prevent_destroy`.
- 권한: 각 서비스 배포 역할에 자기 파라미터 하나의 `ssm:GetParameter`만. `PutParameter`는 주지 않는다(기록 단계가 아직 없음). 권한 상한(`release-boundaries`)에도 같은 이름만 더하며, 스위치가 꺼져 있으면 상한도 바뀌지 않는다.
- Carelog는 바꾸지 않았다. Carelog 권한에는 여전히 `PutParameter`가 있다(RPL-387 기존 구성).

**전환 순서 (Core·Finance 각각, Owner 승인 뒤에만):**

1. 적용: 스위치를 켜고 해당 루트를 apply한다(자리표시 파라미터와 `GetParameter` 권한 생성). 배포 영향 없음(호출부는 아직 이 파라미터를 읽지 않음).
2. 실제 DB 적용 사실 확인: 검증된 마이그레이션 적용 SHA를 사람이 확인한다.
3. 값 기록: `aws ssm put-parameter --name /ranikun/dev/<service>/db-applied-sha --type String --overwrite --value <검증된 40자리 SHA>`(운영자 수동, 권한은 별도 승인).
4. 호출부 전환: 호출 저장소 워크플로에 `db_applied_sha_ssm_parameter`를 넘긴다.
5. Variable 제거: 전환이 성공한 뒤 `DB_APPLIED_SHA_<SERVICE>` 저장소 변수를 지운다.

**주의.**
- SSM 이름을 지정하면, 값이 자리표시일 때 배포가 "건너뜀"이 아니라 **중단(fail-closed)**으로 바뀐다. 그래서 값 기록 전에는 호출부를 바꾸면 안 된다.
- Core는 V4~V6 DB 마이그레이션 적용이 보류 중이다. 그래서 Core는 값 기록과 호출부 전환을 보류해야 한다. 이 PR은 Core의 적용 상태를 바꾸지 않는다.
- 되돌리기: 호출부 입력을 되돌려 Variable 방식으로 복귀한다. 파라미터는 `prevent_destroy`라 삭제 apply는 막힌다. 삭제가 필요하면 Owner가 별도로 결정한다.
