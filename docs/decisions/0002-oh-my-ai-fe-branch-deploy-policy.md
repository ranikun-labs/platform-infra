# 0002. oh-my-ai-fe 브랜치와 배포 정책

- 상태: 승인됨 (Owner, 2026-12-15, RPL-499)
- 관련: RPL-499, PR #86 (`environments/dev/github-repo-settings`의 `oh-my-ai-fe` 항목)
- 근거: Order 전달 Owner 결정 2026-12-15

## 결정

- `dev`: 통합 브랜치. 기본 브랜치로 두고, 작업 PR과 검수를 받는다.
- `main`: Owner가 승격한다. `main`이 바뀌면 Cloudflare Workers가 자동 배포한다(Production branch `main`, Preview Builds OFF).
- `versions upload` 수동 승격은 도입하지 않는다.

## 배경

- 이 저장소는 Private 무료 요금제라 GitHub 서버 측 보호 규칙(ruleset)을 쓸 수 없다. 직접 push와 main 병합을 서버가 막지 못한다(MAJOR 위험 유지).
- 하네스 가드(훅·스킬 규칙)는 서버 보호와 같지 않다. 완화는 절차다: main 승격은 Owner가 확인하고, Preview 배포를 끈다.

## 재검토 조건

- 저장소가 공개되거나 플랜이 올라가 ruleset을 쓸 수 있게 되면 서버 보호를 다시 정한다.
- 쓰기 권한자가 Owner 외에 추가되면 main 승격 절차를 다시 검토한다.
