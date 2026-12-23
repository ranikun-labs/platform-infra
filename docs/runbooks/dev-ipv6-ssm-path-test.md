# DEV 시험: VPC 안 Lambda가 IPv6로 SSM에 닿는지 (RPL-636, 기본 꺼짐)

목표: 시간당 요금이 없는 egress-only 게이트웨이로 VPC 안 Lambda가 SSM에 IPv6로 닿는지 DEV에서 시험한다. 이번 변경은 스위치(`ipv6_ssm_path_enabled`, 기본 `false`)와 시험 절차까지다. 적용, AWS 조회, 실제 시험은 하지 않았다.

현재 상태: 코드는 `environments/dev/shared`에만 있다. 스위치가 꺼져 있으면 새 자원이 0개다(shared 루트 시험으로 확인, 계획 비교는 NOT_RUN).

공유 상태 주의: `environments/dev/shared`는 Dev AI와 같은 상태(state)를 쓴다. 적용 전에 Dev AI와 조율하고, 같은 시점에 다른 apply가 돌지 않게 한다.

## 1. 변경 내용 (스위치를 켰을 때만)

| 자원 | 수 | 설명 |
|---|---|---|
| `aws_vpc_ipv6_cidr_block_association.shared` | 1 | 기존 VPC에 Amazon 제공 IPv6 블록 연결. `aws_vpc` 인자는 바꾸지 않음 |
| `aws_subnet.private[*].ipv6_cidr_block` | 2 | 비공개 서브넷마다 /64(VPC /56에서 8비트씩 나눔) |
| `aws_egress_only_internet_gateway.shared` | 1 | IPv6 나가기 전용. 들어오는 IPv6는 막힘 |
| `aws_route.private_ipv6_egress` | 1 | 비공개 라우팅 테이블의 `::/0` → egress-only 게이트웨이 |

- 공개 서브넷과 공개 라우팅 테이블은 바꾸지 않는다.
- 보안 그룹과 NACL은 바꾸지 않는다. 들어오는 IPv6 규칙은 추가하지 않는다.
- 기존 DB·Valkey 보안 그룹 규칙은 그대로다.

### 교체(replace) 여부 — UNKNOWN

- `aws_vpc`는 바꾸지 않으므로 VPC 교체는 없다고 설계했다. 그러나 provider의 `aws_vpc_ipv6_cidr_block_association`과 `aws_subnet.ipv6_cidr_block` 갱신 방식(제자리 변경인지)은 이번 작업에서 공식 문서로 확인하지 못했다. UNKNOWN.
- 켜기 전에 `terraform plan`에서 `aws_subnet.private`와 `aws_vpc`에 `-/+`(교체)가 없는지 확인한다. 교체가 보이면 켜지 않는다.

### 기존 자원 영향

- 스위치가 꺼진 상태: `ipv6_cidr_block`이 `null`이라 기존 서브넷의 계획 값이 바뀌지 않는다(시험으로 확인).
- 켠 뒤 서브넷에 IPv6 주소가 자동으로 붙지는 않는다(`assign_ipv6_address_on_creation`을 설정하지 않음). 새로 만든 ENI도 설정이 없으면 IPv6 주소가 없다.
- 그래도 IPv6 경로가 생기면 IPv6를 쓰는 클라이언트의 나가는 경로가 바뀐다. 이 영향은 아래 5절 중단 조건에서 확인한다.

## 2. 준비 조건 (시험 전에 모두 충족)

1. Dev AI와 공유 상태 조율: 적용 시점과 담당을 정한다.
2. `terraform plan` 결과에 `-/+`(교체)가 없음을 확인한다. 스위치 켠 상태와 끈 상태 두 번 본다.
3. 시험 대상 Lambda의 VPC 설정에서 서브넷이 위 비공개 서브넷인지 확인한다.
4. Lambda의 IPv6 허용 설정 필요 여부: UNKNOWN. 공식 문서에서 확인하지 못했다. 켜기 전에 확인하고 필요하면 Owner 승인을 받는다.
5. SSM dual-stack 주소: UNKNOWN. 리전의 SSM 이중 스택 엔드포인트 이름(예: `ssm.<region>.api.aws`로 알려진 형식)을 공식 문서로 확인하고 기록한다.
6. 실행 역할 권한(2절 권한 표 참고)이 SSM 읽기를 허용하는지 확인한다. 현재 finance 실행 상한에는 SSM 읽기가 없다.

## 3. 시험 절차

### 3.1 dual-stack 주소 조회
- 시험 Lambda 안에서 SSM 엔드포인트의 AAAA 응답을 확인한다. 응답이 없으면 IPv4만 쓰는 것이므로 시험 결과를 "IPv6 경로 아님"으로 적는다.
- 비밀 값은 출력하지 않는다. 조회 결과는 "AAAA 있음/없음"과 주소 접두사만 기록한다.

### 3.2 콜드 스타트 3회 이상, warm 측정
- 같은 함수를 3회 이상 새 실행 환경에서 시작한다(콜드). 각 시작의 SSM 파라미터 읽기 시간을 기록한다.
- 같은 실행 환경에서 연속 호출 10회 이상을 warm으로 측정한다.
- 기록 항목: 시작 시간, SSM 읽기 시간, 성공·실패, 오류 코드(값 제외).

### 3.3 권한 거부·값 누락 확인
- 읽기 권한이 없는 파라미터 경로로 한 번 읽어 AccessDenied가 나는지 확인한다(거부 확인).
- 존재하지 않는 키로 한 번 읽어 ParameterNotFound가 나는지 확인한다(값 누락 확인).
- 두 경우 모두 함수 로그에 비밀 값이 찍히지 않는지 확인한다.

## 4. 비용

- egress-only 게이트웨이: 시간당 요금 없음으로 알려져 있으나, 이번 작업에서 공식 가격표로 확인하지 못했다. UNKNOWN.
- 데이터 전송 요금: IPv6 나가기 트래픽에 적용된다. 시험 기간 동안 트래픽 양을 기록하고 공식 가격으로 계산한다.
- SSM 요청 요금: 콜드 스타트 시험 횟수만큼 발생한다. 시험 횟수를 먼저 정한다.

## 5. 중단 조건

다음 중 하나라도 보이면 즉시 스위치를 끈다(되돌리기 3절 참고).
- `terraform plan`에 교체(`-/+`)나 기존 VPC·서브넷 삭제가 보인다.
- 시험과 무관한 서비스(ECS 서비스, Aurora, Valkey)의 연결 오류가 늘어난다.
- IPv6로 나간 호출이 외부 허용 목록에서 막혀 실패한다.
- 비밀 값이 로그에 나타난다.
- 권한 거부가 예상과 다르게 넓게 나온다(허용되면 안 되는 경로가 열림).

## 6. 되돌리기 순서

1. `ipv6_ssm_path_enabled = false`로 바꾸고 `terraform plan`을 본다. 계획에 새 자원 삭제(`destroy`)만 있고 기존 자원 변경이 없어야 한다.
2. 같은 변경을 적용한다(Dev AI와 조율한 뒤).
3. 적용 후 비공개 라우팅 테이블에 `::/0` 경로가 없고, egress-only 게이트웨이가 없는지 확인한다.
4. 시험 Lambda의 VPC 설정은 기존 IPv4 경로로 정상 동작하는지 확인한다.

## 7. 필요한 Owner 승인

- 스위치 켜기와 적용(공유 상태 변경, Dev AI와 조율 후).
- 시험에 쓸 Lambda의 VPC 설정 변경(시험 대상이 바뀌는 경우).
- SSM 읽기 권한을 실행 상한에 넓히는 변경(권한 상한 변경은 별도 Owner 결정).
- 비용 상한(시험 기간의 데이터 전송량과 SSM 요청 수).

## 8. 기록할 것

- 날짜, 스위치 상태, 적용 전후 plan 요약(교체 없음 확인).
- 콜드 3회 이상과 warm 측정 값.
- 권한 거부·값 누락 확인 결과(오류 코드만).
- 되돌리기 실행 여부와 결과.
