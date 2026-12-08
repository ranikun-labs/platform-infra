# DEV release permission boundaries (administrator local apply only)

## 무엇을 관리하나

DEV 릴리즈 역할(publish, deploy)의 권한 상한(permissions boundary) 정책 8개를 Terraform으로 관리한다. 대상은 `/dev-boundary/` 경로의 정책이다.

| 서비스 | publish | deploy |
| --- | --- | --- |
| carelog (`ranikun-carelog-dev-api`) | `ranikun-carelog-dev-api-github-publish` | `ranikun-carelog-dev-api-github-deploy` |
| finance (`ranikun-finance-dev-api`) | `ranikun-finance-dev-api-github-publish` | `ranikun-finance-dev-api-github-deploy` |
| core (`ranikun-platform-dev-core`) | `ranikun-platform-dev-core-github-publish` | `ranikun-platform-dev-core-github-deploy` |
| gateway (`ranikun-platform-dev-gateway`) | `ranikun-platform-dev-gateway-github-publish` | `ranikun-platform-dev-gateway-github-deploy` |

- 이 정책들은 이전에 IaC 밖에서 수동으로 만들어졌다. 그래서 문서 변경이 git 리뷰를 거치지 않았고 drift가 보이지 않았다.
- 이 root는 import 블록으로 기존 정책 8개를 가져온다. 리소스를 새로 만들지 않는다.
- `prevent_destroy = true`다. 정책을 지우면 그 경계를 쓰는 릴리즈 역할이 깨진다.

## 적용 방법 (관리자 로컬 전용)

관리자 계정, 이 root 디렉터리에서 실행한다. plan 파일은 레포 밖 scratch 경로에 둔다.

1. 초기화 (S3 backend key `dev/release-boundaries/terraform.tfstate`):
   `terraform init -input=false -backend-config='bucket=ranikun-dev-tfstate-124495093425' -backend-config='region=ap-northeast-2'`
2. 검토 계획 생성. 기대값: import 8, update 1(carelog deploy), destroy 0.
   `terraform plan -input=false -var aws_account_id=<계정> -out=<file>`
3. Owner 승인 후에만 적용한다. import는 apply 때 실행된다.
   `terraform apply <file>`
4. 적용 후 `terraform plan`을 다시 실행해 `No changes`인지 확인한다. 아니면 중단하고 보고한다.

CI에서는 plan, apply를 하지 않는다. `terraform-validate.yml`은 fmt, validate, 계약 테스트만 한다(AWS 자격 없음).

## CI에서 적용하지 않는 이유

- 이 정책은 릴리즈 역할(publish, deploy)의 상한이지 CI 역할의 상한이 아니다. CI 역할(`ranikun-dev-terraform-ci`)은 `AdministratorAccess`(`environments/dev/github-terraform-apply`)라서 이 정책의 제한을 받지 않는다.
- 실제 위험: 이 root를 CI가 머지 시점에 apply하면, AdministratorAccess인 CI가 릴리즈 역할의 상한을 자동으로 넓힐 수 있다. 그래서 이 root는 관리자 로컬 apply 전용이다.
- 현재 CI 역할 정책에는 `/dev-boundary/` 수정을 막는 Deny가 없다. 따라서 이 보호는 IAM이 아니라 워크플로 범위(dev-plan, dev-infra-apply는 이 root를 대상으로 하지 않음)로만 지켜진다. 이 root를 CI 대상에 넣으면 그 보호가 사라진다.
- `dev-terraform-apply.yml`은 `shared|platform` 외의 root를 거부한다(`Unsupported root`).

## 변경 시 규칙

- 정책 문서는 live와 의미상 같아야 한다. 7개 no-op이 기준이다. 문서를 바꾸면 plan에서 그 정책이 update로 나와야 하고, 의도하지 않은 update는 승인 전 중단 사유다.
- 릴리즈 역할에 새 액션을 허용하려면 이 root의 `deploy` 또는 `publish` 문서를 고친다. `modules/dev-release`의 역할 inline 정책이 요구하는 액션과 맞춘다.
- 추가 권한은 이 root의 서비스 항목에 PR로 추가하고, 관리자가 apply한다.
- 릴리즈 역할 자체(신뢰 정책, 경계 연결)는 `environments/dev/release/<owner>`가 관리한다. 이 root는 정책 본문만 관리한다.

## Carelog deploy 변경 (v1 → v2)

v1에 없고 finance deploy v2에 있는 문장 3개를 추가했다.

| 액션 | 리소스 | 조건 | 이유 |
| --- | --- | --- | --- |
| `ecs:ListTaskDefinitions` | `*` | 없음 | 리소스 수준 권한을 지원하지 않는다. 워크플로가 family로 거른다. |
| `ecs:ListTagsForResource` | carelog task-definition family | 없음 | 리비전 태그를 읽어 Terraform 기준선을 찾는다. |
| `ecs:TagResource` | carelog task-definition family | `ecs:CreateAction=RegisterTaskDefinition`, `aws:RequestTag/ranikun:td-source=release` | 릴리즈 출처 태그만 허용한다. Terraform 기준선 태그는 찍지 못한다. |

## 검증 상태

- 계약 테스트(mock provider): `terraform test`로 경로, 이름, 입력 검증과 carelog deploy 정책 문장(TagResource 조건·대상, ListTaskDefinitions 외 `*` 금지)을 확인한다. AWS 호출이 없다.
- 실제 plan 결과는 PR 본문에 숫자와 주소만 적는다. plan 원문과 state는 커밋하거나 붙이지 않는다.

## 적용 이력

- 2026-12-08 관리자 로컬 apply: 8 imported, 1 changed(carelog deploy v2 기본), 0 destroyed.
- 적용 후 재plan: No changes.
