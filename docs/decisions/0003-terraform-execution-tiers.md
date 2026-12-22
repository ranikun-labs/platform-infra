# 0003. Terraform 실행 계층 — Plan 자동, 저위험 DEV 자동 Apply, 고위험 Owner 승인 1회 후 CI 실행 (RPL-473, RPL-499)

- 상태: Proposed. Owner가 방향을 2026-12-21에 승인했다. 세부 구현은 후속 PR에서 한다.
- 관련: RPL-473, RPL-499, 0001 (DEV CI 역할·PR 자격 제거), 0002 (oh-my-ai-fe 브랜치 정책), DEC-085, RPL-400
- 적용 범위: DEV 계정 Terraform과 이 저장소의 GitHub·Cloudflare 설정. PROD 계정은 이 문서의 자동 Apply 대상이 아니다. PROD 변경은 계속 Owner 승인 경계 안에 둔다.

## 결론

- Plan은 자동으로 돈다. 자격은 `main` push(dev 전환 뒤에는 `dev` push 포함)에서만 받는다. PR에는 자격을 주지 않는다 (0001 유지). PR 단계는 자격 없는 fmt, validate, test만 한다.
- PR에 자격을 주는 안은 0001을 고치는 별도 Owner 결정이다. 이 문서는 그 안을 채택하지 않는다.
- 사전에 허용 목록에 든 저위험 DEV 변경은 CI 검증 뒤 Owner 클릭 없이 자동 Apply한다. 단, 이 자동 Apply는 서버 강제 게이트(결정 2)와 전용 역할(결정 2)이 갖춰진 뒤에만 켠다.
- 고위험 변경은 Owner 승인 1회(GitHub environment required reviewer) 뒤 CI가 Apply한다.
- 모든 Apply는 검토된 plan의 digest를 검증한 뒤에만 실행하고, 실행 뒤 실제 상태를 사후 검증한다.
- AI는 승인 버튼을 누르지 않는다. 배포·승인 권한도 갖지 않는다. 승인자와 실행자는 서로 다른 주체다.
- 분류가 실패하거나 애매하면 고위험으로 본다(fail closed).
- 이 문서는 방향만 정한다. 워크플로·분류기·권한 변경은 아래 "후속 PR" 단계별로 따로 연다.

## 배경: 지금 무엇이 되어 있고 무엇이 안 되어 있는가

확인 방식: 이 저장소의 파일과 `grep`, 그리고 원격 브랜치 목록(`git ls-remote --heads`)으로 확인했다. GitHub 설정과 권한은 이 작업에서 읽거나 쓰지 않았다. 표의 "UNKNOWN"은 저장소 밖 설정이라 이번에 확인하지 못한 항목이다.

| 항목 | 상태 | 근거 |
|---|---|---|
| 플랫폼·공유 Plan은 `main` push에서 돈다. 읽기 자격의 plan job이 끝난 뒤 `dev-terraform-apply.yml`을 호출한다 | 확인됨 | `dev-platform-plan.yml`, `dev-shared-plan.yml`의 `uses: ./.github/workflows/dev-terraform-apply.yml` |
| Apply 본체 `dev-terraform-apply.yml`은 `workflow_call` 전용이다. 실행 environment는 `dev-infra-apply`다 | 확인됨 | `dev-terraform-apply.yml`의 `on: workflow_call`, 주석 "Main push only" |
| `dev-infra-apply`에 required reviewer가 실제로 걸려 있는지 | UNKNOWN | 저장소 파일로는 알 수 없다 (환경 설정은 저장소 밖) |
| PR 경로는 AWS 자격을 받지 않는다 | 확인됨 | 0001 (2026-12-08 C안). `terraform-validate.yml`은 AWS를 부르지 않는다 |
| GitHub 설정 Plan은 `workflow_dispatch`(main 전용)에서만 environment `dev-github-settings`를 쓴다. `pull_request` 트리거는 `validate` job만 돈다 (environment 없음) | 확인됨 (구조) | `dev-github-settings-plan.yml`: `pull_request` 트리거와 `validate` job, `plan` job의 `if`에 `workflow_dispatch`와 `main` 조건 |
| `protect-main` ruleset의 필수 승인 수 | 0 (관찰, 2026-12-08) | 0001 기록. 이번에 다시 조회하지 않았다 |
| 관리 대상 저장소 목록 | 14개 항목 | `environments/dev/github-repo-settings/variables.tf`. 기본 브랜치 dev 5개, main 8개, master 1개. platform-infra 자신은 이 목록 밖이다 |
| Cloudflare provider 리소스 | 0개 | `cloudflare_*` 리소스·provider 선언 없음 (`grep`). `gateway-quick-tunnel-rules`의 `trycloudflare` 문자열은 컨테이너 이름 검사용이며 Cloudflare 리소스가 아니다 |
| carelog·finance·ecs-wake·finance-bootstrap·release-boundaries·platform-infra-self root의 CI 경로 | 전수 확인 안 함 (UNKNOWN) | 이번 작업은 워크플로 구조만 훑었다. `dev-ecs-release.yml`은 `workflow_call` 전용이며 호출자는 확인 안 했다 |

현재 구조의 남은 위험 두 가지:

1. `main`에 들어간 코드가 곧 Plan·Apply 실행 코드다. `protect-main`의 승인 수가 0이면, 쓰기 권한자가 workflow를 바꾼 PR을 혼자 병합해 자격을 얻을 수 있다. 0001이 이미 지적한 경로다.
2. Apply 승인 게이트는 environment reviewer 설정에 의존한다. 그 설정은 저장소 파일로 검증되지 않는다.

## 세 가지 제약 구분

서로 다른 원인이라 해결 주체도 다르다. 위임이나 코드로 풀리는 것과 아닌 것을 나눈다.

| 제약 | 증상 | 해결 주체 | 위임으로 풀리나 |
|---|---|---|---|
| GitHub 플랜 제한 | 무료 플랜 private 저장소에서 rulesets API가 403 "Upgrade to GitHub Pro"를 준다. 서버 측 보호 규칙을 못 쓴다 | Owner (플랜 또는 공개 전환) | 아니다. 코드·문서로 우회할 수 없다. 0002에 기록한 대로 private 무료 저장소는 서버 보호가 없다 |
| 인증 권한 제한 | 클라우드 세션 토큰은 저장소 범위다. 조직·environment 관리 경로를 쓸 수 없다 | 운영 세션 (Owner) | 아니다. 토큰 범위를 넓히지 않는다 |
| Claude 세션 프록시 제한 | 세션은 `repos/ranikun-labs/platform-infra` 권한이 `admin: true`로 보이지만, environments 경로는 프록시가 막는다 | Claude 프록시 정책 | 아니다. 권한 표시와 실제 허용이 다르다는 점을 전제로 둔다 |
| Claude GitHub App 설치 권한 | Administration write 유무 UNKNOWN. Deployments write 유무도 UNKNOWN | Owner (조직 설정에서 확인) | 해당 없음. 결정 5를 따른다 |

이번 작업에서 쓰기 엔드포인트는 시험하지 않았다. 설치 권한 확인도 Owner가 조직 설정 화면에서 한다.

## 결정

### 1. Plan (자동, 읽기 전용, 자격은 base 브랜치 push에서만)

- 트리거: `main` push(dev 전환 뒤에는 `dev` push 포함). 기존 `dev-shared-plan.yml`, `dev-platform-plan.yml`의 push 구조를 따른다.
- PR 트리거: 자격 없는 `terraform-validate.yml`(fmt, validate, 테스트)만 돈다. Plan은 PR에서 돌지 않는다.
- PR에 자격을 주지 않는 이유: PR 브랜치의 workflow를 쓰기 권한자가 바꾸면 그 workflow가 자격을 받는다. OIDC 신뢰는 environment 기준이라 PR 참조(ref)로 막을 수 없다. 이 경로는 0001의 C안이 이미 닫았다.
- 자격: 읽기 전용 역할만 쓴다. 이 역할은 reviewer 없는 reader environment에 묶고, 그 environment의 배포 브랜치는 `main`(과 전환 뒤 `dev`)으로 제한한다. 배포 브랜치 제한은 필수다. 이 제한이 없으면 PR 참조가 environment를 쓸 수 있다.
- 결과: plan 파일(binary)과 JSON, 그리고 각 파일의 sha256 digest를 아티팩트로 남긴다.
- 읽기 역할의 한계: 읽기 역할은 state를 읽는다. 따라서 state가 곧 노출면이다. state 안에 Secret 원문이 없어야 한다 (결정 9).
- PR 자격 안: 0001을 고치는 별도 Owner 결정으로만 남긴다. 이 문서는 채택하지 않는다.

### 2. 저위험 DEV 자동 Apply (서버 강제 게이트 뒤에서만)

자동 Apply는 아래 4가지 선행 조건을 모두 만족할 때만 켠다. 하나라도 빠지면 자동 Apply는 꺼진 상태다.

선행 조건 (활성화 전 충족 필수):

- (a) 전용 OIDC 역할: 자동 Apply 전용 역할을 따로 만든다. IAM 정책이 허용 목록의 동작만 허용하고, 아래 동작은 명시적으로 거부한다.
  - `iam:*`, 삭제 계열(`Delete*`, `Remove*`, `Terminate*`), 네트워크 변경(VPC, 서브넷, 보안 그룹, 라우트, 로드 밸런서 리스너), Secret 동작(Secrets Manager·SSM SecureString의 쓰기·읽기 값, KMS 키 정책).
  - 이 역할의 신뢰는 environment `dev-auto-apply`의 `sub`에만 묶는다.
- (b) 배포 브랜치 제한: `dev-auto-apply` environment의 배포 브랜치는 `main` 전용이다. reviewer는 없다.
- (c) 서버 강제 게이트: 아래 중 하나 이상이 GitHub 서버 설정으로 강제되어야 한다. 이 문서는 서버 설정을 AI가 바꾸지 않는다. Owner가 운영 세션에서 바꾼다.
  - `protect-main`의 필수 승인 수 1 이상, 또는
  - `.github/`, `scripts/`, 분류기, 허용 목록 경로에 대한 CODEOWNERS(Owner) + code owner 리뷰 필수.
  - 플랜 제한으로 서버 강제가 안 되는 저장소(0002의 private 무료 저장소)는 자동 Apply 대상에서 뺀다.
- (d) 변경 감지: Apply job이 마지막 승인 Apply 커밋 이후 `.github/`, `scripts/`, 분류기, 허용 목록이 바뀌었는지 확인한다. 바뀌었으면 자동 Apply를 차단하고 고위험 경로로 보낸다. 출력만 하는 것은 차단이 아니므로 허용하지 않는다.

조건 (Apply 한 번마다):

- 변경 파일 전부가 허용 목록(allowlist)에 있다.
- Plan 결과가 허용 목록 안의 종류만 바꾼다 (생성·수정, 삭제 0).
- CI 검증(fmt, validate, 테스트, Plan 요약 검사)이 같은 HEAD에서 모두 성공했다.
- 실행: 검증된 plan의 digest를 확인한 뒤 자동 Apply. Owner 클릭은 없다.

기타:

- 허용 목록과 분류기 자체의 변경은 항상 고위험이다 (결정 3).
- 허용 목록 예시(초안): 태그·설명 같은 메타데이터 수정, 이미 관리 중인 설정 값의 정의된 범위 내 변경. 구체 목록은 자동 Apply PR에서 정한다.

### 3. 고위험 변경 — Owner 승인 1회 후 CI 실행

고위험 목록 (RPL-473 Owner 결정 기준):

- 운영 배포·운영 설정 (PROD 포함)
- 권한 인프라 변경: IAM, OIDC 신뢰, GitHub 관리 설정(관리자 권한이 필요한 것)
- 네트워크 변경
- Secret 관련 변경 (이름·ARN 참조 포함)
- 리소스 삭제 또는 교체 (replace)
- 규칙 변경: 보호 규칙 파일, 필수 체크 약화

분류 규칙:

- 분류 실패, 판단 불가, 여러 종류가 섞인 변경은 고위험이다 (fail closed).
- 분류기·허용 목록을 바꾸는 PR은 항상 고위험이다.
- 고위험은 Owner가 environment reviewer(`dev-infra-apply`)로 1회 승인한다. 승인 뒤 CI가 Apply를 실행한다. AI는 승인하지 않는다.

### 4. 검토된 plan만 적용

- 승인 또는 자동 Apply는 plan digest에 묶인다. Apply job은 실행 직전 plan 파일과 JSON의 sha256을 다시 계산해 기록된 값과 비교한다. 다르면 중단한다.
- stale plan 방지: plan에 state의 serial·lineage를 기록한다. Apply 시점의 state가 다르면 거부하고 재 plan을 요구한다.
- 사후 검증: Apply 뒤 (a) 같은 root를 다시 plan해 변경 0 (exit code 0)을 확인하고, (b) 바뀐 리소스 종류마다 읽기 API로 실제 값을 확인한다 (예: `default_branch`, ruleset 존재).
- 사후 검증이 실패하면 자동으로 되돌리지 않는다. 실패 상태를 기록하고 Owner에게 보고한다.

### 5. 주체 분리 (AI 권한 없음)

- AI(Claude 세션)는 environment 승인, 배포 실행, 보호 규칙 변경 권한을 갖지 않는다.
- 승인자(Owner 계정)와 실행자(CI 역할)는 다른 주체다.
- Claude GitHub App 권한 구분:
  - Administration write가 있으면 제거한다. 이 권한은 environment reviewer, 배포 브랜치 정책, ruleset 변경을 가능하게 하므로 가장 큰 우회 경로다.
  - Deployments write는 별도로 본다. custom deployment protection rule을 승인할 가능성이 있다. 가능 여부는 UNKNOWN이며, Owner가 확인한다. 가능하면 제거한다.
- 관리 계정(Organizations management)의 권한은 승인 없는 경로에 노출하지 않는다 (0001 C안 유지).

### 6. 워크플로 변경을 통한 승인 우회 차단

문제: `protect-main`은 PR을 요구하지만 승인 수가 0이다. 병합된 workflow 변경은 자격을 가진 job이 무엇을 하는지 바꿀 수 있다.

완화 (후속 PR에서 구현):

- 자격을 받는 job은 base 브랜치(`main`)의 workflow에만 둔다. 보호된 environment와 배포 브랜치 제한을 함께 건다.
- 다음 경로는 보호 규칙 파일로 지정한다: `.github/workflows/`, `.github/actions/`, `.github/scripts/`, `scripts/dev-terraform/`, 분류기와 허용 목록. 이 경로를 건드린 PR은 Owner 확인 뒤에만 병합한다.
- oh-my-ai 쪽 `config/review-policy.json`에도 같은 보호 목록을 맞춘다 (oh-my-ai 후속 PR, 이 저장소 밖).
- `.github/`, `scripts/`, 분류기, 허용 목록이 마지막 승인 Apply 이후 바뀌었으면 자동 Apply를 차단하고 고위험 경로로 보낸다. 이것은 추천이 아니라 필수다 (결정 2의 (d)).
- 분류기·허용 목록의 변경은 항상 고위험이다 (결정 3과 같은 규칙).
- 서버 강제 게이트 (결정 2의 (c))가 없으면 이 완화는 코드만으로 우회될 수 있다. 그래서 게이트가 먼저다.

### 7. 신뢰 루트 3개 — 영구 Owner 로컬 실행을 전제하지 않는다 (후속 단계)

대상: `platform-infra-self`, `github-terraform-apply`, `release-boundaries`.

이 셋은 Terraform이 자기 자신의 보호 설정을 바꾸는 루트다. 이 설계에서는 다음 원칙을 적용한다.

- 자동 Apply 대상이 아니다. 항상 고위험이다.
- 독립된 승인·실행 경계를 가진 CI 경로로 옮긴다. 조건은 다음과 같다.
  - 별도 GitHub App을 platform-infra에만 설치한다.
  - 별도 environment에 Owner reviewer를 걸고, 관리자 우회(admin bypass)를 끈다.
  - 별도 OIDC 역할을 쓴다. 역할은 이 environment의 `sub`에만 묶는다.
- 순환 위험: CI가 자기 보호 설정을 바꾸면 승인 경계도 바뀐다. 완화: 이 루트의 보호 설정은 별도 루트에서만 바꾸고, 그 루트의 변경도 Owner 승인을 받는다.
- 이 경로는 7단계(후순위)에서 연다. 1~6단계는 이 경로 없이 진행한다.

### 8. GitHub 자격 두 App 분리

- `settings-reader`: 읽기 권한만. Plan environment에 reviewer는 걸지 않는다. 대신 배포 브랜치를 `main`으로 제한한다 (필수).
- `settings-writer`: Administration 쓰기. Apply environment에 Owner reviewer를 건다.
- 키는 environment secret으로만 둔다. 설치 토큰은 실행마다 짧게 발급한다.
- `github_actions_secret` 리소스는 쓰지 않는다. 값이 평문으로 state에 남는다.

### 9. Track C 표준 — 저장소와 배포 규칙

- 목표: 대상 저장소를 `dev`(통합)·`main`(출시) 두 브랜치로 통일한다.
- 충돌 (CONFLICTED, Owner 결정 필요): 이 목표와 RPL-499 Owner 결정(2026-12-11)이 충돌한다.
  - RPL-499 결정(`variables.tf`의 문서·아키텍처 저장소 항목 주석, 118행·156행): 문서·아키텍처 저장소와 `react-product-foundation`은 `main` 단일 흐름으로 둔다.
  - 2026-12-21 Owner 지시: 모든 대상 저장소 dev/main 통일.
  - 이 문서는 임의로 한쪽을 고르지 않는다. Owner가 대상 저장소별로 정한다.
- 현재 현황 (`variables.tf` 기준):
  - 기본 브랜치 `main` 8개 (platform-infra 제외), `dev` 5개, `master` 1개(finance-harness-fe).
  - `main` 브랜치 부재 (2026-12-21 `git ls-remote --heads` 관측, 파일 근거 아님): carelog-be, finance-harness-fe. 두 저장소 모두 `dev` 브랜치는 원격에 있다.
- `dev` 병합 시 DEV 자동 배포. DEV 자동 배포는 DEV 승인과 분리되어 있다 (dev 병합은 PROD 적용 승인이 아니다). 대상 저장소별 현황은 UNKNOWN이다.
- `main`은 정식 출시·PROD 경계로 유지한다.
- Cloudflare: Pages/Workers 프로젝트의 production 브랜치를 `main`으로 둘지는 결정 9의 충돌 결과에 따른다. FE 저장소의 production 브랜치와 `dev` 역할이 충돌하지 않게 정리한다 (0002의 oh-my-ai-fe 정책 참조).
- Terraform 범위는 AWS만이 아니다. GitHub(기본 브랜치, dev/main 브랜치, rulesets, environments와 배포 브랜치 정책, Actions 권한·변수, environment reviewer)와 Cloudflare(Workers/Pages 프로젝트, production·preview 브랜치, routes, custom domain, DNS 레코드(ACM 검증 CNAME 포함), Tunnel과 ingress)를 포함한다.
- Cloudflare provider는 `cloudflare/cloudflare`를 쓴다. API 토큰은 환경변수로만 주고 state에 쓰지 않는다.
- 공통 모듈:
  - `modules/github-repo-settings` (이미 있음): 저장소 표준 설정.
  - `modules/service-delivery` (신규 제안): 저장소 표준 + environments + DEV 배포 역할. 새 서비스가 같은 정책을 재사용한다.
  - `modules/cloudflare-frontend` (신규 제안): Pages/Workers 프로젝트와 도메인.
- Secret 원칙: Terraform에는 Secret 이름과 ARN만 둔다. 원문은 넣지 않는다. state에 Secret 원문이 있으면 Apply 전에 막는 검사를 둔다.

## 실패 모드와 대응

| 실패 모드 | 영향 | 대응 |
|---|---|---|
| 토큰 유출 | 읽기 또는 쓰기 자격이 밖으로 나간다 | 두 App 분리, 설치 토큰 단기 발급, 키는 environment secret만, 로그 마스킹 검사 |
| Plan과 Apply 사이 드리프트 | 검토한 내용과 실제 Apply가 다르다 | digest 검증, state serial 검사, Apply 뒤 재 plan (변경 0) |
| 오래된 plan | 다른 사람의 변경을 덮어쓴다 | state serial·lineage 불일치 시 거부 |
| DEV·main 동시 Apply, state 흔들림 | 같은 state를 두 브랜치가 번갈아 바꾼다 | root 단위 concurrency 그룹, state lock, 브랜치별 state 분리 |
| 오분류 (저위험으로 잘못 판정) | 고위험 변경이 승인 없이 Apply된다 | fail closed, 분류기 변경은 고위험, 허용 목록은 보호 규칙 파일, 전용 역할의 IAM 거부 목록이 2차 방어 |
| workflow 변경으로 승인 우회 | 병합된 코드가 자격을 얻는다 | 서버 강제 게이트 (결정 2의 (c)) 선행, base 워크플로만 자격 (결정 6), `.github/` 변경 감지 차단 (결정 2의 (d)) |
| Secret이 state에 기록 | state 읽기 권한자가 Secret을 본다 | `github_actions_secret` 금지, Secret 원문 검사 |
| 사후 검증 실패 | 실제 상태가 의도와 다르다 | 자동 되돌리기 없음, 실패를 기록하고 Owner에게 보고 |

## 롤백

- 자동 Apply 중단: `dev-auto-apply` environment의 배포 브랜치 정책을 비우거나 자동 Apply 워크플로의 호출 조건을 끈다. 이는 Owner 운영 세션에서 한다. 필수 체크 워크플로를 끄는 것은 보호 규칙 약화라서 Owner 확인 대상이다.
- 고위험 경로 중단: `dev-infra-apply`의 배포 브랜치 정책을 좁히거나 reviewer를 되돌린다 (Owner 운영 세션에서 한다).
- 분류기 오판 발견: 허용 목록에서 해당 항목을 빼는 PR을 올린다. 분류기 변경이므로 고위험으로 처리한다.
- 적용된 Terraform 변경의 되돌리기: 이전 커밋의 plan을 새로 만들고 승인 경로로 적용한다. 자동 되돌리기는 하지 않는다.

## 후속 PR (단계별, 순서 고정)

자동 Apply 활성화(단계 3)는 단계 1·2 뒤에만 한다. 단계 번호는 본문 결정과 같다.

| 단계 | PR 목적 | 위험 등급 | 결정자 |
|---|---|---|---|
| 1 | 서버 강제 게이트 (`protect-main` 필수 승인 1 이상 또는 보호 경로 CODEOWNERS) + 보호 경로 등록 (이 저장소, oh-my-ai `config/review-policy.json`) | 보호 규칙 파일: Owner 확인. 게이트 변경: 독립 검수 반복 | Owner |
| 2 | IAM 역할 분리: 자동 Apply 전용 역할 (허용 목록 + 명시 거부), 읽기 역할, 쓰기 역할. 운영 세션에서만 적용 | 고위험 (권한 인프라) | Owner (DEC-085) |
| 3 | 분류기, 허용 목록, 자동 Apply 워크플로 (DEV만). 활성화는 1·2 완료 후 | 게이트 변경: 독립 검수 반복, 보호 규칙 파일 포함 | Owner |
| 4 | reader environment로 Plan 실행 (main·dev push만, reviewer 없음, 배포 브랜치 제한) | 자격 변경: 고위험 | Owner (운영 세션) |
| 5 | carelog·finance CI 경로 (root 단위 Plan·Apply) | 고위험 (배포 경로) | Owner |
| 6 | Cloudflare root (provider, 토큰은 환경변수). 결정 9 충돌 해소 뒤 | 고위험 (DNS·도메인) | Owner |
| 7 | 신뢰 루트(`platform-infra-self`, `github-terraform-apply`, `release-boundaries`) CI 경로 | 항상 고위험, 독립 App·environment·역할 | Owner (후순위) |

별도 항목 (이 표 밖): PR에 자격을 주는 안은 0001 개정이 필요한 별도 Owner 결정이다. 이 표에 넣지 않는다.

각 단계 PR 본문에는 목적, 위험 등급, 결정자, 롤백 방법을 적는다.

## 미확인 (UNKNOWN)

- `dev-infra-apply`, `dev-plan`, `dev-github-settings` environment의 reviewer와 배포 브랜치 실제 값.
- `protect-main` 승인 수 (2026-12-08 관찰 이후 재조회하지 않음).
- Claude GitHub App의 설치 권한 (Administration write, Deployments write 각각).
- 저장소별 공개 여부와 플랜 (저장소 목록 중 공개 저장소 범위).
- carelog·finance·ecs-wake·finance-bootstrap·release-boundaries·platform-infra-self의 CI 호출 경로 전수.
- 각 저장소의 `dev` 병합 자동 배포 현황 (이번 작업은 이 저장소 파일과 원격 브랜치 목록만 봤다).
- 결정 9의 `main`/`dev` 충돌 해소 방식 (Owner 결정 대기).

## 이번 작업에서 실행하지 않은 것

- `terraform plan`, `terraform apply`: NOT_RUN (이 문서 작업은 코드 변경이 없다).
- GitHub 설정·environment·권한 쓰기 엔드포인트 시험: NOT_RUN (쓰기 엔드포인트 시험 금지).
- 마크다운 lint: NOT_RUN (저장소에 docs lint 설정·Makefile 대상이 없다. 공백 검사 `git diff --check`만 수행한다).

## 재검토 조건

- 저장소가 공개되거나 플랜이 올라가 rulesets를 쓸 수 있게 되면 서버 보호를 다시 정한다.
- 쓰기 권한자가 Owner 외에 추가되면 결정 5·6을 다시 본다.
- PR에 자격을 주는 안이 Owner 결정으로 나오면 0001을 개정하고 이 문서의 결정 1을 다시 쓴다.
- PROD 계정에 같은 구조를 가져갈 때는 이 문서 범위 밖이다. 새 결정 기록을 만든다.
