# 0001. DEV Terraform CI는 관리자 권한 역할 1개를 쓴다

- 상태: 승인됨 (Owner, 린 운영 결정)
- 관련: RPL-250, PR #33 (`RPL-250-terraform-apply-gate`, apply 승인 게이트)
- 적용 범위: DEV 계정 전용. PROD에는 적용하지 않는다.

## 결정

DEV Terraform의 AWS 역할을 목적별 3개(PR plan, push plan, apply)에서 **1개(`ranikun-dev-terraform-ci`)로 합친다.**

- 권한: `AdministratorAccess` 1개.
- 신뢰: GitHub OIDC provider(기존 것을 재사용), `aud` = `sts.amazonaws.com`, `sub`는 이 저장소의 GitHub environment 3개만 허용한다. 와일드카드 없음.
  - `dev-infra-apply` (main 전용, apply job)
  - `dev-plan-pr` (PR과 workflow_dispatch의 plan job)
  - `dev-plan` (main push의 plan job)
- 워크플로: 모든 job이 `DEV_TERRAFORM_CI_ROLE_ARN` 하나를 쓴다. 이 변수가 없으면 job이 명확한 메시지로 실패한다.
- 부트스트랩: Owner가 승인한 1회 로컬 apply로 역할을 만들고, 출력값 `role_arn`을 `DEV_TERRAFORM_CI_ROLE_ARN`에 넣는다.

## 배경

- 운영 주체가 사실상 1인이다. 쓰기 권한을 가진 사람이 Owner 한 명이고, 역할 3개와 역할별 정책·테스트를 유지하는 비용이 얻는 보호보다 크다고 판단했다.
- 이전 구조는 PR plan 역할(읽기 전용)을 두고 IAM으로 읽기 전용을 강제했다. 이 보호는 이번 결정으로 사라진다. 그 대신 읽기 전용은 워크플로 코드가 강제한다.
- 역할 3개 구조의 부트스트랩은 정책 렌더링·fixture·계약 테스트가 필요해 DEV 기반 작업의 진행을 늦췄다. 이번 결정으로 그 부분을 걷어낸다.

## 트레이드오프

1. **PR 단계도 관리자 권한이다.** 같은 저장소에 push 권한이 있는 사람이 workflow를 바꾸면, `dev-plan-pr` 환경을 쓰는 job이 관리자 권한을 얻는다. 이것은 apply 역할과 같은 권한이다. `dev-infra-apply`의 승인 게이트는 이 경로를 막지 못한다. 완화책: `dev-plan-pr`에 required reviewer를 거는 것을 검토한다(GitHub 설정, 이 PR로 바뀌지 않는다).
2. **포크 PR은 차단된다.** 포크 PR은 기본적으로 OIDC 토큰을 받지 못한다. 또 `sub`가 이 저장소의 ID(owner 211108135, repo 1416285118)에 고정되어 다른 저장소의 토큰은 신뢰 정책에서 거부된다.
3. **읽기 전용은 IAM이 아니라 워크플로가 보장한다.** PR plan은 `-lock=false`를 쓰고 apply 단계가 없다. 워크플로 파일이 바뀌면 이 보장도 바뀔 수 있다. 워크플로 변경은 리뷰를 거친다.
4. **apply 승인 게이트가 유일한 통제다.** `dev-infra-apply`의 branch 정책(main만), required reviewer(Owner), 그리고 워크플로의 destroy guard(`plan_destroy_gate.sh`)가 통제 수단이다. IAM에는 destroy 제한이 없다.
5. **감사 추적이 약해진다.** 세 역할을 쓰면 CloudTrail에서 호출 목적을 역할 이름으로 구분할 수 있었다. 지금은 역할 이름이 같으므로 세션 이름으로 구분한다.
   - 모든 `configure-aws-credentials` 단계는 `role-session-name`을 `gha-<run_id>-<run_attempt>-<job 태그>`로 설정한다. job 태그는 `plan-shared`, `plan-platform`, `apply-shared`, `apply-platform` 중 하나다(루트별로 나뉜다).
   - CloudTrail에서 한 실행의 호출은 이 세션 이름(실행 ID와 attempt)으로 묶인다. 어떤 environment에서 나온 호출인지는 같은 실행의 GitHub Actions 로그와 OIDC `sub` 클레임(`dev-plan-pr`, `dev-plan`, `dev-infra-apply`)으로 대조한다.
   - 미확인: `sub` 클레임이 CloudTrail 이벤트에 그대로 기록되는지는 이 결정 문서 작성 시점에 실제 이벤트로 확인하지 않았다. 확인 전까지 environment 구분은 GitHub 쪽 기록에 의존한다.

## 재검토 조건

아래 중 하나라도 생기면 이 결정을 다시 연다. 기본 방향은 역할 분리 복귀다.

- 협업자(쓰기 권한자)가 Owner 외에 추가될 때
- PROD 계정에 같은 구조를 가져갈 때 (PROD는 이 결정 대상이 아니다. 최소 권한 역할을 먼저 만든다)
- `dev-plan-pr`에서 외부 입력(포크, 외부 workflow)이 관리자 권한에 닿을 가능성이 확인될 때
- 감사 요구로 역할별 CloudTrail 구분이 필요해질 때

복귀 방법: 역할을 목적별로 다시 나누고, 각 `sub`를 해당 환경에만 묶고, 변수 3개를 다시 설정한다. 워크플로 테스트(`test_plan_destroy_gate.py`의 RoleSeparationTest)도 함께 되돌린다.
