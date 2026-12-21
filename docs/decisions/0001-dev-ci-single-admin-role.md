# 0001. DEV Terraform CI는 관리자 권한 역할 1개를 쓰되, PR에서는 AWS 자격을 주지 않는다

- 상태: 승인됨 (Owner). 2026-12-08 C안으로 개정: PR 경로에서 AWS 자격을 뺐다. 2026-12-03 결정의 나머지(역할 1개, 신뢰 구조)는 유지한다.
- 관련: RPL-250, PR #33 (apply 승인 게이트), PR #35 (역할 통합, 이 개정 포함)
- 적용 범위: DEV 계정 전용. PROD에는 적용하지 않는다.

## 결정

DEV Terraform의 AWS 역할을 1개(`ranikun-dev-terraform-ci`)로 합치고, 권한은 `AdministratorAccess` 1개로 둔다.
AWS 자격을 받는 실행은 두 가지뿐이다. Pull request 실행은 AWS 자격을 받지 않는다.

> 후속 변경(RPL-499, 2026-12-21): 아래 "main"은 전환 전 기준이다. 트리거 기준은 `dev`로 바뀌고, environment 배포 브랜치 정책은 운영 세션이 `dev`로 바꾼다(DEC-085). 결정 본문은 바꾸지 않았다. 순서와 동결 구간은 `docs/dev-terraform-operator.md`.

- AWS 자격 경로 (main 전용)
  - `dev-plan`: main push에서만 plan job이 쓴다. 상태 잠금과 `plans/` 쓰기를 한다.
  - `dev-infra-apply`: main push에서 plan이 끝난 뒤, Owner 승인 후에만 apply job이 쓴다.
- 신뢰: GitHub OIDC provider(기존 것 재사용), `aud` = `sts.amazonaws.com`, `sub`는 이 저장소의 environment 2개만 허용한다. 와일드카드 없음.
- PR 경로 (AWS 자격 없음)
  - `dev-plan-pr` 환경과 신뢰 항목을 없앴다.
  - `dev-shared-plan.yml`, `dev-platform-plan.yml`에 `pull_request` 트리거가 없다.
  - PR 검증은 `terraform-validate.yml`(fmt, validate, 테스트)만 한다. AWS를 호출하지 않는다.
- 워크플로: AWS를 쓰는 job은 `push` + `refs/heads/main` 조건이 있어야 시작된다. 이 조건은 `test_plan_destroy_gate.py`가 고정한다.
- 부트스트랩: Owner가 승인한 1회 로컬 apply로 역할을 만들고, 출력값 `role_arn`을 `DEV_TERRAFORM_CI_ROLE_ARN`에 넣는다.

## 배경

- 운영 주체가 사실상 1인이다. 역할 3개와 역할별 정책 유지 비용이 얻는 보호보다 크다는 판단으로 2026-12-03에 1개로 합쳤다.
- 그 구조에서 PR job도 같은 관리자 역할을 받았다. 독립 재검수(MAJOR)로 다음 경로가 확인됐다. 같은 저장소에 쓰기 권한이 있는 사람이 브랜치에서 workflow를 바꾸면, PR 실행이 관리자 자격을 얻는다. `dev-infra-apply`의 승인 게이트는 이 경로를 막지 못한다.
- 관리 계정(Organizations management)의 관리자 권한을 승인 없는 경로에 노출하지 않으려고, PR 경로에서 AWS 자격을 완전히 뺐다 (Owner 결정 2026-12-08 C안).

## 트레이드오프

1. **PR에서 AWS plan 미리보기가 없어진다.** 리뷰어는 PR에서 바뀔 AWS 리소스 목록을 볼 수 없다. 변경 확인은 main 병합 후 `dev-plan` job 요약과 apply 승인 화면에서 한다. 즉, AWS 변경의 검토가 병합 뒤로 밀린다.
   - 미리보기가 꼭 필요해지면 읽기 전용 역할을 다시 두는 안을 검토한다. 이 경우 읽기 전용은 IAM 정책으로 강제해야 하고, 워크플로 코드만으로는 안 된다.
2. **가장 큰 남은 위험은 main 병합 경로다.** `dev-plan`은 main 코드를 관리자 자격으로 실행하고, 승인 단계가 없다. 따라서 main에 들어가는 코드가 곧 통제 대상이다. 이 통제는 저장소 밖 Owner 설정에 의존한다.
   - UNKNOWN: `dev-plan` environment의 deployment branch가 `main` 전용인지. 이 PR에서는 environment 설정을 읽을 수 없었다(에이전트 프록시가 차단).
   - 관찰됨(2026-12-08, GitHub API): `protect-main` ruleset은 PR을 요구하지만 **필수 승인 수가 0**이다. 쓰기 권한자가 workflow 변경을 자기 PR로 병합하면, 그 코드가 `dev-plan`에서 승인 없이 관리자 자격으로 돈다.
   - 추천 (Owner 결정): `protect-main`의 필수 승인을 1 이상으로 올리거나, `dev-plan`에 required reviewer를 건다. 둘 중 하나로 이 위험이 닫힌다.
3. **apply 승인 게이트는 apply 실행만 통제한다.** `dev-infra-apply`(main 전용, Owner 승인)와 destroy guard(`plan_destroy_gate.sh`)가 apply를 통제한다. 관리자 자격 노출 자체는 이 게이트가 아니라 PR 경로에서 자격을 주지 않는 것으로 막는다.
4. **이전 기록의 `dev-plan-pr` secret 정리가 필요하다.** 워크플로가 더 이상 읽지 않는다. Owner가 `dev-plan-pr` environment의 tfvars secret 사본을 삭제한다 (수동, UNKNOWN: 현재 존재 여부 미확인).
5. **감사 추적이 약하다.** 역할이 하나라 CloudTrail에서 목적을 역할 이름으로 나눌 수 없다. 모든 `configure-aws-credentials` 단계는 `role-session-name`을 `gha-<run_id>-<run_attempt>-<job 태그>`로 설정한다. job 태그는 `plan-shared`, `plan-platform`, `apply-shared`, `apply-platform` 중 하나다.
   - 미확인: `sub` 클레임이 CloudTrail 이벤트에 그대로 기록되는지는 실제 이벤트로 확인하지 않았다. 확인 전까지 environment 구분은 GitHub 쪽 기록에 의존한다.

## 재검토 조건

아래 중 하나라도 생기면 이 결정을 다시 연다. 기본 방향은 역할 분리 복귀다.

- 협업자(쓰기 권한자)가 Owner 외에 추가될 때
- PROD 계정에 같은 구조를 가져갈 때 (PROD는 이 결정 대상이 아니다. 최소 권한 역할을 먼저 만든다)
- PR에서 AWS plan 미리보기가 필요해질 때 (읽기 전용 역할을 IAM 정책으로 강제해 다시 둔다)
- 감사 요구로 역할별 CloudTrail 구분이 필요해질 때
- `protect-main` 승인 수 또는 `dev-plan` 보호 설정이 위의 추천과 다르게 확인될 때 (main 병합 경로 위험이 열린다)

복귀 방법: 역할을 목적별로 다시 나누고, 각 `sub`를 해당 환경에만 묶고, 변수를 다시 설정한다. 워크플로 테스트(`test_plan_destroy_gate.py`의 RoleSeparationTest)와 신뢰 테스트(`test_bootstrap_policies.py`, `tests/trust.tftest.hcl`)도 함께 바꾼다.
