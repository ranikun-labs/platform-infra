# DEV ECS 실행 역할 상한(SSM 읽기 전용) 적용·되돌리기 런북 (RPL-636)

## 목적과 현재 상태

- 목적: DEV ECS 서비스 gateway, core, carelog-api와 carelog migrate 작업의 실행 역할이 SSM Parameter Store에서
  자기 비밀만 읽을 수 있게 상한(permissions boundary)을 준비한다. 상한은 허용 범위를 제한할 뿐 권한을 주지 않는다.
- 이 PR이 하는 일: `environments/dev/release-boundaries`에 새 상한 4개를 Terraform으로 정의한다. 스위치
  `ecs_execution_boundary_enabled`의 기본값은 `false`이며, 꺼져 있으면 자원 0개다.
- 이 PR이 하지 않는 일: 적용(apply), AWS 호출, 역할의 상한 ARN 변경, SSM 값 이전, 기존 상한 변경, 비용 절감.
  비용 절감은 이 변경에서 0이다.
- 현재 상태: 실제 AWS에는 아무것도 적용하지 않았다. 아래 단계는 모두 NOT_RUN이며, 단계마다 별도 Owner 승인이 필요하다.
- 공개 저장소다. 현재 실제로 붙어 있는 상한의 내용, 조회 결과, 계정 번호, 비밀 값은 이 문서에 적지 않는다.
  필요한 비교(아래 나 단계)는 관리자가 계정 안에서 한다.

## 상한이 허용하는 것 (서비스별 공통 형태)

| 동작 | 리소스 범위 | 비고 |
| --- | --- | --- |
| `ecr:GetAuthorizationToken` | `*` | 리소스 단위 지정이 안 되는 유일한 예외 |
| `ecr:BatchCheckLayerAvailability`, `BatchGetImage`, `GetDownloadUrlForLayer` | 자기 ECR 저장소 하나 | |
| `logs:CreateLogStream`, `logs:PutLogEvents` | 자기 로그 그룹의 스트림(`:*`) | 로그 그룹 생성 권한 없음 |
| `secretsmanager:GetSecretValue` | 입력으로 받은 옛 비밀 ARN 목록(정확한 ARN) | 이전 중 두 저장소를 모두 읽어야 하므로 유지 |
| `ssm:GetParameters` | 입력으로 받은 SSM 파라미터 ARN 목록(정확한 이름) | `GetParameter`, `GetParametersByPath`, `GetParameterHistory`, `PutParameter`는 없다 |
| `kms:Decrypt` | 전용 키 ARN 하나, `kms:ViaService = ssm.<리전>.amazonaws.com` | 전용 키를 쓸 때만 생성 |
| 명시적 Deny | `iam:*`, `sts:*` | Finance 실행 상한과 같다 |

- migrate 상한은 SSM 문장이 없다(migrate 작업은 SSM을 읽지 않는다). KMS 문장도 없다.
- 상한 이름: `ranikun-carelog-dev-api-execution-ssm`, `ranikun-platform-dev-core-execution-ssm`,
  `ranikun-platform-dev-gateway-execution-ssm`, `dev-carelog-migrate-execution-ssm` (경로 `/dev-boundary/`).
- SSM 이름 규칙: `/ranikun/dev/shared/<이름>` 또는 `/ranikun/dev/<자기 서비스>/<이름>`만 허용한다. 와일드카드,
  `..`, 다른 서비스, Finance, `shared-db-admin`(SSM 쪽)은 입력 검사에서 거부한다.
- 켜져 있을 때 gateway, core, carelog는 SSM 이름이 하나 이상 있어야 한다(빈 목록이면 거부). 이유: 스위치를 켠다는 것은
  이 서비스의 SSM 이전을 준비한다는 뜻이고, 빈 목록은 입력 누락일 가능성이 높다. migrate는 반대로 SSM 이름이 없어야 한다.
- 크기: 관리형 정책 한도(공백 제외 6,144자) 안이며 시험으로 확인한다.

## 관리자가 입력해야 하는 값 (저장소에 적지 않는다)

`ecs_execution_boundary_inputs`(서비스 키 carelog, core, gateway, migrate)에 아래를 넣는다. 값은 레포 밖 비공개
tfvars에 둔다.

- `ecr_repository_name`: carelog와 migrate는 `ranikun/carelog/api`, core는 `ranikun/platform/core`, gateway는 `ranikun/platform/gateway`.
  (입력 검사가 이 값을 강제한다.)
- `log_group_name`: 서비스의 실제 로그 그룹. carelog는 `/ecs/ranikun-carelog-dev-api`, migrate는 `/ecs/dev-carelog-migrate`.
  core와 gateway의 로그 그룹 이름은 repo에서 고정되어 있지 않다(`name_prefix` 값에 의존). 관리자가 실제 값과 맞춘다. UNKNOWN.
- `old_secret_arns`: 서비스가 지금 읽는 옛 Secrets Manager 비밀의 정확한 ARN 목록. migrate는 `migrate-db` 비밀 하나만.
- `ssm_parameter_names`: 이전 뒤 읽을 SSM 파라미터 이름 목록(정확한 이름). migrate는 빈 목록.
- `kms_key_arn`(선택): 전용 고객 관리형 키의 정확한 ARN. 기본 키를 쓰면 비운다.

## 적용 순서 (단계마다 별도 Owner 승인, 모두 NOT_RUN)

가. 새 상한 생성
- 관리자가 이 루트를 로컬에서 plan한다. 기대값: add 4(`aws_iam_policy.ecs_execution`), change 0, destroy 0.
- Owner 승인 후 apply한다. 출력 `ecs_execution_boundary_arns`에 네 ARN이 나온다. 이 단계에서 역할은 바뀌지 않는다.
- 확인: plan을 다시 실행해 `No changes`인지 본다.

나. 현재 상한과 새 상한 비교 (관리자 수행, 결과는 비공개 보관)
- 서비스 역할에 현재 붙어 있는 상한과 새 상한의 허용·거부를 항목별로 비교한다.
- 확인할 두 방향: (1) 새 상한이 더 좁아서 기동이 막히는 항목(예: 옛 비밀 ARN이 목록에서 빠짐, 로그 그룹 이름 불일치,
  KMS 키가 필요한데 없음), (2) 새 상한이 더 넓어지는 항목(있으면 중단하고 Owner에게 묻는다).
- 확인: Secrets Manager 비밀이 고객 관리형 키를 쓰는지 본다. 쓰면 이 상한에는 그 키의 `kms:Decrypt`가 없으므로
  기동이 막힌다. 이 경우 입력에 키를 넣는 것은 설계 변경이므로 Owner 승인 후에만 한다. UNKNOWN.
- 멈출 조건: (1) 또는 (2)에서 하나라도 설명되지 않는다.

다. 정책 시뮬레이터 확인 (관리자 수행)
- 새 상한 문서를 입력으로 시뮬레이터를 돌린다. 필요한 동작(이미지 받기, 자기 로그 쓰기, 옛 비밀 읽기, 자기 SSM 읽기)은
  허용되고, 다른 서비스의 비밀·파라미터, `GetParameter`, `PutParameter`는 거부되는지 본다.
- 시뮬레이터 결과와 실행 명령은 비공개 보관한다. 저장소에는 올리지 않는다.
- 멈출 조건: 필요한 동작이 거부되거나 다른 서비스 자원이 허용된다.

라. 서비스 하나만 새 상한으로 바꾸기
- 서비스 하나의 실행 역할 상한 ARN만 새 상한으로 바꾼다(해당 서비스 루트의 `execution_permissions_boundary_arn`).
  한 번에 한 서비스만 한다. 비밀은 아직 Secrets Manager에 있다.
- 새 작업 정의로 기동하고, 기동 로그에 권한 거부가 없는지, 헬스 체크와 로그인·인증이 정상인지 본다.
- 멈출 조건: 기동 실패, 권한 거부 로그, 인증 실패.

마. SSM 값 이전 (별도 런북 단계)
- 값 이전은 RPL-636 SSM 전환 런북(dev-ssm-secret-migration.md, 해당 PR 병합 뒤 docs/runbooks/에 있다)의 절차를 따른다. 이 상한 PR은 값을 옮기지 않는다.
- 이전 뒤 서비스 설정을 SSM 참조로 바꾸는 것도 그 절차의 단계 d다. 상한은 그보다 먼저 준비되어 있어야 한다.

## 되돌리기

- 역할 되돌리기: 해당 서비스 루트의 `execution_permissions_boundary_arn`을 옛 상한 ARN으로 되돌리고 새 배포를 낸다.
  이 방법이 기본 되돌리기다. 옛 ARN은 바꾸지 않았으므로 그대로 있다.
- 상한 정책은 지우지 않는다. `prevent_destroy = true`라서 스위치를 끄면 plan이 실패한다. 상한이 역할에서 떨어질 때까지
  정책은 그대로 둔다. 정책을 지우면 그 상한을 가리키는 역할이 깨질 수 있다.
- 값 이전을 되돌리는 방법은 마 단계 런북을 따른다.

## 위험과 한계 (알려진 것)

- 상한은 역할 정책과의 교집합이다. 상한에 있어도 역할 정책에 없으면 허용되지 않고, 반대도 같다. 나 단계 비교가 필요한 이유다.
- `ssm:GetParameters`가 ECS 실행 역할에 필요하다는 것은 `modules/ecs-service/main.tf`(같은 줄에 `secretsmanager:GetSecretValue`
  와 함께)로 확인했다. AWS 공식 문서 페이지는 이 세션에서 열지 못했다(NOT_RUN). 나 단계에서 확인한다.
- 기본 키(`aws/ssm`)로 암호화된 파라미터를 읽을 때 `kms:Decrypt`가 필요한지는 이 세션에서 확인하지 못했다(UNKNOWN).
  이 상한은 기본 키에 대한 KMS 허용을 넣지 않는다. 다 단계 시뮬레이터에서 확인하고, 필요하면 Owner 승인 후 전용 키를 쓴다.
- 로그 그룹 권한은 `log-group:<이름>:*`(스트림 접미사)다. 경로 와일드카드가 아니며 자기 로그 그룹에만 걸린다.
- 이 상한을 CI가 적용하지 않는다. 관리자 로컬 apply만 한다(기존 release-boundaries 규칙과 같다).
