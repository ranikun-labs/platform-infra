# 서울 DEV Gate B 준비 — 인계 기록 (갱신: PR #16 최종 라운드)

목적: Gate B(실제 apply·롤아웃) 전에 막혀 있던 결함을 코드로 막고, 적용용 plan의 입력 계약과 안전한 실행·롤백 순서를 Normal Main이 이어받게 한다.
공개 저장소이므로 계정 ID, ARN, 이미지 digest, 보호 tfvars, state, plan 원문, Secret 값은 싣지 않는다. 원본 근거는 Owner 비공개 보관소에 있다.

하지 않은 것: Source Merge, Terraform apply, IAM 정책·역할 생성, DB migration, 서비스 배포, 자동 CD ON, AWS 쓰기.

## 1. 이번 라운드 결과

- **Quick Tunnel 판정:** 컨테이너 단위 구조 규칙 하나를 Terraform 모듈(`modules/gateway-quick-tunnel-rules`)과 release 워크플로 jq 가드가 같이 쓴다. 공통 픽스처 32건(placeholder)을 Terraform matrix test와 Python/jq 동등성 테스트가 같이 읽는다. 규칙은 secret 이름 포함 deny, TUNNEL_TOKEN 정확 일치, 앱을 뺀 모든 sidecar에 적용하는 allow-list(cloudflared 명명 tunnel 형식만, 허용 옵션 3개)다.
- **Finance 권한 경계와 apply 역할:** `environments/dev/finance-bootstrap` 루트로 분리했다. 기본 `enabled = false`이며 관리자가 1회 apply한다. 이 루트가 경계 3개, Finance 실행·태스크 역할(trust 포함), apply 역할을 만든다. `dev/finance` 루트는 역할을 입력 ARN으로만 참조하고 inline 정책만 붙인다. apply 역할에는 역할 생성·삭제·trust 변경·경계 변경이 명시적으로 Deny된다.
- **IAM 상한:** 관리형 경계는 서비스 단위 상한, 정확한 권한은 apply 역할 inline 정책이다. 테스트가 크기 한도와 경계의 포함 관계(액션·리소스 단위)를 검사한다.
- **Owner 태그:** `modules/finance-naming` 하나가 서비스 이름과 Owner 태그를 정의하고, Finance 루트와 bootstrap 루트가 둘 다 이 모듈을 쓴다.
- **검증:** 각 루트 `terraform test`와 Python 계약 테스트(platform job에서 실행)를 CI에 연결했다.

### 정책 크기 (공백 제외 글자 수, 렌더링 실측)

| 문서 | 글자 수 | 한도 | 여유 |
|---|---|---|---|
| apply 관리형 경계 | 4,333 | 6,144 | 1,811 |
| apply 역할 inline 허용 목록 | 6,868 | 10,240 (역할 inline 합계) | 3,372 |
| 실행 경계 | 816 | 6,144 | 5,328 |
| 태스크 경계 | 100 | 6,144 | 6,044 |

## 2. IAM 조건으로 막을 수 없는 잔여 (enable 전 확인 필요)

- **ECS serviceRegistries·loadBalancers 하이재킹:** Finance 서비스가 다른 서비스의 Cloud Map 등록이나 target group을 지정하는 것을 IAM 조건 키로 막을 수 없다. 등록은 service-linked role이 하므로 caller의 태그 조건이 적용되지 않을 수 있다. 대응: enable 직후 dev에서 다른 서비스 registry를 지정한 요청이 거부되는지 한 번 시도해 확인하고, EventBridge로 CreateService/UpdateService를 탐지한다.
- **CreateRole trust 내용:** 역할 생성 권한은 bootstrap(관리자)에만 있으므로 apply 경로에서는 trust를 바꿀 수 없다. trust 문서는 코드에 고정되어 있고, 변경은 PR과 관리자 apply로만 들어온다.
- **Cloud Map 서비스 ID 한정:** 정책 시점에 서비스 ID를 알 수 없어서 update·delete는 Owner 태그 조건으로 한정한다. 태그가 실제로 붙는지는 첫 plan에서 확인한다.
- **simulator 증거:** `simulate-custom-policy`와 `accessanalyzer validate-policy` 결과는 아직 없다. 자격 증명이 필요한 호출이고, 이 라운드에서는 실행하지 않았다.

## 3. 병합 의존성

- **PR #15 (base):** 이 PR은 #15의 head 브랜치 위에 쌓여 있다. #15의 base 브랜치가 main에 없다. 16개 커밋을 main에 반영하는 방식(squash, 순차 병합 등)은 Owner가 결정한다. 결정 전에는 이 PR을 병합하지 않는다.
- **PR #7·#11 (release 루트):** release 루트 13개 파일에서 #7과 완전히 겹친다. #7이 선행되어야 하며, 이 PR의 release 루트 변경은 #7 이후에 다시 맞춘다.
- **PR #12·#13·#14:** 파일 겹침은 없다.

## 4. 입력 경로와 역할

- **shared 루트:** 승인된 plan·apply 경로가 있다(전용 workflow, plan 역할).
- **platform·carelog·finance 루트:** 보호 tfvars 전달 경로와 plan·apply 역할이 없다. shared와 같은 패턴(전용 OIDC 역할, environment 보호, 저장 plan 해시 검증)을 새로 만들어야 한다.
- **finance-bootstrap 루트:** 관리자 1회 apply다. CI는 이 루트를 실행하지 않는다.

## 5. Carelog와 TLS 현황

- **Carelog 이미지:** 승인된 후보 digest가 없다. 참고 커밋에는 RDS CA 번들이 없고, 관련 변경은 PR #64에서 대기 중이다.
- **내부 통신:** 평문 HTTP와 공유 secret으로 동작한다.
- **DB 연결:** `sslmode=require`(암호화만, 서버 인증서 검증 없음). 서버 측 `rds.force_ssl`은 0이다. verify-full 계약은 Carelog 옵션(기본 off)으로만 있다.
- **DB 계정:** 모든 런타임이 관리자 계정 Secret을 쓴다. 앱 전용 role은 **BLOCKED_OWNER_DECISION**이다(Owner가 role 분리 방식을 정해야 한다).

## 6. 미확인

- trust-init 이미지의 발행 근거.
- DB 내부 항목 6개: role별 grant 범위, 스키마 소유권, 마이그레이션 실행 권한, 스냅샷 복구 검증, Serverless v2 auto-pause 후 복구 시간, 연결 수 한도.
- 첫 CI plan에서 확인할 항목: 리소스 태그 전달, `s3:prefix` 조건.

## 7. enable 전 게이트 (순서 고정)

1. Owner가 시뮬레이션 시나리오를 실행한다: `simulate-custom-policy`(허용돼야 할 것, 거부돼야 할 것, 상승 경로 단계)와 `accessanalyzer validate-policy`. 결과를 비공개 보관소에 저장한다.
2. Fable medium 최종 검수를 1회 받는다. 범위는 위 시뮬레이션 결과와 2번 잔여 항목이다.
3. 최종 검수를 통과한 뒤에만 bootstrap 루트의 `enabled`를 true로 바꾸고 관리자가 apply한다.
4. 이후 Finance 루트에 `finance_roles` 출력값과 boundary ARN을 보호 입력으로 옮긴다.
