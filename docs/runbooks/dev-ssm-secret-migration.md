# DEV ECS 비밀 Secrets Manager → SSM Parameter Store 전환 런북 (RPL-636)

## 목적

DEV ECS 서비스 4개(gateway, core, carelog-api, finance-api)가 읽는 일반 비밀값을 Secrets Manager에서 SSM Parameter Store Standard로 옮긴다. 옮긴 뒤 AWS가 관리하는 Aurora 관리자 비밀 1개만 Secrets Manager에 남긴다. 목표는 Secrets Manager 비밀 보관료(비밀 1개당 월 약 0.40달러)를 줄이는 것이다.

이 런북은 적용 절차만 다룬다. Terraform은 비밀값을 만들거나 읽지 않는다. 값은 Owner가 AWS 콘솔이나 CLI로 직접 넣는다.

## 원칙

- 파라미터 종류는 반드시 SecureString이다. String이나 StringList로 만들지 않는다.
- 파라미터 이름은 `/`로 시작한다. 예: `/ranikun/dev/shared/<이름>`, `/ranikun/dev/<서비스>/<이름>`.
- 값을 옮기는 동안 값 자체를 바꾸지 않는다(회전하지 않는다). 옮김과 회전을 한 번에 하지 않는다.
- 값은 명령줄 인자, 채팅, PR, 이슈, Terraform state, 셸 기록에 남기지 않는다.
- 값이 같다는 확인을 통과한 뒤에만 참조를 바꾼다. 값을 바꾸지 않으므로 순서는 로그인에 영향을 주지 않는다.
- 이 절차는 값을 바꾸지 않는 이전에만 쓴다. 키 자체를 교체할 때는 이 절차를 쓰지 않는다.

## 현재 상태 (읽기 전용 조회 결과, 값 제외)

- ECS 참조 26개는 모두 Secrets Manager다. SSM을 쓰는 ECS 참조는 아직 없다.
- 서로 다른 비밀은 11개다. 이름 앞 `ranikun/dev/`는 생략한다.
- ECS 태스크 4개는 퍼블릭 IP 할당이 켜져 있다(실측).
- 실제 SSM 파라미터 등록 여부, 권한 상한(permissions boundary)의 실제 내용, 라이브 JSON 키 접미사는 이 저장소에서 확인할 수 없다. 이 런북의 해당 상태는 UNKNOWN이다.

### 비밀별 사용처와 마지막 전환 단계

단계 번호는 아래 "단계" 절의 RPL-636 0~7 번호다. 한 비밀은 마지막 사용처가 전환되는 단계에서 비로소 옛 비밀을 지울 수 있다.

| # | 비밀 (생략 접두사 기준) | 사용 서비스·컨테이너 | 마지막 전환 단계 | 줄어드는 월 비용 |
| --- | --- | --- | --- | --- |
| 1 | `carelog/enrollment-service` | carelog-api(3), core(4) | 4 (Core·공용) | 0.40달러 |
| 2 | `shared-db-admin` | finance-api 작업 정의 4(2), carelog-api(3), core(4), release 작업 `finance-runtime-db-role`(`environments/dev/release/platform/finance-runtime-db-role.tf:48-53`은 Secrets Manager 주소만 받으므로 옛 비밀을 유지한다) | 옛 비밀 유지가 기본이다. finance는 전용 DB 계정(RPL-343)으로 참조를 없앤 뒤, core(4)·carelog-api(3)·release 작업이 모두 바뀌어야 지울 수 있다. Aurora 관리자 비밀 후보라 최종 유지 여부는 Owner가 정한다 | 0달러 (이번 이전에서는 줄지 않음) |
| 3 | `shared-identity/jwt` | carelog-api(3), core(4), gateway(5) | 5 (Gateway·공용) | 0.40달러 |
| 4 | `shared-identity/product-claims` | carelog-api(3), core(4) | 4 (Core·공용) | 0.40달러 |
| 5 | `shared-identity/redis` | carelog-api(3), core(4), gateway(5) | 5 (Gateway·공용) | 0.40달러 |
| 6 | `shared-identity/gateway-internal` | carelog-api(3), gateway(5) | 5 (Gateway·공용) | 0.40달러 |
| 7 | `carelog/enrollment-tls/server-bundle` | carelog-api의 tls-proxy 컨테이너(3) | 3 (Carelog). 크기 확인 필요(아래 참고) | 0.40달러 |
| 8 | `finance/trusted-context` | finance-api(2), gateway(5) | 5 (Gateway·공용) | 0.40달러 |
| 9 | `cloudflare/tunnel-token` | gateway의 cloudflared 컨테이너(5) | 5 (Gateway·공용) | 0.40달러 |
| 10 | `finance/db-runtime` | finance-api 작업 정의 5(등록만 되고 서비스는 가리키지 않음), release 작업 `finance-runtime-db-role`(`:48-53`, Secrets Manager 주소만 받는다) | 옛 비밀 유지. 등록 리비전 정리와 release 작업의 주소 전환 후에만 예약한다 | 0달러 (이번 이전에서는 줄지 않음) |
| 11 | `carelog/migrate-db` | carelog migrate 작업(일회성 release 작업, ECS 서비스 아님) | 별도 release 작업 전환 후(3 Carelog 범위 밖, Owner 확인) | 0.40달러 |

- 비용은 비밀 1개가 삭제 예약까지 끝난 뒤에만 줄어든다. 삭제 예약 기간(최소 7일)에도 보관료가 나간다.
- 현재 비용 절감은 0이다. 이 PR 자체로는 아무 비밀도 옮기지 않는다.
- 공식 가격 확인: SSM Standard 파라미터 요금과 Secrets Manager 비밀당 요금은 공식 가격 페이지에서 이 세션에 확인하지 못했다(UNKNOWN). 0.40달러는 Owner가 제시한 값이다.

## 읽기 주체 조사와 암호화 키 선택 (0단계 멈출 조건)

SecureString 값은 기본 키(AWS 관리형 `aws/ssm`)로 암호화하면 계정 안에서 SSM을 거쳐 복호화할 수 있는 주체가 넓어질 수 있다. 읽기 전용 관리형 정책도 `ssm:Get*`를 포함할 수 있다. 그래서 값을 넣기 전에 다음을 확인한다.

1. 조사: 계정 안에서 다음 액션 권한을 가진 역할과 사용자를 모두 찾는다(IAM 정책 목록과 정책 시뮬레이션). 대상 액션은 `ssm:GetParameter`, `ssm:GetParameters`, `ssm:GetParametersByPath`, `ssm:GetParameterHistory`와 `ssm:Get*` 전체다. 필요한 실행 역할은 조사 결과에서 제외한다.
2. 거부 적용: 1에서 찾은 주체 중 이 경로를 읽을 필요가 없는 주체에 대해 `parameter/ranikun/dev/*` 자원의 위 액션을 명시적 거부(Deny)로 적용하고, 정책 시뮬레이션으로 적용됐는지 확인한다. 필요한 실행 역할은 거부 대상에서 제외한다.
   - `GetParametersByPath`의 자원 단위(경로 ARN인지 파라미터 ARN인지)는 이 세션에서 확인하지 못했다(UNKNOWN). 확인 전에는 경로 전체와 파라미터 ARN 두 형태를 모두 거부 대상에 넣는다.
3. 전용 키: 2를 확인할 수 없으면 고객 관리형 KMS 키를 쓴다. 키 정책은 해당 실행 역할과 Owner만 허용하고, 키 ARN은 서비스의 `execution_kms_key_arns`에 넣는다. 전용 키가 적용됐는지 확인한다.

- 추천: 기본 키 + 읽기 주체 정리(2). 추가 비용이 없다.
- 고객 관리형 키(3): 키당 월 요금이 든다. 제시된 값은 1달러/월이며 공식 가격 페이지 확인은 UNKNOWN이다. 읽기 주체를 정리할 수 없을 때만 쓴다.
- 멈출 조건: 조사 완료만으로는 통과하지 않는다. (1 조사 완료 그리고 2 불필요한 주체의 거부 적용 확인) 또는 (1 조사 완료 그리고 3 전용 키 적용 확인) 둘 중 하나가 확인되기 전에는 값을 넣지 않는다.
- 되돌리기: 해당 없음(값을 넣기 전이다).

## 크기 확인 (SSM Standard 값은 1개당 4KB까지)

- `carelog/enrollment-tls/server-bundle`은 인증서와 키 묶음이라 4KB를 넘을 수 있다.
- 길이만 확인한다. 값을 출력하지 않고, 셸 기록을 끈 상태에서 길이만 계산한다.
- 4KB를 넘으면 Owner가 고른다: 인증서와 키를 파라미터 둘로 나누고 tls-proxy 설정을 바꾸거나, 이 비밀만 Secrets Manager에 남긴다(그러면 보관료는 남는다).

## 값 비교 방법 (값을 출력하지 않는다)

- JSON 키로 읽는 비밀은 해당 키만 꺼내서 비교한다. 나머지 키는 비교하지 않는다.
- 값은 파이프로만 흘린다. 명령줄 인자, 환경 변수, 일반 파일에 두지 않는다.
- 비교 형태(값과 해시는 화면, PR, 채팅, 기록에 남기지 않는다. 결과는 "같음" 또는 "다름"만 출력한다):
  - 옛 쪽: `aws secretsmanager get-secret-value --secret-id <옛 이름> --query SecretString --output text | jq -j .<키> | sha256sum`
  - 새 쪽: `aws ssm get-parameter --with-decryption --name <새 이름> --query Parameter.Value --output text | sha256sum`
  - 두 해시를 비교해 "같음" 또는 "다름"만 낸다. JSON 키가 없는 비밀은 `jq` 단계를 뺀다.
- 입력(a 단계): `file:///dev/stdin`은 조정자가 aws CLI 2.44.7에서 가짜 값과 로컬 주소로 확인했다. 표준 입력의 내용이 그대로 Value가 된다. 끝 줄바꿈도 값에 들어가므로 줄바꿈 없이 넘긴다(`printf '%s'` 또는 `jq -j`).
  - 옛 비밀에서 새 파라미터로 바로 흘리는 예(사람이 값을 보지 않는다): `aws secretsmanager get-secret-value --secret-id <옛 이름> --query SecretString --output text | jq -j .<키> | aws ssm put-parameter --type SecureString --name <새 이름> --value file:///dev/stdin --overwrite=false`
  - 실제 AWS 호출은 이 세션에서 하지 않았다(NOT_RUN). 위 동작은 로컬 확인 결과다.
- 임시 파일이 꼭 필요할 때만: `umask 077`로 `/dev/shm` 아래에 만들고, 값을 넣은 뒤 바로 지운다. 어떤 방식이든 값을 명령 인자로 넘기지 않는다.
- 줄바꿈 차이로 해시가 달라질 수 있다. 달라지면 값이 다른지 먼저 의심하지 말고, 두 쪽의 출력 형식(끝 줄바꿈 포함 여부)을 맞춰 다시 비교한다. 형식을 맞춰도 다르면 멈춘다.
- 이전 중 값 교체 금지: 비교가 맞지 않는다고 값을 새로 발급하거나 회전하지 않는다.

## 단계 (RPL-636 0~7)

각 단계 안의 서비스 절차는 아래 공통 절차 a~h를 따른다. 공통 절차에 멈출 조건과 되돌리기를 붙였다. 한 번에 한 서비스만 바꾼다.

### 공통 절차 (서비스마다 반복)
- a. 값 입력: Owner가 SecureString 파라미터를 직접 넣는다(위 원칙과 읽기 주체 조사를 먼저 통과한 뒤). 멈출 조건: 이름이 허용 경로 밖이다. 같은 이름의 파라미터가 있고 값이 다르다(덮어쓰지 않는다). 되돌리기: 새 파라미터를 지운다. 옛 비밀은 그대로다.
- b. 값 비교: 위 값 비교 방법으로 해시가 같은지 본다. 멈출 조건: 해시가 다르다. 되돌리기: 다른 쪽 값을 맞춘다. 서비스 설정은 아직 바뀌지 않았다.
- c. 권한 상한 확인: 실행 역할 정책(`modules/ecs-service`)은 목록에 있는 ARN에만 `ssm:GetParameters`를 준다. 실행 역할 상한이 이를 막으면 기동이 실패한다. 멈출 조건: 상한 정책 본문을 확인할 수 없다. 되돌리기: 해당 없음(확인 단계다).
- d. 서비스 설정 전환: `secrets` 값을 옛 Secrets Manager 주소에서 SSM 주소로 바꾸고, 같은 PR에서 실행 역할 목록(`execution_secret_arns`)에도 같은 주소를 넣는다. JSON 키 접미사가 있던 참조는 키마다 파라미터를 따로 만든다. 멈출 조건: plan에 서비스 설정 외의 변화가 있다. 되돌리기: 옛 주소로 되돌리고 새 배포를 낸다. 옛 주소 형식은 모듈이 계속 받는다.
- e. 기동 확인: 서버를 켜서 정상 시작, 헬스 체크, 로그인과 인증(토큰 발급과 검증)을 확인한다. 멈출 조건: 기동 실패, 권한 거부 로그, 인증 실패. 되돌리기: d와 같다.
- f. 옛 권한 제거: 서비스가 안정되면 옛 Secrets Manager 주소를 실행 역할 목록에서 뺀다. 멈출 조건: 같은 비밀을 아직 쓰는 서비스가 남아 있다. 되돌리기: 목록에 옛 주소를 다시 넣는다.
- g. 관찰: Owner가 기간을 정한다. 권장 기준은 정상 로그인과 인증이 여러 번 확인된 뒤 7일 이상이다. 멈출 조건: 관찰 중 오류가 난다.
- h. 옛 비밀 삭제 예약(별도 Owner 승인): 아래 "삭제 예약 전 확인"을 모두 통과한 뒤, 최소 7일 복구 기간을 둔 예약만 한다. 즉시 삭제는 하지 않는다. 되돌리기: 예약 기간 안에 취소한다.

### 0. Finance 계정 확인과 선행 조건
- 확인: 대상 계정과 리전이 DEV인지 확인한다. 이번 전환은 DEV 계정에서만 한다.
- 선행 조건: Finance의 `shared-db-admin` 참조는 RPL-343 Finance 전용 DB 계정(`finance/db-runtime`)으로 바꿔 없앤다. SSM으로 옮기지 않는다. 이 전환이 끝나기 전에는 Finance 단계로 넘어가지 않는다.
- 0단계의 "읽기 주체 조사"(위 절)가 통과해야 값을 넣을 수 있다.
- 멈출 조건: 계정이나 리전이 다르다.
- 되돌리기: 해당 없음.

### 1. 미사용·DART 비밀 확인
- 확인: 위 표에서 사용처가 없는 비밀과 DART 관련 비밀이 있는지 본다. 있으면 Owner가 삭제 여부를 따로 정한다.
- 멈출 조건: 사용처를 모르는 비밀이 있다.
- 되돌리기: 해당 없음(조사 단계다).

### 2. Finance
- `shared-db-admin`은 SSM으로 옮기지 않는다. Finance의 참조는 별도 작업인 RPL-343 Finance 전용 DB 계정(`finance/db-runtime`) 전환으로 없앤다. 이 작업이 끝나기 전에는 Finance 단계로 넘어가지 않는다.
- 다른 이름의 SSM 파라미터로 `shared-db-admin` 내용을 복제해 만들지 않는다.
- `environments/dev/finance/variables.tf:77-79, 100`의 차단 규칙은 그대로 둔다.
- 사용처가 모두 없어지기 전에는 `shared-db-admin`을 Secrets Manager에 유지한다.
- 공통 절차 a~h는 finance-api의 #8 `finance/trusted-context` 전환에 적용한다(단계 5의 gateway 전환까지 끝나야 옛 비밀을 지운다).
- finance 상한: `environments/dev/finance-bootstrap/main.tf:71-76`에 `ssm:GetParameters` 문장이 있다(PR 152, 기본 빈 목록). dev 브랜치에 병합되어 있다. 라이브 상한에 적용되었는지는 확인 필요(UNKNOWN). 적용 여부를 확인하기 전에는 finance에 SSM 주소를 넣지 않는다.
- 등록만 된 작업 정의 5(#10 `finance/db-runtime`)는 리비전을 정리하고, release 작업 `finance-runtime-db-role`(`environments/dev/release/platform/finance-runtime-db-role.tf:48-53`)이 옛 주소를 받지 않게 한 뒤에만 옛 비밀을 예약한다.

### 3. Carelog
- 공통 절차 a~h를 carelog-api에 적용한다. 대상 비밀은 #1, #3, #4, #5, #6, #7이다. #2 `shared-db-admin`은 여기서 옮기지 않는다. 단, #7 `server-bundle`은 크기 확인이 끝나야 한다.
- #11 `carelog/migrate-db`는 일회성 release 작업이라 이 단계의 범위 밖이다(Owner 확인).

### 4. Core·공용
- 공통 절차 a~h를 core에 적용한다. 대상 비밀은 #1, #3, #4, #5다. #2 `shared-db-admin`은 여기서 옮기지 않는다.
- #2 `shared-db-admin`은 어느 서비스에서도 SSM으로 옮기지 않는다. 서비스별 전용 DB 계정으로 바꿔 참조를 없애는 별도 작업이 끝나고 release 작업 `finance-runtime-db-role`도 바뀐 뒤에만 옛 비밀을 지울 수 있다. 그 전까지 Secrets Manager에 유지한다. Aurora 관리자 비밀 후보이므로 최종 유지 여부는 Owner가 정한다.

### 5. Gateway·공용
- 공통 절차 a~h를 gateway에 적용한다. 대상 비밀은 #3, #5, #6, #8, #9다. cloudflared 토큰(#9)은 Tunnel 연결을 확인한다.
- 이 단계가 끝나야 #3, #5, #6, #8, #9의 옛 비밀을 지울 수 있다.

### 6. 깨우기
- ecs-wake 경로가 옛 비밀을 읽는지 확인한다. 이 PR은 ecs-wake를 건드리지 않는다. 읽는 경로가 있으면 Owner가 따로 정한다.
- 멈출 조건: 깨우기 경로가 옛 비밀을 읽는데 전환 계획에 없다.

### 7. Dev AI
- Dev AI 로그인(identity-lambda)은 이 PR에서 건드리지 않는다. 이 단계는 확인만 한다. 옛 비밀을 읽는 경로가 남아 있으면 옛 비밀 삭제를 멈춘다.

## 삭제 예약 전 확인 (h 단계 전)

모두 통과해야 옛 비밀 삭제 예약을 한다.
- 저장소 전체 검색: 옛 주소가 Terraform, 작업 정의, 스크립트, 문서 어디에도 남아 있지 않은지 확인한다.
- 등록된 작업 정의: 리비전 목록에서 옛 주소를 가리키는 활성 리비전이 없는지 확인한다.
- 일회성 release 작업: `environments/dev/release/platform/finance-runtime-db-role.tf`, `environments/dev/release/carelog/migrate.tf` 등 JSON 키 참조를 쓰는 작업을 확인한다.
- CloudTrail: 옛 비밀에 대한 `GetSecretValue` 호출이 없는 기간을 확인한다. Owner가 기간을 정한다.
- 멈출 조건: 하나라도 남아 있다.

## 네트워크 (IPv6 없이 SSM에 닿는가)

- 실측: ECS 태스크 4개는 퍼블릭 IP 할당이 켜져 있다.
- 코드 근거: Finance 변수는 DEV에서 `preserve.assign_public_ip = true`를 요구한다. NAT와 VPC 엔드포인트가 없는 IGW 전용 서브넷이라 퍼블릭 IP가 있어야 Secrets Manager와 로그에 닿는다는 설명이 있다.
- 따라서 SSM도 같은 IPv4 송신 경로를 쓴다. 새로 필요한 경로는 없다고 본다.
- 확인하지 못한 것: ECS가 비밀을 주입할 때 태스크 네트워크를 거치는지 공식 문서는 이 세션에서 확인하지 못했다(NOT_RUN). 실제 확인은 e 단계 기동 확인으로 한다.

## 범위 밖

- `release/platform/finance-runtime-db-role`과 `release/carelog/migrate`의 JSON 키 참조는 별도 릴리스 작업이다. 이 PR은 ECS 서비스 4개만 다룬다.
- PR 151(IPv6)과 PR 154는 건드리지 않는다.
- Dev AI 로그인(identity-lambda)과 ecs-wake는 건드리지 않는다.
