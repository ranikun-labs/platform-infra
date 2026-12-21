# DEV Identity 경로·보안 probe (RPL-450)

목적: DEV Identity Lambda 배포 직후, 계약 경로 응답과 보안 설정을 명령 하나로 점검한다. 수동 점검 순서와 입력 실수를 줄인다.

현재 상태: 준비물만 있다. 이 스크립트는 AWS·DEV에 요청을 보내지 않았다. 실제 실행은 Owner Apply·배포 승인 후에만 한다.

## 실행

```bash
# 1. dry-run(기본): 보낼 요청 목록만 출력한다. 전송 0건.
node scripts/dev-identity-e2e/probe.mjs --base-url https://api.devai.ranikunlabs.com

# 2. 실제 전송: --execute 와 확인 환경변수가 둘 다 있어야 한다. 하나라도 없으면 전송 0건으로 종료 2.
DEV_E2E_CONFIRM=I_UNDERSTAND_DEV_ONLY node scripts/dev-identity-e2e/probe.mjs \
  --base-url https://api.devai.ranikunlabs.com --execute

# 3. (선택, 기본 꺼짐) login 한도 probe. 이 IP가 60초 동안 로그인 제한됨. 고정 egress IP 환경에서만 실행한다.
DEV_E2E_CONFIRM=I_UNDERSTAND_DEV_ONLY node scripts/dev-identity-e2e/probe.mjs \
  --base-url https://api.devai.ranikunlabs.com --execute --rate-limit-probe

# 4. (선택, 기본 꺼짐) Google 로그인 라우트가 켜진 DEV 환경에서만 google/* 점검을 켠다.
DEV_E2E_CONFIRM=I_UNDERSTAND_DEV_ONLY node scripts/dev-identity-e2e/probe.mjs \
  --base-url https://api.devai.ranikunlabs.com --execute --google-enabled
```

- 결과: stdout에 JSON(항목별 PASS·FAIL·WARN·NOT_RUN), stderr에 한국어 요약.
- 종료 코드: 0 = FAIL 없음, 1 = FAIL 있음, 2 = 설정 오류(허용 호스트 밖, 확인 환경변수 누락, 알 수 없는 옵션).
- `--disconnect-enabled`: handoff 경로가 켜진 상태라고 가정한다. 기본은 꺼짐 가정(handoff 404 기대).
- `--google-enabled`: Google 라우트가 켜진 상태라고 가정한다. 기본은 꺼짐이며, 꺼짐이면 google/* 항목과 callback 보안 헤더는 NOT_RUN("Google 비활성")이다.

## 전제 (실행 환경)

- `--rate-limit-probe`는 같은 egress IP에서 보내야 의미가 있다. 실행 환경의 egress IP가 바뀌면 DEV DynamoDB 카운터가 `RL#login#` 버킷으로 여러 개로 나뉘어(관측: 15개, 최대 13) 429가 관측되지 않는다.
- 그래서 한도 probe는 고정 IP 환경(고정 NAT·고정 egress 경로)에서 실행한다. 429가 없으면 결과 메시지에 "egress IP 고정 여부 확인 필요"가 붙는다. 이 경우 한도 판정은 확인 불가다.
- 한도 probe 실행 중에는 같은 IP로 다른 DEV 로그인 점검을 하지 않는다.

## 안전 장치

- 허용 호스트는 `api.devai.ranikunlabs.com` 하나다. `.co` 같은 오타, http, 경로·쿼리·포트·계정 정보가 있으면 거부한다.
- 비밀번호·토큰·계정 번호 인자는 없다. 알 수 없는 옵션은 거부한다. 인증 흐름 전체는 수동 런북 몫이다.
- 전송은 `runProbe`에서 mode가 `execute`일 때만 일어난다.
- 한도 probe 본문은 형식이 맞는 JSON이지만 존재하지 않는 loginId다. 7개 ID로 나눠 보내 한 계정에 4회를 넘기지 않는다(25회 기준). 실제 계정·비밀번호는 쓰지 않는다.

## 점검 항목

| 항목 | 요청 | 판정 |
|---|---|---|
| preflight 8개 POST 경로 (`--disconnect-enabled`면 handoff 포함 9개) | OPTIONS, Origin 정확 일치, `Access-Control-Request-Headers: authorization,content-type` | 2xx + ACAO가 `https://devai.ranikunlabs.com`과 정확히 같음 + wildcard 없음 + Allow-Methods에 POST + Allow-Headers에 authorization·content-type. session/* 만 credentials `true`, 나머지는 헤더 없음 |
| google/start | GET, 따라가지 않음 | `--google-enabled`일 때만 판정. 꺼짐이면 NOT_RUN. 켜짐이면 3xx + Location |
| google/callback | GET | `--google-enabled`일 때만 판정. 꺼짐이면 NOT_RUN. 켜짐이면 404·5xx는 FAIL, 403은 WARN, 그 밖은 PASS |
| catch-all | GET unknown, GET signup | 404·403 PASS, 2xx FAIL, 그 밖은 "Tunnel 경로 존재 의심" WARN |
| handoff | POST, 본문·자격 없음 | disconnect 꺼짐 가정에서 404 PASS. 켜짐 가정에서 404·5xx는 FAIL |
| 경로 정규화 | OPTIONS + Origin으로 `session%2Flogin`, `//`, 끝 슬래시, 대문자 / GET `google/callback/`(google 켜짐일 때만) | 2xx FAIL, 404·403 PASS, 그 밖 WARN. 단 `//`는 2xx도 WARN(게이트웨이 정규화, 아래 한계 참고) |
| 경로 정규화(점 세그먼트) | `%2e`, `..` | NOT_RUN (아래 한계 참고) |
| 보안 헤더 | callback 응답(`--google-enabled`일 때만) | 404면 NOT_RUN(해당 없음). 그 밖에서 `Cache-Control: no-store`, `Referrer-Policy: no-referrer`. 없으면 WARN(기록) |
| login 한도(선택) | POST session/login, 존재하지 않는 loginId JSON 21회 | 21번째 429면 PASS. 429가 하나도 없으면 WARN + "egress IP 고정 여부 확인 필요" |
| 위조 헤더(선택) | 같은 요청에 XFF·Forwarded·X-Real-IP·CF-Connecting-IP | 4개 모두 429면 PASS, 아니면 WARN |

## CORS Owner Gate 전 기대 결과

- CORS 적용은 Owner 승인 전이다. 그래서 DEV에서 가입·인증·세션 경로(`signup`, `email-verification/*`, `session/*`, `consent/*`)의 preflight는 FAIL이 나오는 것이 예상이다.
- 이 FAIL은 배포 결함이 아니라 아직 CORS가 열리지 않았다는 신호다. Owner 승인 후 CORS가 적용된 다음 같은 probe를 다시 돌린다.

## 한계 (확인하지 못한 것)

- 중복 슬래시(`//`)가 2xx로 응답해도 FAIL이 아니라 WARN이다. 근거: API Gateway가 중복 슬래시를 접어 정확 라우트로 넘기고(DEV에서 POST `//session/login`이 일반 401 응답), Spring 방화벽은 `//`를 403으로 거부하므로 Lambda는 정규화된 경로를 받는다. 즉 정확 라우트와 같은 필터 체인을 탄다. 다른 변형(끝 슬래시·대문자·`%2F`)은 2xx를 계속 FAIL로 본다. 이 근거는 platform-services 289d0a6 코드 분석 기준이며, DEV에서 정확 라우트와 응답 헤더·본문을 비교하는 것은 확인하지 못했다.
- fetch는 URL의 점 세그먼트를 정규화한다. 그래서 `%2e`·`..` 경로는 보낼 수 없어 NOT_RUN으로 둔다. 수동 확인: `curl --path-as-is`로 같은 경로를 보낸다.
- 위조 헤더가 한도 버킷에 영향을 주는지는 밖에서 직접 볼 수 없다. 429 유지 여부로 간접 확인만 한다.
- 고정 egress IP가 아니면 한도 probe의 429를 관측할 수 없다. 이 경우 한도 판정은 확인 불가다(WARN).
- Gateway 응답 헤더 특징은 UNKNOWN이다. 상태 코드와 본문 형식만 기록한다.
- session/* 만 credentials를 허용한다는 정책은 점검 가정이다. 계약 원문(harness-foundation-docs PR #128, 고정 HEAD 997fd22)과 대조해 바뀌면 `probe-lib.mjs`의 `expectedCredentials`만 고친다.
- login 한도 20/60s는 입력 근거다(Owner 확인된 값). 존재하지 않는 loginId에 대해 서버가 어떤 상태 코드를 내는지는 DEV에서 확인해야 한다(UNKNOWN).
- Google 비활성 기본값은 platform-services 코드(컨트롤러 Bean 조건)에서 읽은 가정이다. DEV 설정 값은 이 저장소에서 확인하지 않았다(UNKNOWN). 켜진 환경이면 `--google-enabled`로 실행한다.
- `--rate-limit-probe`는 이 IP를 60초 로그인 제한할 수 있다. 다른 DEV 로그인 점검과 겹치지 않는 시간에 실행한다.

## 테스트

```bash
node --test 'scripts/dev-identity-e2e/*.test.mjs'
```

- Node 22에서는 디렉터리 인자(`node --test scripts/dev-identity-e2e/`)를 받지 않으므로 글롭으로 실행한다.
- 테스트는 가짜 fetch를 쓴다. 허용 호스트 거부, 실행 확인 이중 게이트(전송 0건), Google 비활성 NOT_RUN, 중복 슬래시 WARN, 보안 헤더 404 NOT_RUN, login 본문 형식과 egress 안내 문구를 검증한다.
- CI 워크플로에는 아직 연결되지 않았다. 이 저장소에는 node 테스트 job이 없어 이 테스트는 CI에서 돌지 않는다. 연결은 별도 후속 작업으로 한다(이번 PR 범위 밖).
