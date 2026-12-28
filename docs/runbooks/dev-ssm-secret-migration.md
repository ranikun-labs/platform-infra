# DEV ECS 비밀 Secrets Manager → SSM Parameter Store 전환 런북 (RPL-636)

## 목적

DEV ECS 서비스 4개(gateway, core, carelog-api, finance-api)가 읽는 일반 비밀값을 Secrets Manager에서 SSM Parameter Store Standard로 옮긴다. 옮긴 뒤 AWS가 관리하는 Aurora 관리자 비밀 1개만 Secrets Manager에 남긴다. 목표는 Secrets Manager 비밀 보관료(비밀 1개당 월 약 0.40달러)를 줄이는 것이다.

이 런북은 적용 절차만 다룬다. Terraform은 비밀값을 만들거나 읽지 않는다. 값은 Owner가 AWS 콘솔이나 CLI로 직접 넣는다.

## 현재 상태 (읽기 전용 조회 결과, 값 제외)

- ECS 참조 26개는 모두 Secrets Manager다. SSM을 쓰는 ECS 참조는 아직 없다.
- 서로 다른 비밀은 11개다. 이름 앞 `ranikun/dev/`는 생략한다.
- 여러 서비스가 함께 읽는 `shared-*` 비밀과 `shared-db-admin`은 모든 사용처를 바꾼 뒤에야 옛 비밀을 지울 수 있다.
- 실제 SSM 파라미터 등록 여부와 권한 상한(permissions boundary)의 실제 내용은 이 저장소에서 확인할 수 없다. 아래 표의 상태는 UNKNOWN이다.
- ECS 태스크 4개는 퍼블릭 IP 할당이 켜져 있다(실측).

| # | 비밀 (생략 접두사 기준) | 사용 서비스·컨테이너 | 마지막 전환 단계 | 줄어드는 월 비용 |
| --- | --- | --- | --- | --- |
| 1 | `carelog/enrollment-service` | core, carelog-api | 단계 4 (carelog-api와 core 둘 다 전환 후) | 0.40달러 |
| 2 | `shared-db-admin` | core, carelog-api, finance-api(작업 정의 4) | 단계 4 (core·carelog-api 전환 후). Aurora 관리자 비밀 후보라 유지 여부는 Owner가 따로 정한다 | 0.40달러 (유지 시 0) |
| 3 | `shared-identity/jwt` | core, carelog-api, gateway | 단계 4 (세 서비스 전환 후) | 0.40달러 |
| 4 | `shared-identity/product-claims` | core, carelog-api | 단계 4 | 0.40달러 |
| 5 | `shared-identity/redis` | core, carelog-api, gateway | 단계 4 | 0.40달러 |
| 6 | `shared-identity/gateway-internal` | carelog-api, gateway | 단계 4 | 0.40달러 |
| 7 | `carelog/enrollment-tls/server-bundle` | carelog-api의 tls-proxy 컨테이너 | 단계 4 (크기 확인 필요, 아래 참고) | 0.40달러 |
| 8 | `finance/trusted-context` | gateway, finance-api | 단계 4 | 0.40달러 |
| 9 | `cloudflare/tunnel-token` | gateway의 cloudflared 컨테이너 | 단계 4 | 0.40달러 |
| 10 | `finance/db-runtime` | finance-api 작업 정의 5 (등록만 되고 서비스는 가리키지 않음) | 작업 정의 5 정리 후 (별도 확인) | 0.40달러 |
| 11 | `carelog/migrate-db` | carelog migrate 작업 (ECS 서비스 아님) | migrate 작업 전환 후 (별도 PR) | 0.40달러 |

- 비용은 비밀 1개가 삭제 예약까지 끝난 뒤에만 줄어든다. 삭제 예약 기간(최소 7일)에도 보관료가 계속 나간다.
- "마지막 전환 단계"는 그 비밀을 쓰는 마지막 서비스가 전환되는 단계다. 그 전까지는 옛 비밀을 남긴다.
- 현재 비용 절감은 0이다. 이 PR 자체로는 아무 비밀도 옮기지 않는다.

## 크기 확인 (SSM Standard 값은 1개당 4KB까지)

- `carelog/enrollment-tls/server-bundle`은 인증서와 키 묶음이라 4KB를 넘을 수 있다.
- 단계 1에서 값을 출력하지 않고 길이만 확인한다. 값을 화면이나 기록에 남기지 않도록 셸 기록을 끄고 길이만 계산한다.
- 4KB를 넘으면 Owner가 둘 중 하나를 고른다.
  - 인증서와 키를 파라미터 두 개로 나누고 tls-proxy 설정을 바꾼다.
  - 이 비밀만 Secrets Manager에 남긴다. 그러면 이 비밀의 보관료는 남는다.

## 단계 (RPL-636 0~8 순서)

각 단계에 멈출 조건과 되돌리는 방법을 붙였다. 한 번에 한 서비스만 바꾼다.

### 0. 사전 확인
- 멈출 조건: PR 150이 검토된 HEAD와 다르다. Terraform 검사가 실패한다.
- 되돌리기: 아무것도 바꾸지 않았으므로 없다.

### 1. Owner가 SSM 파라미터 값을 직접 넣는다
- 값은 Owner가 직접 넣는다. Terraform state, PR, 이슈, 채팅, 셸 기록에 값을 남기지 않는다.
- 셸 기록 방지: 명령 앞에 기록 끄기(`set +o history`)를 두고, 끝나면 기록을 다시 켠다(`set -o history`). 값을 명령줄 인자로 직접 쓰지 않는다(프로세스 목록과 기록에 남는다). 값이 든 임시 파일은 넣은 뒤 바로 지운다.
- 파라미터 이름은 서비스 경로만 쓴다: `ranikun/dev/shared/<이름>`(여러 서비스가 쓰는 값) 또는 `ranikun/dev/<서비스>/<이름>`.
- 멈출 조건: 이름이 허용 경로 밖이다. 파라미터가 이미 있고 값이 다르다(덮어쓰지 않는다).
- 되돌리기: 파라미터를 지운다(Secrets Manager 옛 비밀은 그대로다).

### 2. 두 저장소 값이 같은지 확인한다 (값을 출력하지 않는다)
- 방법: 양쪽 값의 해시(SHA-256) 앞 12자리만 비교한다. 값 자체는 화면에 내보내지 않는다.
- 멈출 조건: 해시가 다르다. 값이 맞는지 확인하기 전에는 다음 단계로 가지 않는다.
- 되돌리기: 다른 쪽 값을 맞춘다. 서비스 설정은 아직 바뀌지 않았다.

### 3. 권한 상한 확인과 확장
- 실행 역할 정책(`modules/ecs-service`)은 `ssm:GetParameters`를 목록에 있는 ARN에만 준다. 목록이 비면 문장이 없다.
- 실행 역할 상한(permissions boundary)이 `ssm:GetParameters`를 막으면 기동이 실패한다. gateway·core·carelog·finance의 상한은 이 저장소 밖의 수동 정책이라 내용을 알 수 없다(UNKNOWN). Owner가 읽기 전용으로 정책 본문을 확인한다.
- Finance 상한 확장은 별도 PR 152 범위다. 기본 빈 목록이라 적용 전에는 변화가 없다.
- 상한 적용은 IAM 변경이므로 Owner 승인이 필요하다.
- KMS: SecureString을 기본 키(`aws/ssm`)로 만들면 복호화 권한이 필요할 수 있다. 공식 문서는 이 세션에서 확인하지 못했다(NOT_RUN). 고객 관리형 키를 쓰면 키 ARN을 서비스의 `execution_kms_key_arns`에 넣는다.
- 멈출 조건: 상한 정책 본문을 확인할 수 없다.
- 되돌리기: 상한에서 SSM 문장을 뺀다(기본 빈 목록).

### 4. 서비스 설정 전환 (한 서비스씩)
- 해당 서비스의 `secrets` 값을 옛 Secrets Manager 주소에서 SSM 파라미터 주소로 바꾼다. 같은 PR에서 실행 역할 목록(`execution_secret_arns`)에도 같은 주소를 넣는다.
- JSON 키 접미사가 붙은 참조는 키마다 파라미터를 따로 만든다. SSM은 JSON 키를 뽑지 못한다.
- 옛 Secrets Manager 주소는 되돌리기용으로 코드에 남겨 둔다. 모듈은 두 형식을 모두 받는다.
- 멈출 조건: plan에 서비스 설정 외의 변화가 있다. 기본값을 바꾸는 변화가 있다.
- 되돌리기: 옛 주소로 되돌리고 새 배포를 낸다.

### 5. 서버를 켜서 정상 시작, 로그인, 인증을 확인한다
- 서비스별로 기동 로그, 헬스 체크, 로그인과 인증(토큰 발급과 검증)을 확인한다.
- 멈출 조건: 기동 실패, 권한 거부 로그, 인증 실패. 옛 주소로 되돌린다.
- 되돌리기: 4단계의 되돌리기와 같다.

### 6. 옛 권한 제거
- 서비스가 안정되면 옛 Secrets Manager 주소를 실행 역할 목록에서 뺀다. 옛 비밀을 가리키는 권한이 남지 않게 한다.
- 멈출 조건: 같은 비밀을 아직 쓰는 서비스가 있다(다른 서비스 단계가 끝나지 않았다).
- 되돌리기: 목록에 옛 주소를 다시 넣는다.

### 7. 관찰 기간
- 최소 기간은 Owner가 정한다. 권장 기준: 정상 로그인과 인증이 여러 번 확인된 뒤 7일 이상.
- 멈출 조건: 관찰 중 오류가 나온다.

### 8. 옛 비밀 삭제 예약 (별도 Owner 승인)
- 최소 7일의 복구 기간을 둔 삭제 예약만 한다. 즉시 삭제는 하지 않는다.
- 이 단계는 별도 Owner 승인 게이트다. 승인 없이 하지 않는다.
- `shared-db-admin`처럼 Aurora 관리자 비밀 후보는 유지 여부를 Owner가 따로 정한다.
- 되돌리기: 삭제 예약 기간 안에 예약을 취소한다.

### 9. 비용 확인
- 삭제 예약이 끝난 뒤 Secrets Manager 비밀 수와 비용을 다시 본다. 예상 절감은 비밀 1개당 월 0.40달러 기준이다.
- SSM Standard 파라미터는 이 비용 기준에서 무료다. 다만 조회 요청과 KMS 요청 비용은 따로 생기며 이 세션에서는 확인하지 않았다(UNKNOWN).

## 네트워크 (IPv6 없이 SSM에 닿는가)

- 실측: ECS 태스크 4개는 퍼블릭 IP 할당이 켜져 있다.
- 코드 근거: Finance 변수는 DEV에서 `preserve.assign_public_ip = true`를 요구한다. NAT와 VPC 엔드포인트가 없는 IGW 전용 서브넷이라 퍼블릭 IP 없이는 Secrets Manager와 로그에 닿지 못한다는 설명이 있다.
- 따라서 SSM 엔드포인트도 같은 IPv4 송신 경로를 쓴다. 새로 필요한 네트워크 경로는 없다.
- 확인하지 못한 것: ECS가 비밀을 주입할 때 태스크 네트워크를 거치는지는 공식 문서를 이 세션에서 확인하지 못했다(NOT_RUN). 실제 확인은 단계 5의 기동 확인으로 한다.

## 범위 밖

- `release/platform/finance-runtime-db-role`과 `release/carelog/migrate`의 JSON 키 참조는 별도 릴리스 작업이다. 이 PR은 ECS 서비스 4개만 다룬다.
- PR 151(IPv6)과 PR 154는 건드리지 않는다.
- Dev AI 로그인(identity-lambda)과 ecs-wake는 건드리지 않는다.
