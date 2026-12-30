# ecs-service: 비밀 경계 (RPL-649)

이 모듈은 서비스 하나의 ECS 작업에 쓰이는 비밀 참조와 실행 역할 권한을 만든다. `secret_scope`는 "이 서비스가 읽어도 되는 비밀 범위"를 적는 선택 입력이다.

## 무엇을 막는가

`secret_scope`를 넣으면 다음을 계획 단계에서 거절한다(적용 전에 실패한다).

- 다른 서비스 경로(예: carelog가 `dev/finance/...` 참조)
- 다른 환경 경로(예: `prod/...`)
- 다른 AWS 계정, 다른 리전, 다른 파티션(`aws-cn` 등)
- 와일드카드(`*`, `?`), 빈 이름, `.`·`..` 칸, `//`, 대소문자 차이
- 접두가 비슷한 이름(`dev/carelog-x/...`는 `dev/carelog/`가 아님. 접두는 끝 슬래시까지 비교)
- 비밀 이름 끝의 6자리 무작위 접미사가 없는 이름
- 컨테이너가 참조하는 비밀 집합과 실행 역할 IAM 권한 집합이 다름(남거나 모자라면 거절). 사이드카 Tunnel 토큰도 양쪽에 포함된다.
- IAM 권한이 JSON 키 접미사(`name:key::`)를 포함하는 경우

JSON 키 접미사가 붙은 참조(`name:key::`)는 허용하고, IAM 권한에는 기본 ARN만 적는다.

## 경로 규칙

접두는 `<environment>/<service>/`이다. 예: `environment = "dev"`, `service = "carelog"`이면 `dev/carelog/...`만 허용한다.

SSM 파라미터 참조는 `arn:aws:ssm:<region>:<account>:parameter/<environment>/<service>/...` 형식만 허용하는 검사 함수가 준비되어 있다. 이번 변경에서는 SSM 참조를 켜지 않는다. RPL-636 SSM 참조 작업이 이 모듈에 들어올 때 이 검사를 그대로 쓴다.

## 공유 비밀 예외 (`shared_exceptions`)

서비스 간에 공유하는 비밀은 접두 규칙에 맞지 않을 수 있다. 예: 신뢰 봉투 서명 키, Gateway 고정 비밀, Tunnel 토큰. 이런 비밀은 `shared_exceptions`에 정확한 기본 ARN(키 접미사와 와일드카드 없이)과 이유(빈 값 금지)를 함께 적어야 허용된다.

## 입력이 없을 때 (빈틈)

`secret_scope`가 `null`이면 이전과 같다. 비밀 이름을 범위와 대조하지 않는다. 계획 경고(`check`)도 넣지 않았다. `terraform test`에서 `check` 실패가 실행 오류로 처리되어 기존 시험 파일이 깨지기 때문이다. 대신 이 README와 계획 결과의 값 변화(없음)로 알린다.

즉, 이 상태에서는 다음이 막히지 않는다.
- 실제 DEV tfvars의 비밀 이름이 접두 규칙과 다른 경우(확인 불가, 값은 GitHub 비밀 안에만 있다)
- 입력을 넣지 않은 서비스의 다른 서비스 경로 참조

## Owner가 채울 값

서비스마다 다음을 정한다. 값은 Owner 결정 사항이며 이 저장소에 실제 계정 번호를 쓰지 않는다.

| 항목 | 종류 |
|---|---|
| account_id | DEV AWS 계정 번호(12자리) |
| region | 리전(예: 서울 리전) |
| environment | 환경 이름(예: dev) |
| service | 비밀 경로의 서비스 이름(접두 규칙용) |
| shared_exceptions | 공유 비밀의 정확한 기본 ARN과 이유 목록 |

예상되는 공유 예외(기존 이름 기준, Owner 확인 필요): 신뢰 봉투 서명 키(`dev/platform/...`), 금융 신뢰 컨텍스트 비밀, carelog 등록 비밀, 제품 claims 비밀, Tunnel 토큰(`dev/platform/tunnel-...`).

## 신규 서비스(finance 루트)

finance는 아직 배포 전으로 보이지만, 실제 DEV 비밀 이름을 볼 수 없어 이번 변경에서는 강제하지 않는다. Owner가 서비스 경로 이름과 공유 예외를 확정한 뒤 `secret_scope` 값(finance 루트 입력)을 넣으면 강제된다. 입력 없이 배포하면 이전 동작이다.

## 시험

`tests/secret_boundary.tftest.hcl`: 허용 실행 8개(서비스 경로, JSON 키 접미사, 공유 예외, 범위 안의 ranikun/<환경>/ 예외, Tunnel 토큰, SSM 형식, additional_containers 비밀, 범위 없음 회귀)와 거절 실행 25개(위 목록 각각, 예외의 계정·리전·환경, additional_containers의 다른 서비스 비밀 포함). 시험은 mock provider만 쓰며 AWS를 호출하지 않는다.

## 알려진 한계

- 실제 DEV tfvars의 비밀 이름 검사는 하지 않았다(확인 불가).
- 값이 계획 때 알 수 없는(unknown) 비밀 ARN의 동작은 시험하지 않았다. 검사는 apply 단계에서 다시 평가되는 것으로 보지만 확인하지 않았다.
- `additional_containers`는 `secrets[].valueFrom`만 검사한다. 그 밖의 원본 필드(예: 환경 변수 값)는 해석하지 않는다.
- 범위가 없을 때 계획 경고가 없다(위 "입력이 없을 때" 참조).
- 작업 역할(`app_policy_json`, 앱 컨테이너가 AWS API를 부르는 권한)에 비밀 읽기 권한을 주면 이 경계 밖이다. 이 검사는 실행 역할의 비밀 권한만 본다. 작업 역할 권한은 따로 검토해야 한다.
- `existing_execution_role_arn`으로 받은 외부 실행 역할에 붙은 권한은 이 검사 밖이다. 모듈이 쓰는 인라인 정책만 맞춘다.
