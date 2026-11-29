# 서울 DEV 최초 출시 준비 — 체크포인트 (2026-11-30)

목적: 최초 수동 출시 전에 GitHub 관리자 설정·AWS 실환경·Terraform 보존 조건을 검증한 결과를 남기고, Windows에서 바로 이어갈 수 있게 한다.
공개 저장소이므로 Secret·Token·State·Plan 원문·계정/리소스 ID는 싣지 않는다. 원본 근거는 Owner 비공개 보관소(아래 §7)에 있다.

이번 체크포인트에서 하지 않은 것: Merge, Terraform apply, Migration, 이미지 발행, 배포, 자동 CD ON, 소스 변경.

## 1. GitHub 관리자 설정 (적용 후 재조회 · Opus 독립 검수: 차단 0)

| 항목 | 변경 전 | 변경 후 |
|---|---|---|
| Deploy env 4개(core·gateway·carelog·finance) | 승인자 없음 | Owner 필수 승인, 자기 승인 허용. 배포 허용 브랜치 정책·관리자 우회 설정은 그대로 |
| carelog-fe `dev` | 보호 없음 | PR 필수·리뷰 0·force push/삭제 금지. 필수 체크 없음(CI가 main 대상 PR에서만 실행) |
| finance-harness-fe `dev` | 보호 없음 | PR 필수·리뷰 0·필수 체크 `verify`(strict) |
| BE 출시 브랜치 3개 | PR 필수·리뷰 0 | 변경 없음 |
| BE 필수 체크 | 없음 | 보류 — CI에 `paths` 필터가 있어 체크가 보고되지 않는 PR이 병합 불가해짐 |
| DEV_ECR_REPOSITORY 등 ECR 변수 | — | 8/8 목표값 일치, 변경 없음 |

- 수동 릴리스 경로(`workflow_dispatch`)는 보존됨. 이제 Owner 승인 단계가 하나 추가됨.
- 자동 CD: 기본 브랜치 OFF. 후보 PR(carelog-be #64, finance-harness-be #36, platform-services #76)을 병합해도 OFF — 게이트 변수 미설정, 각 저장소에 노출되는 조직 변수 0개, deploy env 브랜치 제한.
- 변경 전 값 백업과 재조회 원본은 비공개 보관소에 있다.

## 2. AWS 실환경 검증 (읽기 전용)

정상: ECR 저장소 이름·IMMUTABLE·고정 digest 존재 / OIDC provider와 역할 8개 trust 조건이 환경·저장소로 한정 / Task Definition 이미지 digest 고정, 참조 Secret 모두 존재 / 서비스명·Cloud Map·IAM 이름이 State와 일치 / State 버킷 버전 관리 ON.

차단·주의:
1. **Finance ECS 서비스 없음** — deployer 역할은 UpdateService만 가능. 최초 생성은 Terraform apply(Owner Gate).
2. **Finance → DB 경로 없음** — DB SG 5432는 core·carelog SG만 허용.
3. **gateway 라이브 TD에 Quick Tunnel 컨테이너** — 무인증 임의 URL. 지정 Tunnel 컨테이너는 정상. IaC(41e525d)에는 없어서 plan으로는 제거되지 않음 → 새 TD 배포 필요.
4. State lock(DynamoDB/`.tflock`) 없음 → 단일 운영자 원칙 유지.
5. Aurora `rds.force_ssl=0`(기본 파라미터 그룹). 클라이언트 `sslmode=require`에만 의존.
6. core·carelog 런타임이 DB 관리자 Secret 사용. ECR lifecycle·스캔 미설정. 서비스 public IP ON.

현재 Task revision: core `:3`, gateway `:3`, carelog `:6` (모두 desired 0 / running 0). State에는 `:1`로 남아 있으나 `ignore_changes [task_definition, desired_count]` 때문에 롤백으로 나오지 않음.

## 3. Terraform 보존 설정·입력 검증 (기준 41e525d = Carelog 3d219ca + Finance 9988742)

| 루트 | 실행 | 결과 | 분류 |
|---|---|---|---|
| carelog | ✅ | ECS 서비스·Cloud Map·SG·IAM·로그 그룹 no-op. baseline TD 1개 replace | 사전 검증용(라이브 재구성 입력) |
| platform | ✅ | 2 add / 1 change / 2 destroy: baseline TD 2개 replace + core execution inline policy 1건 수정 | 사전 검증용 |
| finance | ❌ | State 없음 → 별도 신규 생성 plan(desired_count=0)으로 다룸 | — |

입력 함정(음성 대조로 재현):
- carelog `service_name_override`를 빼면 이름이 `dev-carelog`가 되어 **10 add / 10 destroy**(서비스·Cloud Map·SG·IAM 교체). 반드시 `ranikun-carelog-dev-api`.
- platform `name_prefix` 예제값(`ranikun-dev`)은 전부 교체. 라이브 기준값은 `ranikun-platform-dev`.
- `.example`의 `service_discovery_custom_health_check=true`는 틀림 → `false`.
- `enable_alb` 기본 true → 라이브에 ALB 없음, `false` 필요.
- `core_claims` SG 규칙은 입력을 주면 no-op, 빠지면 삭제.
- core execution policy의 gateway-internal Secret 읽기 권한 제거는 라이브 IAM drift 정리(라이브 core TD는 미참조).

Finance 조건: `initial_desired_count` 기본 0, 생성 후 ignore_changes. Aurora ingress는 finance SG 생성 → shared `database_ingress_security_group_ids`에 추가하는 후속 plan 순서.

Core trust-init·digest: 41e525d에는 digest 게이트가 없음. 라이브 core digest와 d80064a 후보 digest가 다름 → 최종 digest Owner 결정.

DB 선행 조건: 있음 — Flyway 비활성 플래그, carelog TLS 롤아웃·롤백 문서, 클라이언트 TLS. 없음 — DB grant 스크립트, force_ssl 커스텀 파라미터 그룹, 마이그레이션 실행·DB 롤백 절차. core V3 마이그레이션은 첫 기동 시 건너뛸 수 없음.

Lock: 맥 작업 사본에서만 darwin_arm64 해시 추가. provider 버전은 같지만 constraints 행이 versions.tf 기준으로 갱신됨 → 공유 lock 반영은 Owner 확인 필요(커밋 안 함).

## 4. 저장소 상태 (2026-11-30 조회)

| 저장소 | 기본 브랜치 | HEAD | 기본 브랜치 CI | 열린 PR(d=Draft) |
|---|---|---|---|---|
| platform-infra | main | 090ae83 | success 8 | #14d #13d #12d #11d #7d |
| platform-services | main | e6b7ad4 | success 4 · skipped 2 | #76d #72d #70d … |
| carelog-be | dev | a68f118 | success 2 · skipped 1 | #64d #62d #43d #34d |
| finance-harness-be | main | 06cbfc8 | success 3 · skipped 1 | #36d #34d #33d … |
| carelog-fe | main | c4d67d4 | — | #55d #54d #53d … #30 |
| finance-harness-fe | master | db97f7f | — | #78d #77d #48d #47d |

finance-harness-fe #48: CONFLICTING·101 commit 뒤처짐 → rebase 후 `verify` 실행됨.

## 5. Gate A/B 잔여 업무와 Owner 승인 대상

Gate A (plan 확정):
1. 실적용 입력 확정 — 회사 Windows의 `environments/dev/{platform,carelog,finance}/dev-live-preserve.auto.tfvars`와 재구성 입력 대조.
2. 기준 리비전 확정(41e525d vs 41320c4/d80064a 계열).
3. 공유 `.terraform.lock.hcl` 멀티 플랫폼 해시·constraints 갱신 승인.
4. core 최종 이미지 digest, Finance 이미지 digest.

Gate B (apply·출시):
1. Quick Tunnel 제거한 gateway TD 배포.
2. core execution policy 권한 정리 승인.
3. Finance 서비스 생성(apply) → finance SG → shared DB ingress 후속 plan.
4. DB force_ssl 파라미터 그룹, grant·마이그레이션·롤백 문서.
5. `dev-private-read`: 토큰이 조직 Secret이라 env 보호가 무효 → env Secret으로 이전 + main 제한(PR #34 병합 전).
6. platform-infra main 보호 범위 포함 여부.

## 6. Windows 재개 순서

1. `platform-infra`에서 `git fetch` 후 이 브랜치(`claude/great-heisenberg-u3i75y-signup-off-plan-wf`, Draft PR #13) 체크아웃해 이 문서 확인.
2. 기준 리비전(§5 A-2) 결정 후 별도 worktree 생성.
3. Windows의 실제 `dev-live-preserve.auto.tfvars` 3개를 §3 함정 목록으로 점검(서비스명·name_prefix·health check·enable_alb·core_claims).
4. `scripts/dev-terraform` 절차로 platform → carelog OFF plan(실적용용) 실행, §3 사전 검증 결과와 add/change/destroy 비교.
5. 차이가 없으면 Gate B 항목을 Owner 승인 순서대로 진행. Finance는 별도 신규 생성 plan.

## 7. 비공개 근거 위치

Mac: `~/Documents/ChatGPT/Ranikunlabs/.private-evidence/seoul-dev-2026-11-30/` (권한 700, git 밖). GitHub 백업·재조회 원본, AWS 조회 결과, 재구성 입력, plan 원문, 검수 문서 포함.
Windows로의 비공개 이전 경로는 Owner가 지정해야 한다(공개 저장소에 올리지 않는다).
