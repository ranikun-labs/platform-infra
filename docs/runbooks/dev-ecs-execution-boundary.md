# DEV ECS 실행 역할 상한(SSM 읽기) 적용·되돌리기 런북 (RPL-636)

## 목적과 현재 상태

- 목적: DEV ECS 서비스 gateway, core, carelog-api의 실행 역할이 SSM Parameter Store에서 자기 파라미터만 읽을 수 있게
  상한(permissions boundary)을 준비한다. 상한은 허용 범위를 제한할 뿐 권한을 주지 않는다.
- 이 PR이 하는 일: `environments/dev/release-boundaries`에 새 상한 3개를 Terraform으로 정의한다. 스위치
  `ecs_execution_boundary_enabled`의 기본값은 `false`이며, 꺼져 있으면 자원 0개다.
- 범위 밖: carelog migrate 실행 역할은 저장소에 이미 `dev-carelog-migrate-execution` 상한이 있어 이번 범위에서 뺐다.
- 이 PR이 하지 않는 일: 적용(apply), AWS 호출, 역할의 상한 ARN 변경, SSM 값 이전, 기존 상한 변경, 비용 절감(0).
- 현재 상태: 실제 AWS에는 아무것도 적용하지 않았다. 아래 단계는 모두 NOT_RUN이며 단계마다 별도 Owner 승인이 필요하다.
- 공개 저장소다. 현재 실제 상한의 내용, 조회 결과, 계정 번호, 비밀 값은 이 문서에 적지 않는다. 필요한 비교는 관리자가 한다.

## 기존 상한과의 관계

- 이 루트의 기존 상한 8개(publish·deploy 4쌍)는 IaC 밖에서 손으로 만들어졌다고 `main.tf`에 기록돼 있다. 이 PR은 그 상한들을
  바꾸지 않는다. 새 상한 3개는 새로 만든다(import 없음).
- 새 상한 이름 규칙은 `/dev-boundary/` 경로에 `<서비스>-execution-ssm`이다.

## 상한이 허용하는 것 (서비스별)

| 동작 | 리소스 범위 | 비고 |
| --- | --- | --- |
| `ecr:GetAuthorizationToken` | `*` | 리소스 단위 지정이 안 되는 유일한 예외 |
| `ecr:BatchCheckLayerAvailability`, `BatchGetImage`, `GetDownloadUrlForLayer` | 앱 저장소 + 모듈이 쓰는 추가 저장소 목록 | 모듈 실행 역할과 같은 목록만 |
| `logs:CreateLogStream`, `logs:PutLogEvents` | 자기 로그 그룹의 스트림(`:*`) | 로그 그룹 생성 권한 없음 |
| `secretsmanager:GetSecretValue` | 입력의 옛 비밀 ARN 목록(정확한 ARN) | 이전 중 두 저장소를 모두 읽어야 하므로 유지 |
| `ssm:GetParameters` | 입력의 SSM 파라미터 ARN 목록(정확한 이름) | `GetParameter`, `GetParametersByPath`, `GetParameterHistory`, `PutParameter` 없음 |
| `kms:Decrypt`(SSM 키) | 기본 키면 `key/*`를 `kms:ViaService = ssm`과 `kms:EncryptionContext:PARAMETER_ARN`(이 서비스의 정확한 파라미터 ARN 목록)으로 제한. 전용 키면 그 키 ARN 하나 | finance-bootstrap 상한과 같은 방식 |
| `kms:Decrypt`(Secrets Manager 고객 키) | 입력의 정확한 키 ARN 목록, `kms:ViaService = secretsmanager.<리전>` | SSM 키와 분리. 목록이 비면 문장 없음 |
| 명시적 Deny | `iam:*`, `sts:*` | Finance 실행 상한과 같다 |

### 서비스별 필요한 저장소 (모듈 기준)

| 서비스 | 앱 저장소 | 추가 저장소(모듈이 같은 역할에 pull 허용) | 로그 그룹 (고정) |
| --- | --- | --- | --- |
| gateway | `ranikun/platform/gateway` | 사이드카 이미지 저장소(필수, 없으면 입력 검사에서 거부). 사이드카가 본체와 같은 저장소(`ranikun/platform/gateway`)를 쓰면 그 이름을 넣는다(중복은 한 번만 허용) | `/ecs/ranikun-platform-dev-gateway` |
| core | `ranikun/platform/core` | trust-init 이미지 저장소(truststore를 켤 때 필요) | `/ecs/ranikun-platform-dev-core` |
| carelog-api | `ranikun/carelog/api` | tls-proxy 이미지 저장소(https_enrollment를 켤 때 필요) | `/ecs/<carelog 로그 그룹>`(고정 접두사 없음, 입력 확인) |

- 추가 저장소 목록은 gateway에서만 비면 안 된다(사이드카 필수). core와 carelog는 빈 목록을 허용한다(보조 이미지를 쓰지 않는 구성).
- 추가 저장소 이름은 저장소 안에 고정돼 있지 않다(예시 파일은 gateway의 `cloudflared`만 보여 준다). 그래서 형식만 검사하고,
  와일드카드·ARN 형식·`ranikun/finance`(하위 경로 포함) 저장소·다른 서비스의 앱 저장소는 거부한다. 자기 서비스의 앱 저장소는 사이드카가 같은 저장소를 쓸 때 허용한다.
- core와 gateway 로그 그룹은 `release/platform/variables.tf`의 `name_prefix == "ranikun-platform-dev"` 강제에 따라
  `/ecs/ranikun-platform-dev-core`, `/ecs/ranikun-platform-dev-gateway`로 입력 검사에서 고정한다.
- carelog 로그 그룹은 carelog 루트의 `service_name_override` 또는 기본값 `dev-carelog`에 따른다. 실제 값을 확인해 넣는다. UNKNOWN.

## 비밀 이름 검사의 한계

- SSM 이름 검사(`/ranikun/dev/shared/`, 자기 서비스 경로만, 와일드카드·`..`·Finance·`shared-db-admin` 거부)와
  Secrets Manager ARN 형식 검사는 모양만 본다. 관리자가 다른 서비스의 비밀 ARN을 정확한 형식으로 넣는 것을 막지 못한다.
  실제 통제는 검토된 입력값이다.

### 여러 서비스가 읽는 파라미터의 경로 규칙

| 읽는 서비스 | 경로 |
| --- | --- |
| 한 서비스만 읽음 | `/ranikun/dev/<서비스>/<이름>` |
| 두 서비스 이상이 읽음 | `/ranikun/dev/shared/<이름>` (예: `enrollment-service`는 carelog와 core가 함께 읽으므로 shared) |
| 모든 경우 금지 | `/ranikun/dev/finance/...`, `shared-db-admin`(SSM 쪽) |

- PR 150 절차서(`dev-ssm-secret-migration.md`)의 표는 다른 작업에서 다룬다. 이 PR은 그 문서를 고치지 않았다.

## 관리자가 입력해야 하는 값 (저장소에 적지 않는다)

`ecs_execution_boundary_inputs`(키 carelog, core, gateway)에 아래를 넣는다. 값은 레포 밖 비공개 tfvars에 둔다.

- `ecr_repository_name`: 앱 저장소(위 표). 입력 검사가 강제한다.
- `additional_ecr_repository_names`: 위 표의 추가 저장소 이름 목록. gateway는 사이드카 이미지 저장소를 반드시 하나 포함한다. 사이드카가 본체와 같은 저장소(`ranikun/platform/gateway`)를 쓰면 그 이름을 넣는다(한 번만 나열된다). 이름은 실제 작업 정의의 사이드카 이미지 저장소와 맞춘다. `cloudflared`로 고정돼 있지 않다.
- `log_group_name`: 위 표의 로그 그룹. carelog는 실제 값.
- `old_secret_arns`: 지금 읽는 옛 Secrets Manager 비밀의 정확한 ARN 목록.
- `ssm_parameter_names`: 이전할 정확한 SSM 이름 목록(경로 규칙 표 준수). 각 서비스 1개 이상.
- `ssm_kms_key_arn`(선택): 파라미터를 전용 고객 키로 암호화했을 때만 그 키의 정확한 ARN. 기본 키면 비운다.
- `secretsmanager_kms_key_arns`(선택): 옛 Secrets Manager 비밀이 고객 관리형 키를 쓰면 그 키들의 정확한 ARN.
- 입력 후 대조(필수, 비밀값이 아니라 이름과 ARN만 본다): 옛 비밀 ARN은 각 서비스의 현재 작업 정의 `secrets` 항목이 가리키는 비밀과 한 개씩 맞춘다(JSON 키 접미사는 뗀다). SSM 이름은 이전 계획의 이름과 한 개씩 맞춘다. 입력 검사는 모양만 보므로 다른 서비스의 정확한 ARN이나 이름을 막지 못한다. 대조가 한 개라도 안 맞으면 plan 전에 멈춘다.

## 적용 순서 (단계마다 별도 Owner 승인, 모두 NOT_RUN)

가. 새 상한 생성
- 관리자가 이 루트를 로컬에서 plan한다. 기대값: add 3(`aws_iam_policy.ecs_execution`), change 0, destroy 0.
- Owner 승인 후 apply한다. 출력 `ecs_execution_boundary_arns`에 carelog, core, gateway의 ARN이 나온다. 역할은 바뀌지 않는다.
- 확인: plan을 다시 실행해 `No changes`인지 본다.

나. 현재 상한과 새 상한 비교 (관리자 수행, 결과는 비공개 보관)
- 서비스 역할에 현재 붙은 상한과 새 상한의 허용·거부를 항목별로 비교한다. 두 방향을 본다: (1) 새 상한이 더 좁아서 기동이 막히는 항목, (2) 더 넓어지는 항목. (2)가 있으면 중단하고 Owner에게 묻는다.
- 확인 목록(하나라도 빠지면 기동이 실패한다):
  - 옛 Secrets Manager 비밀 ARN과 로그 그룹 이름이 입력과 일치하는가.
  - core의 truststore를 켠 구성이면 trust-init 저장소를, carelog의 https_enrollment를 켠 구성이면 tls-proxy 저장소를 추가 목록에 반드시 넣었는가. 빠지면 보조 컨테이너 이미지를 받지 못해 기동이 실패한다.
  - gateway 사이드카 저장소 이름이 `cloudflared`가 아니면, 실제 사이드카가 쓰는 저장소 이름을 추가 목록에 넣었는가. gateway 목록이 비면 입력 검사에서 거부된다.
  - Secrets Manager 비밀이 고객 관리형 키를 쓰는지. 쓰면 `secretsmanager_kms_key_arns`에 넣는다(Owner 승인 사항).
- 멈출 조건: (1) 또는 위 확인 항목 중 설명되지 않는 것이 하나라도 있다.

다. 정책 시뮬레이터 (관리자 수행, 보조 수단)
- 새 상한 문서로 필요한 동작(이미지 받기, 자기 로그 쓰기, 옛 비밀 읽기, 자기 SSM 읽기)은 허용되고, 다른 서비스 자원, `GetParameter`, `PutParameter`는 거부되는지 본다. 결과는 비공개 보관.
- 이 단계만으로 기본 키 복호화 항목을 통과시키지 않는다(아래 마 단계가 실제 확인이다).
- 멈출 조건: 필요한 동작이 거부되거나 다른 서비스 자원이 허용된다.

라. 첫 SSM 파라미터 생성 (별도 Owner 승인)
- 값 이전 절차(RPL-636 SSM 전환 런북, `dev-ssm-secret-migration.md`, 해당 PR 병합 뒤 `docs/runbooks/`에 있다)의 공통 절차 a(값 옮기기)를 따른다. 이 PR은 값을 옮기지 않는다.
- 멈출 조건: 값 옮기기 도구가 0이 아닌 종료 코드를 낸다.

마. 일회성 SSM 읽기 확인 (별도 Owner 승인: 일회성 작업과 그 역할을 만드는 것도 승인 대상)
- 라 단계에서 만든 첫 파라미터 직후, 서비스 설정을 SSM 참조로 바꾸기 전에 한다.
- 새 상한을 붙인 일회성 작업이 그 파라미터 하나만 읽어 성공하는지 본다. 기본 키(`aws/ssm`) 복호화에 `kms:Decrypt`가 필요한지는 이 세션에서 확인하지 못했다(UNKNOWN). 정책 시뮬레이터로는 통과시키지 않는다.
- 멈출 조건: 권한 거부 또는 KMS 거부. 실패하면 멈추고, 상한의 `kms:Decrypt` 조건을 고친 뒤 Owner 승인을 다시 받는다.

바. 서비스 하나에 새 상한 연결 (별도 Owner 승인, 비밀은 아직 Secrets Manager)
- 서비스 하나의 역할 상한 ARN만 새 상한으로 바꾼다. 한 번에 한 서비스만 한다. 연결 위치: gateway는 platform 루트의 `gateway_execution_ssm_enabled`, core는 platform 루트의 `core_execution_ssm_enabled`(권장. 기존 `core_preserve.execution_permissions_boundary_arn` 방식은 스위치가 꺼져 있을 때만 쓴다. 두 방식을 함께 쓰지 않는다), carelog-api는 carelog 루트의 `preserve.execution_permissions_boundary_arn`.
- 적용 경로(코드 기준, `.github/workflows/dev-platform-plan.yml`·`dev-terraform-apply.yml`):
  - gateway(RPL-636): 환경 secret을 바꾸지 않는다. `environments/dev/platform/dev-pinned.tfvars`의 `gateway_execution_ssm_enabled = true` 한 줄로 켠다. 새 상한 ARN과 SSM 이름 1개(`/ranikun/dev/shared/gateway-internal`)는 코드(`gateway-execution-ssm.tf`)가 만든다. 불리언이라 preserve 객체를 덮어쓰지 않는다. dev 병합으로 계획이 시작되고 `dev-infra-apply` 승인으로 적용한다. 기대 변경은 2건(실행 역할의 상한, 실행 정책)이다. 되돌리기는 이 값을 `false`로 바꾸는 PR과 같은 승인 경로다.
  - core(RPL-636 스위치, 기본 꺼짐): `core_execution_ssm_enabled`(platform 루트, `core-execution-ssm.tf`)를 켜면 Core 실행 역할 상한은 코드가 만든 `ranikun-platform-dev-core-execution-ssm`이 되고, SSM 이름 `/ranikun/dev/shared/redis/password` 하나만 추가된다. 옛 Secrets Manager ARN은 그대로다. 켜기 전 조건: release-boundaries의 core 입력에 (1) 현재 Core 작업 정의가 읽는 옛 비밀 주소 전부, (2) 본체와 보조 이미지 저장소, (3) 이 SSM 이름이 있어야 한다(비공개 tfvars, 코드로 확인 불가). (1)이나 (2)가 빠지면 켠 뒤 새 작업의 기동이 실패한다. (3)이 빠지면 '사' 단계에서 SSM 읽기가 거부된다. 이번 변경은 켜지 않는다. 켤 때는 Owner 승인 뒤 gateway처럼 `dev-pinned.tfvars`에 `core_execution_ssm_enabled = true` 한 줄을 넣는 PR로 한다. 기대 변경은 2건(실행 역할의 상한, 실행 정책)이다. 기존 `core_preserve` 연결 방식은 스위치가 꺼져 있을 때 그대로 쓴다.
  - core 상한 ARN 연결(비밀 secret 경로, 스위치 방식과 별개): 연결 값은 저장소 커밋이 아니다. 값은 GitHub 환경 secret `DEV_PLATFORM_TFVARS_JSON`에서 읽는다(`dev-platform-plan.yml`의 plan 단계). 실제 순서:
    1. 운영 담당이 secret 값에 새 ARN을 넣는다(GitHub 환경 설정, 운영 세션 담당. secret은 다시 읽을 수 없으므로 원본을 가진 사람이 전체 값을 다시 넣는다).
    2. 계획은 수동 실행이 없다. `environments/dev/platform/**` 등 정해진 경로가 바뀐 dev 푸시로만 시작한다. 그 푸시를 만든다(이 경로 변경이 없으면 계획이 시작되지 않는다).
    3. 계획 결과가 의도한 변경 1건(해당 서비스 역할의 `permissions_boundary`)뿐인지 검토한다.
    4. `dev-infra-apply` 환경 승인으로 적용한다(`dev-terraform-apply.yml`, dev 푸시에서만). 이 승인이 Owner 확인 지점이다.
    5. 기동과 인증을 확인한다.
    - 금지: `dev-pinned.tfvars`에 ARN을 커밋해 우회하지 않는다. 이 파일은 secret 뒤에 적용되어 preserve 객체 전체를 덮어쓴다.
    - 되돌리기도 같은 경로다. secret의 옛 ARN을 다시 넣고 같은 푸시 경로로 계획·승인·적용한다.
  - carelog-api: carelog 루트는 CI 적용 대상이 아니므로 관리자 로컬 plan·apply다(Owner 승인 후).
  - 상한 root(`environments/dev/release-boundaries`)의 생성(가 단계)만 관리자 로컬 apply다.
  - 이 바 단계의 상한 ARN은 상한 root 출력(`ecs_execution_boundary_arns`)에서 받아 각 루트 입력에 넣는다.
- 새 작업 정의로 기동하고 기동 로그에 권한 거부가 없는지, 헬스 체크와 로그인·인증이 정상인지 본다.
- 멈출 조건: 기동 실패, 권한 거부 로그, 인증 실패.

사. 서비스 설정을 SSM 참조로 바꾸기 (별도 Owner 승인, 서비스마다 한 번)
- 바 단계가 정상이고 마 단계의 일회성 읽기가 성공한 뒤에만 한다. 서비스 설정의 비밀 참조를 SSM으로 바꾸고 기동·인증을 다시 확인한다. 절차는 SSM 전환 런북의 단계 d와 e를 따른다.
- 되돌리기: 옛 Secrets Manager 참조로 되돌리고 새 배포를 낸다.

아. 옛 비밀 정리 (SSM 전환 런북의 단계 f~h를 따른다, 별도 Owner 승인)
- 옛 주소를 실행 역할 목록에서 빼고, 관찰 기간 뒤에만 삭제 예약을 한다. 이 PR은 이 단계를 하지 않는다.

## 되돌리기

- 역할 되돌리기: 해당 서비스의 `…execution_permissions_boundary_arn`을 옛 상한 ARN으로 되돌리고 새 배포를 낸다.
  gateway는 `gateway_execution_ssm_enabled = false`로 되돌린다(옛 상한은 `gateway_preserve`에 그대로 있다).
  옛 ARN은 바꾸지 않았으므로 그대로 있다. 이것이 기본 되돌리기다.
- 상한 정책은 지우지 않는다. `prevent_destroy = true`라서 스위치를 끄면 plan이 실패한다. 역할에서 상한이 떨어질 때까지
  정책은 그대로 둔다.
- 값 이전의 되돌리기는 사 단계 절차를 따른다.
- core를 `core_execution_ssm_enabled`로 켰다면 이 값을 `false`로 되돌린다. 켜져 있는 동안 `core_preserve.execution_permissions_boundary_arn`은 무시되므로, 그 값만 바꿔서는 되돌아가지 않는다. 켜기 전에 `core_preserve`에 옛 상한이 그대로 있는지 확인한다.

## 알려진 한계

- 상한은 역할 정책과의 교집합이다. 상한에 있어도 역할 정책에 없으면 허용되지 않는다. 나 단계 비교가 필요한 이유다.
- `ssm:GetParameters`가 ECS 실행 역할에 필요하다는 근거는 `modules/ecs-service/main.tf`(secretsmanager와 같은 문장)다.
  AWS 공식 문서 페이지는 이 세션에서 열지 못했다(NOT_RUN).
- 기본 키 복호화 필요 여부는 UNKNOWN이다(마 단계에서 확인한다).
- 로그 그룹 권한은 `log-group:<이름>:*`(스트림 접미사)이며 자기 로그 그룹에만 걸린다.
- CI는 이 루트를 적용하지 않는다. 관리자 로컬 apply만 한다.

## Gateway 내부 비밀을 SSM에서 읽기 (RPL-636, 코드 기본 꺼짐, DEV는 켬)

- 대상: Gateway 컨테이너의 `PLATFORM_GATEWAY_INTERNAL_SECRET` 하나. 이 값의 `valueFrom`만 `/ranikun/dev/shared/gateway-internal` SSM ARN으로 바뀐다(`gateway-internal-ssm.tf`). 다른 비밀과 옛 읽기 권한은 그대로다.
- 스위치: platform 루트의 `gateway_internal_from_ssm_enabled`(기본 false). 켜려면 `gateway_execution_ssm_enabled = true`가 먼저 켜져 있어야 한다. 아니면 계획 단계에서 거부된다. DEV는 `dev-pinned.tfvars`의 `true`로 켠다(코드 기본값은 false). 켜기 전 확인: `gateway_runtime.secrets`에 `PLATFORM_GATEWAY_INTERNAL_SECRET` 키가 있어야 한다(비공개 secret tfvars, 저장소 밖이라 계획이 거부하면 멈춘다).
- 켜는 순서:
  1. 실행 역할 권한(`gateway_execution_ssm_enabled`)과 상한 입력이 적용되어 있는지 확인한다(위 바 단계).
  2. 파라미터 값을 한 번 복사한다(Owner 승인된 일회성 작업, 이 PR은 복사하지 않는다).
  3. 사 단계의 일회성 읽기 확인이 성공한 뒤에만 스위치를 켠다(Owner 승인 PR, `dev-pinned.tfvars`에 한 줄).
  4. plan의 기대 변경은 Gateway 작업 정의 교체 1건(추가 1, 변경 0, 삭제 1로 표시)이다. `skip_destroy`라서 옛 리비전은 AWS에 남고, 삭제 검사도 이 경우를 허용한다. 교체 안에서 바뀌는 것은 `PLATFORM_GATEWAY_INTERNAL_SECRET`의 `valueFrom` 1개뿐이어야 한다. 출력 `gateway_container_secrets`도 바뀐 것으로 보인다. 그 밖의 변경이 있으면 멈춘다.
- 배포 필요 여부: 필요하다. platform apply는 새 기준(baseline) 리비전을 만들지만, 서비스는 `task_definition`을 무시하도록 되어 있어 실행 중인 리비전을 바꾸지 않는다. 새 리비전은 `dev-ecs-release`(기준 리비전을 새로 고른 릴리스)로 서비스에 올라간 뒤에만 적용된다. 기동·헬스·인증을 확인한다.
  `registered`는 완료가 아니다. 서비스를 깨워 새 리비전이 기동하고 인증이 되는 것을 확인해야 완료다. 적용한 뒤에는 다음 Gateway 배포가 무엇이든 SSM 참조를 함께 내보내므로, 배포할 준비가 된 때에만 켠다.
- 되돌리기: 배포 직전 서비스가 쓰던 작업 정의 리비전을 기록한다. 기동이 실패하면 Owner 승인 뒤 서비스를 그 리비전으로 먼저 되돌린다. 이어서 스위치를 `false`로 적용해 기준 정의도 되돌린다. 기준 정의를 되돌리지 않으면 다음 배포가 다시 SSM 참조를 쓴다. 옛 Secrets Manager 참조는 `gateway_runtime.secrets`에 그대로 있으므로 되돌릴 값이 남아 있다. 실행 역할 권한 스위치는 SSM을 참조하는 리비전을 서비스가 더 이상 쓰지 않는 것을 확인할 때까지 끄지 않는다. 먼저 끄면 다음 기동이 권한 거부로 실패한다.
- 꺼진 상태의 배포는 자동으로 되돌리지 않는다.
- 옛 비밀을 지우기 전 남은 소비자: Core의 `PLATFORM_IDENTITY_PRODUCT_CLAIMS_SERVICE_SECRET`(`dev_dual_auth.product_claims_secret_arn`, 비공개 tfvars 값이 같은 비밀을 가리키는지 UNKNOWN), Carelog의 `GATEWAY_INTERNAL_SECRET`(carelog 루트, 비공개 값), Finance와 Lambda(저장소 안에서 참조 없음, UNKNOWN). 모두 옮기고 관찰한 뒤에만 옛 비밀 삭제를 예약한다(별도 Owner 승인).
- 모든 소비자를 옮기기 전에는 이 비밀 값을 교체하지 않는다. 급히 교체해야 하면 두 저장소를 같은 값으로 함께 바꾸고, 이 비밀을 쓰는 서비스를 모두 다시 기동한다.

## Core Redis 비밀번호를 SSM에서 읽기 (RPL-636, 코드 기본 꺼짐, DEV 미적용)

- 대상: Core 컨테이너의 `PLATFORM_IDENTITY_REDIS_PASSWORD` 하나. 옛 값은 Secrets Manager `ranikun/dev/shared-identity/redis`의 password 항목이다. 새 위치는 SSM `/ranikun/dev/shared/redis/password`다. 다른 키와 옛 읽기 권한은 그대로다(`core-redis-ssm.tf`).
- 스위치: platform 루트의 `core_redis_from_ssm_enabled`(기본 false). 켜려면 `core_execution_ssm_enabled = true`가 먼저 켜져 있어야 하고, `core_runtime.secrets`에 이 키가 있어야 한다. 아니면 계획 단계에서 거부된다. `dev-pinned.tfvars`에는 이 PR에서 켜지 않는다.
- 권한 스위치와 Redis 스위치는 PR을 나눈다. 이 절의 순서는 권한 전환 뒤 읽기 시험이라는 한 줄로 요약한다.
- 순서:
  1. 값 복사: 기존 복사 도구로 password 항목의 값만 옮기고 원본과 비교해 같은지 확인한다. JSON 전체는 옮기지 않는다. 값은 출력하지 않는다(Owner 승인된 일회성 작업).
  2. 실행 역할 권한: `core_execution_ssm_enabled = true`를 적용한다. 상한과 실행 정책 변경 2건이다. 상한은 이미 적용돼 있다는 보고가 있으나 적용 상태는 계획으로 다시 확인한다.
  3. 시험 작업 1회: 파라미터를 읽을 수 있는지 확인한다.
  4. 스위치: `core_redis_from_ssm_enabled = true`를 Owner 승인 PR로 넣는다. 기대 계획은 Core 기준 작업 정의 교체 1건(추가 1, 삭제 1로 표시, skip_destroy로 옛 리비전은 AWS에 남는다). 출력 `core_container_secrets`와 `core_baseline_task_definition_arn`도 바뀐 것으로 보인다. 그 밖의 변경이 있으면 멈춘다.
  5. 배포: 배포 직전 Core가 쓰던 작업 정의 리비전을 기록한다. 실행 중인 서비스는 새 기준 리비전을 쓰지 않는다. Core 릴리스(`dev-ecs-release`)가 새 기준 리비전을 복사해 서비스에 올린 뒤에만 적용된다.
     - `registered`는 완료가 아니다. 서비스를 깨워 새 리비전이 기동하고, 헬스가 통과하고, Redis를 쓰는 로그인까지 확인해야 완료다.
     - 스위치 적용 뒤에는 다음 Core 배포가 무엇이든 SSM 참조를 내보낸다.
     - DB 마이그레이션 게이트: 마이그레이션 경로(`migration_path_regex`)가 `DB_APPLIED_SHA`와 테스트 SHA 사이에서 바뀌었으면 배포는 건너뛰어진다(`deploy_mode=skipped`). 실행은 'Core DEV 배포 안 됨 (DB 변경 대기)' 작업에서 실패로 표시된다. 이 게이트는 Terraform 계획·적용과 값 복사를 막지 않는다. V4~V6 DB 변경이 `DB_APPLIED_SHA`로 확인되기 전에는 Core 배포가 이 상태로 남는다.
- 되돌리기:
  - 기동이 실패하면 Owner 승인 뒤 서비스를 배포 직전에 기록한 작업 정의 리비전으로 먼저 되돌린다.
  - 이어서 스위치를 `false`로 적용해 기준 정의도 되돌린다. 기준 정의를 되돌리지 않으면 다음 배포가 다시 SSM 참조를 쓴다.
  - 꺼진 상태의 배포는 자동으로 되돌리지 않는다.
  - 실행 역할 권한 스위치는 SSM 참조 리비전이 쓰이는 동안 끄지 않는다.
- 옛 비밀: 모든 소비자(Core, Carelog, Gateway)를 옮기고 관찰하기 전에는 비밀번호를 교체하지 않는다. 옛 비밀 삭제는 별도 Owner 승인이다.
