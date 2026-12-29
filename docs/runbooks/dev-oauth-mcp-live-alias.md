# DEV OAuth·MCP live 별칭과 공개 경로 전환 절차 (RPL-647)

목표: 공개 DEV OAuth(`dev-platform-oauth`)와 MCP(`dev-platform-mcp-resource`) 함수가 지금은 `$LATEST`를 직접 불러서, 코드를 올리는 순간 공개된다. 이 절차는 별칭 `live`를 만들고, 공개 경로가 `live`를 부르도록 바꾸는 3단계를 **각각 따로 승인해서** 진행하는 방법이다. 이번 변경은 스위치와 시험까지다. AWS에는 아무것도 적용하지 않았다(NOT_RUN).

관련 문서: 배포 도구 절차는 `docs/dev-lambda-release.md` 12.5절(전환 순서)과 12.8절(Terraform 순서), 12.3절(공개 확인 주소)을 따른다. 이 문서는 그 절을 복사하지 않고 링크한다. 릴리스 역할·신뢰 정책·버킷은 `environments/dev/release-iam`, `environments/dev/release-boundaries/lambda-release.tf`, `docs/runbooks/dev-lambda-release-iam.md`에 있다(이번 변경에서 만들지 않았다).

코드 위치: `environments/dev/platform/devai-live-alias.tf`(스위치·별칭·새 권한), `devai-api-domains.tf`(OAuth 통합), `devai-mcp-domain.tf`(MCP 통합), `revoke-retry-schedule.tf`(예약 호출). 시험: `environments/dev/platform/tests/devai-live-alias.tftest.hcl`.

## 0. 선행 조건 (모든 단계 전에)

1. **실제 계정 시험 종료 확인.** Owner의 실제 계정 시험이 끝났다는 것을 Ranikun Main이 확인한다. 시험 중에 코드가 바뀌면 시험 결과가 어느 버전 것인지 알 수 없다. 도구는 이 조건을 검사하지 못하므로 사람이 지킨다.
2. 이 브랜치가 배포된 `dev`에 머지되어 있고, 배포할 커밋 SHA가 정해져 있다.
3. 함수 이름·계정·리전이 맞는지 확인한다. 이름은 코드의 허용 목록(`dev-platform-oauth`, `dev-platform-mcp-resource`)과 같아야 한다.
4. 각 단계 적용 전에 Owner 승인을 따로 받는다. 한 번의 승인으로 여러 단계를 묶지 않는다.

## 1. 게시 버전 만들기 (AWS 변경, 별도 Owner 승인)

목표는 `$LATEST`와 **같은 코드·같은 설정**을 가진 게시 버전 하나를 만드는 것이다.

1. 현재 `$LATEST`의 코드 해시(`CodeSha256`)가 배포하려는 패키지 해시와 같은지 확인한다. 다르면 중단한다(멈춤 조건 A).
2. 설정 지문을 확인한다. 설정 비교는 `scripts/dev-lambda-release/lib.sh`의 `config_fp`와 같은 항목으로 한다. 값은 출력하지 않고 항목별 해시만 비교한다. 환경 변수 원문을 로그·채팅·문서에 남기지 않는다.
   - `aws lambda get-function-configuration`과 `get-function`은 환경 변수 원문을 포함하므로 **그대로 출력하지 않는다.** 필요한 필드만 `--query`로 뽑거나 `config_fp`를 호출해 해시만 받는다.
   - 현재 `$LATEST`의 코드 해시: `aws lambda get-function-configuration --function-name <이름> --query CodeSha256 --output text`
3. 게시한다. `--code-sha256`으로 `$LATEST`의 코드 해시를 넘기면, 코드가 다를 때 게시가 실패한다. 버전 번호만 출력한다. 버전 설명에 커밋 SHA와 패키지 해시를 넣는다(12.4절 1번과 같은 방식).
   ```
   aws lambda publish-version --function-name <이름> --code-sha256 <1번의 CodeSha256 값> --description "commit=<전체 SHA> package_sha256=<해시>" --query Version --output text
   ```
4. 새 버전의 코드 해시와 설정 지문이 `$LATEST`와 같은지 확인한다. 다르면 중단한다(멈춤 조건 B). 게시한 버전 번호 `N`을 기록한다.

## 2. 단계 1: 별칭 `live` 만들기 (공개 영향 없음)

1. `environments/dev/platform`의 입력에 `devai_oauth_live_alias_version = N`(또는 `devai_mcp_live_alias_version`)을 넣는다. 값은 게시 버전 번호만 가능하다. `$LATEST`와 0·음수·소수는 거부된다.
2. `terraform plan`을 본다. 기대값: `aws_lambda_alias.devai_oauth_live[0]`(또는 MCP) 생성 1개. OAuth이고 예약 호출이 켜져 있으면 역할 정책 `aws_iam_role_policy.m20_scheduler`의 `Resource`에 `:live` 추가 1건이 더 있다(예약 대상은 아직 바뀌지 않는다). 같은 변경이 출력값 `m20_scheduler_policy_json`에도 보이며, 이것도 정상이다(예약이 켜져 있을 때만 출력이 있다). 통합·옛 권한·예약 대상 변경은 없어야 한다. 다른 변경이 보이면 적용하지 않는다(멈춤 조건 C).
   - RPL-605 검증 경로(`devai_mcp_verify_route_enabled`)가 켜져 있으면 MCP 검증 권한 `AllowDevaiMcpVerify`가 1건 더 생긴다. 예상 범위다.
3. Owner 승인 후 적용한다.
4. 확인: `aws lambda get-alias --function-name <이름> --name live`가 버전 `N`을 가리키고, 공개 경로(통합 URI)는 여전히 `$LATEST`다.

되돌리기: 입력을 `null`로 되돌려 별칭을 지운다. 공개 경로가 이미 `live`를 가리키면 지우기는 거부된다(먼저 단계 2를 되돌린다).

## 3. 단계 2: 공개 경로를 `live`로 전환 (공개 영향 있음, 별도 승인)

1. 입력 `devai_oauth_live_route_enabled = true`(또는 MCP)를 넣는다. 단계 1이 먼저 적용되어 있어야 한다. **단계 1과 단계 2를 같은 적용에서 켜지 않는다.** 두 값을 한 번에 넣으면 계획 단계에서 별칭 존재 확인이 실패해 멈춘다. 이 확인은 실제 AWS 계획에서만 동작하므로 실제 계획 결과를 먼저 확인한다(NOT_RUN 항목).
2. `terraform plan`을 본다. 기대값:
   - `aws_lambda_permission.*_live`(`qualifier = live`, statement `AllowDevaiOauthApiLive` 또는 `AllowDevaiMcpApiLive`) 생성.
   - API 통합 URI가 `…function:<이름>:live/invocations`로 바뀜. 권한은 옛 것 그대로다.
   - OAuth만: 예약 호출 대상이 `…:live`로 바뀌고, `aws_lambda_function_event_invoke_config.m20_oauth_live` 생성.
   - 옛 무한정자 권한(`AllowDevaiOauthApi`, `AllowDevaiMcpApi`)은 **아직 삭제되지 않아야 한다.**
   - RPL-605 검증 경로가 켜져 있으면 검증 권한 `AllowDevaiMcpVerifyLive`(`:live`)가 1건 더 생긴다. 예상 범위다.
3. Owner 승인 후 적용한다.
4. 확인:
   - `aws apigatewayv2 get-integration`의 URI가 `:live`로 끝나는지 확인한다(경로 확인은 12.3절의 규칙과 같다).
   - 공개 확인 주소(12.3절)가 정해진 답을 내는지 본다. 이 확인은 "새 버전이 응답했다"를 증명하지 않는다.
   - 배포 도구의 `route_check`는 통합이 `:live`를 정확히 부르는지 본다. 이 시점에 통과해야 한다.
   - Owner가 실제 로그인(OAuth) 또는 MCP 연결을 한 번 확인한다.
5. 안정 시간을 둔다(Owner가 정한다). 그동안 옛 권한이 남아 있으므로 되돌리기가 끊기지 않는다.

**문제 버전이 보이면 경로를 먼저 건드리지 않는다.** 먼저 할 일은 별칭 `live`를 이전 게시 버전으로 옮기는 것이다. 배포 도구의 되돌리기 실행(`mode=rollback`, `rollback_version` = 이전 게시 버전, `docs/dev-lambda-release.md` 4절)을 쓴다. 경로는 `live`를 그대로 가리키므로 공개 경로는 살아 있고, 이전 코드가 돈다.

경로를 `$LATEST`로 되돌리는 것(입력 `false`)은 다음 조건을 **모두** 만족할 때만 한다. 하나라도 다르면 멈추고 Owner에게 보고한다(멈춤 조건 G).
- `$LATEST`의 코드 해시(`CodeSha256`)가 현재 `live` 버전의 코드 해시와 같다. 두 값을 읽는다.
  ```
  aws lambda get-function-configuration --function-name <이름> --query CodeSha256 --output text
  aws lambda get-function-configuration --function-name <이름> --qualifier live --query CodeSha256 --output text
  ```
  비교 직후 바로 되돌리기를 적용한다. 비교와 적용 사이에 배포(별칭 이동, 코드 게시)를 돌리지 않는다. 사이에 배포가 돌았으면 처음부터 다시 비교한다.
- `$LATEST`의 설정 지문이 현재 `live` 버전의 설정 지문과 같다. 두 쪽 모두 `config_fp`로 해시만 비교한다(원문 출력 금지).

Terraform은 경로를 한 번 켠 뒤 끈 사실을 알 수 없으므로 이 조건은 사람이 확인한다. 조건을 통과해 입력을 `false`로 되돌리면 통합 URI가 `$LATEST`로 돌아가고, 옛 권한은 살아 있으므로 요청이 끊기지 않는다. 그 뒤 `:live` 권한과 예약 호출 설정이 제거된다. 별칭은 그다음 단계 1 되돌리기로 지운다. 순서를 바꾸지 않는다.

**단계 2와 단계 3을 한 번에 켜지 않는다.** 단계 3은 단계 2 적용 뒤 별도 승인으로 한다. 코드는 같은 적용을 막지 않는다(단계 3의 검증은 단계 2 입력이 켜져 있으면 통과한다). 그래서 이 금지는 사람의 절차다.

## 4. 단계 3: 옛 무한정자 권한 제거 (나중에, 별도 승인)

1. 단계 2가 충분히 안정된 뒤에만 한다. 입력 `devai_oauth_legacy_permission_removed = true`(또는 MCP)를 넣는다. 단계 2가 켜져 있지 않으면 거부된다.
2. `terraform plan` 기대값: 옛 권한 삭제, OAuth는 예약 역할의 `$LATEST` 호출 권한 제거. 통합 변경은 없어야 한다.
3. Owner 승인 후 적용한다.
4. 확인: 공개 확인 주소와 `route_check`를 다시 본다.

되돌리기: 이 단계에서 되돌리면 옛 권한이 다시 생긴다. 문제 버전이 보이면 먼저 별칭을 이전 게시 버전으로 옮긴다(배포 도구 되돌리기 실행, 3절 참고, 경로는 그대로). 단계 2를 되돌려 경로를 `$LATEST`로 돌리는 것은 3절의 조건(코드 해시·설정 지문이 `live`와 같음)을 통과할 때만 한다. 이 조건은 단계 3 되돌리기 뒤에도 똑같이 적용한다. 옛 권한이 없는 상태에서 통합을 `$LATEST`로 돌리면 공개 경로가 끊기므로 금지한다.

## 5. 멈춤 조건

- A. 패키지 해시가 `$LATEST`와 다르다.
- B. 게시한 버전의 코드 해시 또는 설정 지문이 `$LATEST`와 다르다.
- C. 계획에 이 절차에 없는 변경(통합 삭제, 다른 함수, 다른 제품 경로)이 보인다.
- D. `route_check` 또는 공개 확인이 실패한다. 실패 시 되돌리기 전에 멈추고 Owner에게 보고한다.
- E. 같은 적용에서 별칭과 경로 스위치를 함께 켜려 한다(계획 단계 확인이 실패해야 정상이다).
- F. 이 절차 밖의 호출자가 `$LATEST`를 부른다는 증거가 보인다(아래 6절).
- G. 경로를 `$LATEST`로 되돌리기 전에 `$LATEST`의 코드 해시 또는 설정 지문이 현재 `live`와 다르다. 되돌리지 말고 Owner에게 보고한다(이때 별칭 되돌리기 실행이 가능한지도 함께 보고한다).
- H. 단계 2와 단계 3을 같은 적용에서 켜려 한다.

## 6. $LATEST를 부르는 다른 곳 (이 절차의 전제)

| 위치 | 상태 | 처리 |
|---|---|---|
| OAuth API 통합·권한 | `$LATEST` | 단계 2·3에서 전환 |
| MCP API 통합·권한 | `$LATEST` | 단계 2·3에서 전환 |
| OAuth 예약 호출(`revoke-retry-schedule.tf`) 대상·역할 정책·비동기 설정 | `$LATEST` | OAuth 스위치와 함께 전환(단계 2·3) |
| 경보(`devai-alarms`, `operator-audit`) | 함수 이름 차원 | 이름 차원은 모든 별칭·버전을 합쳐 세므로 변경 없음 |
| 수동 점검 명령(`docs/runbooks/dev-oauth-revoke-retry.md` 38행의 `aws lambda invoke --function-name dev-platform-oauth`) | `$LATEST` | **이번 변경에서 수정하지 않았다.** 단계 2 뒤에는 `dev-platform-oauth:live`로 바꾸는 후속 변경이 필요하다 |

## 7. 시험 (코드 변경 검증)

`environments/dev/platform`에서 `terraform test`. 새 시험 파일 `tests/devai-live-alias.tftest.hcl`은 기본 꺼짐의 URI·권한 불변, 별칭만 켬, 경로 켬(옛 권한 유지), 옛 권한 제거, 거부 조합, OAuth·MCP 따로 켜기를 확인한다. 실제 AWS 계획의 "두 값 동시 거부"는 시험하지 않았다(NOT_RUN).

## MCP 문서 허브 호출 권한 (RPL-633)

- 기본값은 꺼짐(`mcp_document_hub_invoke_enabled = false`). 꺼져 있으면 mcp_resource 역할은 공통 상한을 쓰고 호출 권한이 없다.
- 상한이 AWS에 있고 문장 5개가 확인되기 전에는 이 스위치를 켠 코드를 dev에 병합하지 않는다. 병합하면 이후 platform 적용이 모두 이 변경에서 실패한다.
- 켜는 방법: 전용 상한 `/dev-boundary/dev-platform-mcp-resource`를 release-boundaries에서 먼저 적용한 뒤, 별도 PR에서 `environments/dev/platform/dev-pinned.tfvars`에 한 줄을 넣는다.
  - `mcp_document_hub_invoke_enabled = true`
  - 주석: `RPL-633: MCP role may invoke only the mcp alias of the document hub. Apply the dedicated ceiling (release-boundaries) first.`
- 되돌리기: 그 한 줄을 지우거나 `false`로 바꾸는 PR을 낸다. 역할은 공통 상한으로 돌아가고 호출 권한은 빠진다.
  - 주소를 `mcp_resource_permissions_boundary_arn`에 직접 입력한 경우에는 상한이 남는다. 되돌리려면 그 입력도 `null`로 바꾼다.
- 적용은 기존 Owner 승인 환경에서만 한다. 이 문서는 적용 승인을 대신하지 않는다.
