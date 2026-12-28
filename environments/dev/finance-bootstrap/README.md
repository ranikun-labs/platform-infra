# finance-bootstrap (Finance 실행 역할 경계, RPL-636)

Finance 실행 역할의 권한 상한(`/dev-boundary/ranikun-finance-dev-api-execution`)과 관리자 apply 역할을 만든다. 기본값은 꺼짐(`enabled = false`)이라 아무것도 만들지 않는다.

## SSM 파라미터 읽기 (`execution_ssm_parameter_arns`, 기본 빈 목록)

- 빈 목록이면 상한 문서가 지금과 같다(SSM 문장 없음).
- 값이 있으면 그 ARN에만 `ssm:GetParameters`를 허용한다. 복호화는 `kms:ViaService = ssm`과 `kms:EncryptionContext:PARAMETER_ARN`(목록의 ARN)으로 제한한다.
- 허용 이름: 같은 계정·리전의 `ranikun/dev/finance/<키>`, `ranikun/dev/shared/<키>`만. 와일드카드, `..`, 다른 서비스, 운영 환경은 거부한다.
- 관리형 정책 크기 제한(6,144자)은 시험으로 확인한다(10개 목록 기준).

## 적용은 IAM 변경이라 Owner 승인이 필요하다

- 이 변수를 바꾸는 apply는 실행 역할 상한(IAM 정책)을 바꾼다. **Owner 승인 후** 관리자가 로컬에서 적용한다. CI apply 대상이 아니다.
- 실행 역할의 인라인 권한(ECS 모듈이 요청하는 `ssm:GetParameters`)과 짝을 이룬다. 상한만 열고 인라인 권한이 없으면 아무것도 바뀌지 않는다.
- 되돌리기: 목록을 빈 값으로 되돌려 apply하면 상한이 이전 문서로 돌아간다. 이미 읽은 값은 취소되지 않는다(비밀 회전이 필요하면 별도 절차).

## 시험

`terraform test`는 모의 제공자와 로컬 계산만 쓴다. AWS 호출, 계정 조회, 자격 증명 확인을 하지 않는다.
