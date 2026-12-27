# identity 이관 연습용 DEV 자원 (RPL-565)

## 무엇인지
PostgreSQL 회원 데이터를 DynamoDB로 옮기는 도구를 합성 데이터로 연습하기 위한 준비용 자원이다. 운영 테이블(`dev-platform-*`)과 섞이지 않는다.

- 테이블 3개: `dev-identity-stg-<n>-identity`, `dev-identity-stg-<n>-account-status`, `dev-identity-stg-<n>-transfer-run`
- 역할 2개: `dev-identity-stg-<n>-transfer-load`(점검, 재비교, 상태, 적재, 잠금 풀기), `dev-identity-stg-<n>-transfer-rollback`(되돌리기, 상태, 잠금 풀기)
- `<n>`은 숫자 1~4자리 연습 번호다. 이름은 번호로만 만들며 이름을 직접 받는 변수는 없다.
- 기본값은 꺼짐이다. 꺼진 상태의 계획은 자원 0개다.

이 root는 코드만 제공한다. 적용(apply)은 Owner가 따로 승인한 뒤 관리자가 로컬에서 한다. CI는 이 root를 적용하지 않고 형식·문법·모의 시험만 돌린다.

## 필요한 입력
| 변수 | 값 | 비고 |
|---|---|---|
| `identity_transfer_staging_enabled` | `true` | 켜기 전에는 아무것도 만들지 않는다 |
| `rehearsal_number` | 연습 번호 (1~4자리) | 상태 파일 하나에 번호 하나만 둔다. 번호를 바꾸면 기존 자원이 교체로 계산되어 게이트가 막는다 |
| `operator_role_arn` | 이 계정의 관리자 SSO 역할 ARN 1개(`role/aws-reserved/sso.amazonaws.com/.../AWSReservedSSO_*`) | 다른 계정, 와일드카드, 계정 root, 사용자, OIDC, 임시 세션, SSO가 아닌 역할은 거절한다 |
| `permissions_boundary_arn` | `release-boundaries`가 만든 `/dev-boundary/dev-identity-stg-transfer` ARN | 비어 있으면 두 역할 모두 만들지 않는다 |

켜졌는데 세 값(`rehearsal_number`, `operator_role_arn`, `permissions_boundary_arn`) 중 하나라도 비면 계획이 실패한다(`rehearsal_inputs_complete` 출력의 사전 조건). 꺼져 있으면 입력 없이 자원 0개다.

## 적용 순서
1. 권한 상한을 먼저 적용한다. `environments/dev/release-boundaries`에서 `identity_transfer_staging_boundary_enabled = true`로 관리자가 로컬 적용한다. 출력된 ARN을 다음 단계에 넣는다.
2. 이 root를 관리자가 로컬에서 적용한다. 계획 파일을 저장해 검토하고, 검토한 계획 파일만 적용한다(`scripts/dev-terraform` 경로 사용).
3. 연습을 마치면 아래 "지우는 방법"으로 정리한다.

상한을 먼저 두는 이유: 역할은 상한을 참조한다. 상한이 없으면 역할을 만들 수 없고, 상한이 있어도 권한은 주지 않는다.

## 권한 요약
- 역할은 자기 번호의 세 테이블만 다룬다. 운영 테이블(`dev-platform-*`)에는 어떤 작업도 명시적 Deny로 막혀 있다.
- 실행 기록 테이블(transfer-run)은 키 접두사(`CHECKPOINT`, `LOCK`, `INDEX`, `RUN#*`)로 제한한다. 잠금 해제는 `LOCK` 키만, 되돌리기는 `LOCK`과 `CHECKPOINT`까지 지운다.
- 두 역할 모두 IAM 권한 변경과 다른 역할로의 전환(AssumeRole)을 Deny한다.
- 세션은 최대 1시간이다. 만료되면 실행과 잠금 해제가 실패할 수 있으므로 `status`, `unlock` 순서로 확인한다.
- 테이블은 삭제 보호와 시점 복구(PITR)를 끈다. 합성 데이터이고 연습 뒤 지울 대상이기 때문이다.

## 지우는 방법
한 번에 번호 하나만 둔다. 새 번호로 다시 하려면 먼저 지운 뒤 새 번호로 만든다. 상태 파일이 하나라서 두 번호를 같이 둘 수 없다.

1. 결과 기록(실행 ID, 건수, 시간, 종료 코드)을 먼저 남긴다. 계정 번호와 비밀값은 적지 않는다.
2. `identity_transfer_staging_enabled = false`로 계획을 저장한다(번호와 ARN 입력은 필요 없다). 계획은 위 자원 7개를 삭제로 보여야 한다. 삭제 게이트가 허용할 주소 7개를 정확히 넘긴다(`--approval-ref`는 한 번만). 주소는 아래와 같다.
   - `aws_dynamodb_table.identity[0]`
   - `aws_dynamodb_table.account_status[0]`
   - `aws_dynamodb_table.transfer_run[0]`
   - `aws_iam_role.load[0]`
   - `aws_iam_role.rollback[0]`
   - `aws_iam_role_policy.load[0]`
   - `aws_iam_role_policy.rollback[0]`
3. 예시(인자 형식은 `scripts/dev-terraform`의 usage와 같다. 계획 파일은 저장소 밖에 둔다):
   ```
   scripts/dev-terraform plan identity-transfer-staging /private/path/rpl565-teardown.tfplan \
     --allow-delete-address 'aws_dynamodb_table.identity[0]' \
     --allow-delete-address 'aws_dynamodb_table.account_status[0]' \
     --allow-delete-address 'aws_dynamodb_table.transfer_run[0]' \
     --allow-delete-address 'aws_iam_role.load[0]' \
     --allow-delete-address 'aws_iam_role.rollback[0]' \
     --allow-delete-address 'aws_iam_role_policy.load[0]' \
     --allow-delete-address 'aws_iam_role_policy.rollback[0]' \
     --approval-ref RPL-565
   ```
   검토가 끝나면 출력된 SHA-256으로 `scripts/dev-terraform apply identity-transfer-staging <계획 파일> <SHA-256>`을 한다. 이 명령도 Owner 승인이 필요하다.
   계획에 주소 7개 밖의 삭제나 교체가 있으면 게이트가 계획 전체를 막는다. 그때는 아무것도 적용하지 않는다.
4. 다시 조회해 이름이 남지 않았는지 확인한다.
5. 권한 상한(`release-boundaries`)은 남긴다. 다음 번호에서 다시 쓴다.

상한 정책은 `prevent_destroy`로 보호된다. 끄려면 코드 변경과 Owner 승인이 필요하다.

## 승인 필요
- 이 root의 적용(테이블과 역할 생성)은 Owner 승인이 필요하다.
- 권한 상한(`release-boundaries`)의 적용도 Owner 승인이 필요하다.
- 연습 중 준비용 적재와 되돌리기 실행, 연습 뒤 삭제도 승인 대상이다.
- 실제 운영 테이블에는 이 root로 어떤 작업도 하지 않는다.

## 검사
- `terraform fmt -check`, `validate`, `test`(모의 provider, AWS 호출 없음)는 CI `terraform-validate`에서 돌린다.
- 시험은 꺼진 상태 0개, 번호 형식, 신뢰 대상 거절, 허용 작업의 정확한 목록, 운영 테이블 Deny, 키 접두사 제한, 상한 필수, 태그, 삭제 보호와 PITR 값을 확인한다.
