# 0002. oh-my-ai-fe 브랜치와 배포 정책

- 상태: 승인됨 (Owner, RPL-519 기록으로 개정). 2026-12-15 결정 중 배포 방식만 대체했다(이전안: `main` 변경 시 자동 배포).
- 관련: RPL-499, RPL-519, PR #86 (`environments/dev/github-repo-settings`의 `oh-my-ai-fe` 항목)

## 결정

- `dev`: 통합 브랜치. 기본 브랜치로 두고, 작업 PR과 검수를 받는다.
  - 생성 주체(A안, RPL-499): Owner가 main에서 GitHub UI로 직접 만든다. Terraform은 만들지 않고 기존 브랜치를 import만 한다.
  - 이유: Apply 토큰은 Contents 읽기 권한뿐이라 브랜치 생성(CreateRef)이 불가능하다. App 권한은 늘리지 않는다.
  - 기본 브랜치 전환(main -> dev)은 Terraform이 한다. 실패하면 권한 확대 없이 중단하고 보고한다.
  - 기대 plan: oh-my-ai-fe에 import 2(`github_branch.dev`, `github_branch_default.this`), 변경 1(기본 브랜치 main -> dev), 생성 0, 삭제 0, 다른 13개 저장소 변경 0. 근거: 2026-12-15 state 조회에서 oh-my-ai-fe 주소 0건.
- `main`: Owner가 승격한다. 배포는 versions upload 방식으로 한다.
  - `main` 병합 시 자동으로 빌드하고 Worker 버전만 등록한다. 운영 반영은 하지 않는다.
  - 운영 반영은 Owner 승인 후 지정한 Version ID를 승격하는 방식으로만 한다.
- Cloudflare Production branch는 `main`으로 유지한다.
- Preview Builds와 Version URL은 OFF다.
- Web Analytics는 개인정보 고지 정비 전까지 OFF다.
- Private 무료 플랜이라 GitHub 서버 측 보호 규칙을 쓸 수 없다. 직접 push와 main 병합을 서버가 막지 못한다(MAJOR 위험 유지). 하네스 가드는 서버 보호와 같지 않다. 완화는 절차다(Owner 승격, 승인된 Version ID 지정).

## 재검토 조건

- 저장소가 공개되거나 플랜이 올라가 ruleset을 쓸 수 있게 되면 서버 보호를 다시 정한다.
- 쓰기 권한자가 Owner 외에 추가되면 main 승격 절차를 다시 검토한다.
