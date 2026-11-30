# 서울 DEV Gate B 준비 — 인계 기록

목적: Gate B(실제 apply·롤아웃) 전에 막혀 있던 결함을 코드로 막고, 실제 적용용 plan에 필요한 입력 계약과 안전한 실행·롤백 순서를 확정해 Normal Main이 바로 이어받게 한다.
공개 저장소이므로 보호 tfvars·State·Plan 원문·Secret·계정/리소스 ID는 싣지 않는다. 원본 근거는 Owner 비공개 보관소에 있다.

하지 않은 것: Source Merge, Terraform apply, Migration, 서비스 배포, 자동 CD ON.

## 1. 후보

- 이 PR(#16)은 #15 위에 쌓인 Draft PR이다. 병합 순서: #15 → #16.
- 고정 SHA는 PR 페이지의 head를 기준으로 하며, 독립 검수는 3회(0079f26 전체 → 3937a02 delta → b6e5ea9 delta) 수행했다. 최종 판정: 차단 0.
- 사전 검증용 plan(재구성·합성 입력)은 참고 근거일 뿐 적용 승인 근거가 아니다. 합성 Finance 입력 plan은 근거에서 제외한다.

## 2. 이 PR로 닫은 차단

| 항목 | 조치 |
|---|---|
| Gateway 롤백 시 Quick Tunnel 재노출 | release 워크플로가 현재·후보 TD를 컨테이너 단위로 검사해 Quick Tunnel이면 등록·롤백 거부. Terraform 입력도 같은 규칙. 런북: 라이브 `:1`~`:3` 롤백 금지, quick-free baseline COMPLETED 전 gateway release 금지 |
| Finance 태스크 외부 경로 | NAT·Endpoint 없는 기존 DEV 방식(public subnet + public IP)을 필수 입력으로 강제. 비용 리소스 추가 없음 |
| Core 롤백 | core:2는 실행 정책 변경 후 기동 불가 → 롤백 금지, 호환 대상 core:3 또는 IaC baseline |
| `scripts/dev-terraform` macOS | `chmod --`, `sha256sum`, bash 4 문법 제거. Linux 동작 동일 |
| Lock | provider 버전 유지, constraints를 versions.tf와 정렬, linux/darwin/windows 해시 |
| DB·TLS·IAM | Carelog verify-full 옵션(기본 off)과 Aurora force_ssl(기본 off, 별도 파라미터 그룹) 분리. Finance 역할 boundary·trust 조건 필수, DB 관리자/RDS master Secret 참조 거부 |

남은 경미 사항(후속): cloudflared 사이드카 entryPoint 셸 래퍼·공백 포함 단일 인자·소문자 env 이름 우회. entryPoint 금지와 비앵커 정규식으로 보강 권장.

## 3. 실제 적용용 plan 입력 계약

적용용 plan은 실제 보호 tfvars 없이는 BLOCKED다. 추정·예제·재구성 입력으로 승격하지 않는다.

- 루트별 보호 파일: `environments/dev/{platform,carelog,finance}/dev-live-preserve.auto.tfvars` (회사 Windows 보관).
- 반드시 확인할 함정 값:
  - platform `name_prefix`는 라이브 이름 기준, `enable_alb=false`, Cloud Map custom health check `false`.
  - carelog `service_name_override`는 라이브 서비스명. 빠지면 서비스·Cloud Map·SG·IAM 10건 교체.
  - carelog `core_claims` SG 규칙 입력 유지(빠지면 삭제).
  - finance `preserve`(public IP true, boundary 2개, source 조건 true) — 이 PR 이후 필수.
  - finance env·secret 매핑, health check(합성 `exit 0` 금지).
- 이미지: Core·Finance·trust-init digest는 Owner 지정값. Core 입력을 라이브 digest에서 지정값으로 교체해야 한다. trust-init은 발행 run 근거 미확인. Gateway·cloudflared는 라이브 고정 digest, Carelog는 승인된 후보 digest 확정 필요. `latest` 금지.
- 실행 역할: plan은 OIDC 전용 최소 권한 plan 역할로 CI에서 실행(로컬 SSO는 assume 불가). apply 역할은 현재 없음 → 신규 생성 승인 필요. 관리자 SSO를 운영 실행 역할로 쓰지 않는다.
- release-root·OIDC: 라이브 trust는 #7의 불변 subject 형식과 일치 → release-root apply는 #7 병합 후에만.
- State 잠금: S3 native lockfile. 사전 검증 실행에서 획득·해제 정상, 잔여 lock 없음.

## 4. Gate B 실행·전환·롤백 순서

각 단계는 Owner 승인 후 진행한다.

1. 준비: #15 → #16 병합 승인, apply 역할 생성, 보호 tfvars 갱신(finance `preserve` 포함), Finance boundary 정책 2개 생성(현재 없음).
2. digest 확정(Core·Finance·trust-init·Gateway·cloudflared·Carelog).
3. Aurora 수동 스냅샷 생성·available 확인. auto-pause로 최신 복원 시점이 멈춰 있을 수 있음.
4. Platform apply(적용용 plan SHA-256 확인 후).
5. Carelog apply.
6. Finance apply — `desired_count=0`으로 생성.
7. Shared Aurora ingress: 실제 Finance SG로 별도 plan. 입력은 기존 키를 포함한 전체 맵(일부만 넣으면 기존 규칙 삭제), `workflow_dispatch` + NAT 비활성으로만 실행. 기대 결과는 finance 규칙 생성 1건.
8. 연결 검증: desired 0 유지 one-off task + 로그 확인(ECS Exec 미활성).
9. DB Migration(스냅샷 선행), 이후 Finance 기동.
10. Gateway 전환: desired 0에서 quick-free 새 revision 반영 → deployment 1개·새 TD·COMPLETED·desired 0 확인 → scale. 실패 시 재시도하지 말고 원인 확인 후 desired 0 복귀.

롤백: gateway는 quick-free revision으로만, core는 core:3 또는 baseline으로만, force_ssl은 기본 파라미터 그룹 재지정 후 그룹 삭제(maintenance window 지연 가능).

## 5. 현재 라이브 (읽기 전용 조회)

core `:3`, gateway `:3`(Quick Tunnel 포함), carelog `:6`. 세 서비스 모두 desired 0 / running 0, deployment 1개.

## 6. 미검증

desired 0 배포 COMPLETED 동작, 실제 적용용 plan, core·carelog DB 관리자 계정 전환(DB 수동 작업), Core·Finance verify-full 근거 문서, trust-init 발행 근거.
