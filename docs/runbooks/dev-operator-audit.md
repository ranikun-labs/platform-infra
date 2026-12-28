# DEV Dev AI 운영자 접근 기록 운영 (RPL-626)

운영자가 Dev AI 이용자 정보를 열어 본 일과 권한이 바뀐 일을 기록으로 남긴다.
코드는 `environments/dev/operator-audit`에 있다. 기본은 꺼짐이며, `dev`에 병합해도 AWS 자원은 생기지 않는다.
자동 plan이나 CI 적용 경로에 없다. 실제 적용은 Owner의 별도 승인이 필요하다.

## 무엇을 남기나

| 기록 | 남기는 것 | 남기지 않는 것 | 보존 |
|---|---|---|---|
| 접근 기록 `dev-devai-operator-access` | 사람·CI가 `dev-platform-` 테이블을 읽거나 바꾼 일, 서비스 함수를 직접 부른 일(서울) | 서비스가 이용자 요청을 처리한 일 | 400일 |
| 권한 기록 `dev-devai-permission-changes` | 계정 관리 작업 전체(모든 리전, 읽기·쓰기) | 데이터 이벤트 | 1,100일 |

두 기록은 서로 다른 비공개 S3 버킷에 저장한다.

- 공개 차단, 버전 관리, 기본 암호화(SSE-S3), 암호화 통신 강제, 파일 무결성 검증을 켠다.
- 정해진 추적만 파일을 쓸 수 있고, 지정한 역할 하나만 파일을 읽을 수 있다.
- 평상시 삭제를 막는다. 관리자의 정책 변경까지 막지는 못하며, 그 변경은 권한 기록에 남는다.
- 삭제 잠금은 1일, 관리 모드(`GOVERNANCE`)다. 코드에 상수로 고정했다. 기간을 늘리려면 코드 변경, 검수, 별도 승인이 필요하다.
- 보존 기간이 지난 파일은 지워진 표시가 붙고, 이전 버전은 하루 뒤부터 삭제된다. 실제 삭제는 며칠 늦을 수 있다.

## 비용

공식 요금표(서울, 2026-12-22 확인) 기준이다.

| 항목 | 단가 |
|---|---|
| 데이터 이벤트(테이블, 함수 호출) | 10만 건 0.10달러 |
| 관리 이벤트 첫 사본 | 무료 |
| S3 저장 | GB-월 0.025달러 |
| S3 쓰기 | 1,000건 0.0045달러 |

금액은 접근 건수와 파일 수에 따라 달라진다. 적용 한 달 뒤 실제 비용을 확인한다.

## 적용 순서

1. 적용할 역할에 이 루트의 state 키(`dev/operator-audit/terraform.tfstate`)와 잠금 파일, CloudTrail, 새 S3 버킷 관리 권한이 있는지 확인한다. `operator_audit_enabled=true`인 모든 plan에는 `iam:GetRole`과 `iam:ListRoles` 권한이 필요하다(서비스 역할과 허브·삭제 확인 역할 조회). 없으면 멈추고 운영 세션에 요청한다.
2. 저장소 밖에서 값을 정한다. `DEV_*` 값은 [DEV Terraform 운영 문서](../dev-terraform-operator.md)를 따른다.

   ```bash
   export TF_VAR_aws_region=ap-northeast-2
   export TF_VAR_operator_audit_enabled=true
   export TF_VAR_log_reader_role_name='기록을 읽을 역할의 이름 하나(ARN 아님)'
   scripts/dev-terraform plan operator-audit /private/path/audit.tfplan
   ```

   역할 이름은 저장소, PR, Jira에 적지 않는다. 이 역할이나 서비스 역할이 없으면 plan이 멈춘다.

3. plan을 확인한다. 하나라도 다르면 적용하지 않는다.
   - 첫 적용은 생성 18개, 변경 0개, **삭제 0개**다.
   - 추적 2개, 버킷 2개, 버킷마다 설정 7개(공개 차단, 소유권, 암호화, 버전, 잠금, 보존, 정책)만 있다.
   - 잠금이 두 버킷 모두 `GOVERNANCE`, `days = 1`이다.
   - 테이블 필터의 `not_starts_with`가 서비스 역할 3개이고 각각 `/`로 끝난다.
4. 1일 잠금 그대로, 승인된 해시로 적용한다.

   ```bash
   scripts/dev-terraform apply operator-audit /private/path/audit.tfplan 승인된_SHA256
   ```

5. 같은 값으로 plan을 다시 만들어 변경 0개인지 확인한다.

켠 뒤에는 plan마다 위 변수를 똑같이 넣는다. 스위치를 빠뜨리면 전부 삭제하는 plan이 되고, `prevent_destroy`가 막는다.

## 문서 허브 추가 순서

문서 허브 함수(`dev-platform-document-hub`)와 실행 역할(`dev-platform-document-hub-exec`)은 기본으로 포함하지 않는다. 포함하려면 아래 순서를 지킨다.

1. `environments/dev/document-hub`를 적용해 허브 실행 역할이 DEV에 있는지 확인한다.
2. `TF_VAR_include_document_hub=true`를 넣어 이 루트를 plan·apply 한다. 이 plan은 생성 0개, 삭제 0개다. 접근 추적의 필터 규칙과 직접 호출 기록의 필터가 바뀐다. 직접 호출 기록에서는 서비스 실행 역할의 정상 호출이 빠지고, 사람의 호출은 계속 남는다.
3. 이용자의 허브 요청 경로를 연다. 2번이 끝나기 전에는 열지 않는다.

AWS 문서(필터 데이터 이벤트)로 확인됨: 한 필드에 `StartsWith`와 `NotStartsWith`를 함께 쓸 수 있다. 포함 값끼리는 OR, 제외 값끼리는 AND, 두 묶음은 AND다. 이 저장소의 시험은 Terraform 쪽 모양만 확인하므로, 실제 plan에서 직접 호출 선택기 모양을 한 번 확인한다.

켠 뒤에는 plan마다 `TF_VAR_include_document_hub=true`를 함께 넣는다.

삭제 확인 함수(`dev-platform-withdrawal-check`)도 같은 방식이다. 함수 실행 역할이 DEV에 있는 것을 확인한 뒤 `TF_VAR_include_withdrawal_check=true`로 plan·apply 한다. 두 입력은 따로 켠다.

## 적용 뒤 확인 시험

접근 시험은 Owner가 따로 승인한 뒤 시험 계정으로만 한다. 기록은 보통 몇 분 뒤 도착하므로 바로 안 보여도 실패로 보지 않는다.

| 시험 | 합격 기준 |
|---|---|
| 관리자가 시험 계정의 테이블 행 1건 읽기 | 접근 기록에 사람, 시각, IP, 대상 계정, 동작이 있다 |
| 같은 시간에 시험 계정이 웹에서 로그인하고 MCP를 1회 호출 | 접근 기록에 **0건** |
| 서비스 함수를 사람이 1회 직접 호출(데이터를 바꾸지 않는 요청) | 접근 기록에 사람과 함수 이름이 있다 |
| 시험용 정책 변경 | 권한 기록에 있다 |
| 읽기로 지정하지 않은 역할로 기록 파일 열기 | 거부된다 |
| 기록 파일 1개 삭제 시도(버전 지정) | 거부된다 |
| 적용 직후와 첫 파일 도착 뒤 `aws cloudtrail get-trail-status`(추적마다) | `IsLogging`이 true이고 `LatestDeliveryError`와 `LatestDigestDeliveryError`가 **둘 다** 없다 |
| `aws cloudtrail validate-logs`(추적마다, 첫 검증 파일이 생긴 뒤). **기록을 읽을 역할로 실행**한다. 다른 역할은 파일을 읽지 못해 실패한다 | 오류 0 |
| 기록 안의 값 확인 | 이메일 원문, 비밀번호 해시, 토큰이 없다 |

이용자의 정상 요청이 한 건이라도 접근 기록에 남으면 필터를 고치기 전에 이용자를 받지 않는다.
기록 원문을 저장소, PR, Jira, 채팅에 붙이지 않는다.

## 되돌리기

추적과 버킷은 지우지 않는다. 이용자가 있는 동안 기록을 멈추려면 Owner 승인과 대체 기록이 먼저다.

| 상황 | 할 일 |
|---|---|
| 함수 호출 기록에 이용자의 정상 요청이 섞임 | `TF_VAR_record_direct_invocations=false`로 plan·apply. 테이블 기록은 계속된다 |
| 테이블 기록에 정상 요청이 섞임 | `TF_VAR_access_logging_enabled=false`로 잠시 멈추고 필터를 고친 뒤 다시 켠다 |
| 권한 기록을 멈춰야 함 | `TF_VAR_permission_logging_enabled=false`로 plan·apply |
| 기록을 읽을 역할이 바뀜 | `TF_VAR_log_reader_role_name`을 새 이름으로 바꿔 plan·apply |

위 네 가지는 모두 변경만 있고 삭제가 0개여야 한다. 이미 쌓인 파일은 보존 기간까지 남는다.

### plan이 멈춰 Terraform으로 기록을 멈출 수 없을 때

서비스 역할이나 읽기 역할을 찾지 못하면 plan이 멈춘다. 그동안 기록을 급히 멈춰야 하면 아래 순서로 한다.

1. Owner 승인을 받는다. 멈출 추적, 사유, 시각을 남긴다.
2. 승인된 추적 하나만 멈춘다. 추적은 서울 리전에 있다.

   ```bash
   aws cloudtrail stop-logging --region ap-northeast-2 --name dev-devai-operator-access
   aws cloudtrail get-trail-status --region ap-northeast-2 --name dev-devai-operator-access --query IsLogging
   ```

   권한 기록이면 이름을 `dev-devai-permission-changes`로 바꾼다. 결과가 `false`여야 한다.

3. Terraform 값을 실제 상태에 맞춘다. 접근 기록은 `TF_VAR_access_logging_enabled=false`, 권한 기록은 `TF_VAR_permission_logging_enabled=false`다. 맞추지 않으면 다음 적용이 기록을 다시 켠다.
4. 역할 이름을 바로잡고 plan을 다시 만든다. 추적의 기록 상태에는 변경이 없고 삭제가 0개여야 한다.
5. 원인을 고친 뒤 값을 `true`로 되돌려 plan·apply 하고, `IsLogging`이 `true`인지 확인한다.

### 완전히 없애기

완전히 없애는 일은 스위치로 할 수 없다. 별도 승인과 코드 변경이 필요하다.

## 근거

- [데이터 이벤트 필터](https://docs.aws.amazon.com/awscloudtrail/latest/userguide/filtering-data-events.html)
- [CloudTrail용 S3 버킷 정책](https://docs.aws.amazon.com/awscloudtrail/latest/userguide/create-s3-bucket-policy-for-cloudtrail.html)
- [로그 파일 무결성 검증](https://docs.aws.amazon.com/awscloudtrail/latest/userguide/cloudtrail-log-file-validation-intro.html)
- [S3 Object Lock](https://docs.aws.amazon.com/AmazonS3/latest/userguide/object-lock.html)
- [S3 수명 주기 만료와 버킷 정책](https://docs.aws.amazon.com/AmazonS3/latest/userguide/lifecycle-expire-general-considerations.html)
- 요금: [CloudTrail](https://aws.amazon.com/cloudtrail/pricing/), [S3](https://aws.amazon.com/s3/pricing/)
