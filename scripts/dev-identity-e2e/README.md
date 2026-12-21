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

# 3. (선택, 기본 꺼짐) login 한도·공유 버킷 probe. 이 IP가 60초 동안 로그인 제한됨. 고정 egress IP 환경에서만 실행한다.
DEV_E2E_CONFIRM=I_UNDERSTAND_DEV_ONLY node scripts/dev-identity-e2e/probe.mjs \
  --base-url https://api.devai.ranikunlabs.com --execute --rate-limit-probe

# 4. (선택, 기본 꺼짐) Google 로그인 라우트가 켜진 DEV 환경에서만 google/* 점검을 켠다.
DEV_E2E_CONFIRM=I_UNDERSTAND_DEV_ONLY node scripts/dev-identity-e2e/probe.mjs \
  --base-url https://api.devai.ranikunlabs.com --execute --google-enabled
```

- 결과: stdout에 JSON(항목별 PASS·FAIL·WARN·NOT_RUN), stderr에 한국어 요약.
- 종료 코드: 0 = FAIL 없음, 1 = FAIL 있음, 2 = 설정 오류(허용 호스트 밖, 확인 환경변수 누락, 알 수 없는 옵션).
- `--disconnect-enabled`: handoff 경로가 켜진 상태라고 가정한다. 기본은 꺼짐 가정(handoff 404 기대).
- `--google-enabled`: Google 라우트가 켜진 상태라고 가정한다. 기본은 꺼짐이다. 꺼진 상태에서 google/* 응답이 404면 "설정 때문"이라는 근거(상태·본문 일부)를 남기고 NOT_RUN으로 둔다. 404가 아니면(500 포함) FAIL이다.

## 전제 (실행 환경)

- `--rate-limit-probe`는 같은 egress IP에서 보내야 의미가 있다. 실행 환경의 egress IP가 바뀌면 DEV DynamoDB 카운터가 `RL#login#` 버킷으로 여러 개로 나뉘어(관측: 15개, 최대 13) 429가 관측되지 않는다.
- execute 모드의 전송기(`probe-transport.mjs`)는 소켓을 동시에 1개만 쓴다(keep-alive, maxSockets 1). 유휴 상태 뒤에는 재연결될 수 있다. 결과 JSON의 `transport.socketsCreated`가 요청이 쓴 서로 다른 소켓 수다. 1이면 연결이 고정된 것이고, 2 이상이면 재연결이 있었으니 429 판정을 그대로 믿지 않는다. `HTTPS_PROXY`가 있으면 그 프록시로 CONNECT 터널을 열고 그 위에 TLS를 올린다. undici 의존성은 쓰지 않는다.
- 그래도 egress가 바뀌면 429가 없다. 그 경우 결과 메시지에 "egress IP 고정 여부 확인 필요"가 붙고 한도 판정은 확인 불가(WARN)다. 고정 IP 환경에서 다시 실행한다.
- 로그인 창이 두 번 쓰이므로(창 1: 정확 경로 한도·위조 헤더, 창 2: 정확·`//` 공유 버킷) execute에서는 각 창 앞에 60초(`LOGIN_WINDOW_WAIT_MS`, 추정값) 대기한다. 전체 실행이 약 2분 더 걸린다.
- 한도 probe 실행 중에는 같은 IP로 다른 DEV 로그인 점검을 하지 않는다.

## 안전 장치

- 허용 호스트는 `api.devai.ranikunlabs.com` 하나다. `.co` 같은 오타, http, 경로·쿼리·포트·계정 정보가 있으면 거부한다.
- 비밀번호·토큰·계정 번호 인자는 없다. 알 수 없는 옵션은 거부한다. 인증 흐름 전체는 수동 런북 몫이다.
- 전송은 `runProbe`에서 mode가 `execute`일 때만 일어난다.
- 로그인 계열 요청(한도 probe, 중복 슬래시 경계 2건)은 모두 형식이 맞는 JSON이지만 존재하지 않는 loginId다. 7개 ID로 나눠 보내 한 창에서 한 계정에 4회를 넘기지 않는다. 실제 계정·비밀번호는 쓰지 않는다.
- 중복 슬래시 경계 2건은 한도 창 앞(요청 2회)에서 보내고, 한도 창은 60초 대기 뒤에 시작한다.

## 점검 항목

| 항목 | 요청 | 판정 |
|---|---|---|
| preflight 8개 POST 경로 (`--disconnect-enabled`면 handoff 포함 9개) | OPTIONS, Origin 정확 일치, `Access-Control-Request-Headers: authorization,content-type` | 2xx + ACAO가 `https://devai.ranikunlabs.com`과 정확히 같음 + wildcard 없음 + Allow-Methods에 POST + Allow-Headers에 authorization·content-type. session/* 만 credentials `true`, 나머지는 헤더 없음 |
| 중복 슬래시 경계 (항상) | POST `//session/login`, Origin 없음 / Origin 있음 + 존재하지 않는 loginId | Origin 없음: 403 PASS, 2xx FAIL, 그 밖 WARN. Origin 있음: 401 PASS, 2xx FAIL, 그 밖 WARN |
| google/start | GET, 따라가지 않음 | 꺼짐: 404 본문이 없거나 Spring 형식이면 NOT_RUN(근거 기록). API Gateway 형식(`{"message":"Not Found"}`)이면 FAIL(라우트 누락 의심). 그 밖 상태도 FAIL. 켜짐: 3xx + Location PASS |
| google/callback | GET | 꺼짐: 404의 출처 판정은 google/start와 같다. 켜짐: 404·5xx는 FAIL, 403은 WARN, 그 밖 PASS |
| catch-all | GET unknown, GET signup | 404·403 PASS, 2xx FAIL, 그 밖은 "Tunnel 경로 존재 의심" WARN |
| handoff | POST, 본문·자격 없음 | disconnect 꺼짐 가정에서 404 PASS. 켜짐 가정에서 404·5xx는 FAIL |
| 경로 정규화 | OPTIONS + Origin으로 `session%2Flogin`, `//`, 끝 슬래시, 대문자 / GET `google/callback/` | 2xx FAIL, 404·403 PASS, 그 밖 WARN. 단 `//`의 2xx는 위 경계 두 건이 모두 PASS일 때만 WARN, 아니면 FAIL |
| 경로 정규화(점 세그먼트) | `%2e`, `..` | NOT_RUN (아래 한계 참고) |
| 보안 헤더 | callback 응답 | 꺼짐: 404 출처 판정은 google/start와 같다(Spring 형식이면 NOT_RUN, Gateway 형식이면 FAIL), 그 밖 FAIL. 켜짐: 404면 NOT_RUN, 아니면 `Cache-Control: no-store`, `Referrer-Policy: no-referrer` 확인, 없으면 WARN |
| login 한도(선택) | POST session/login 정확 경로, 존재하지 않는 loginId JSON 21회 (창 1) | 21번째 429면 PASS. 429가 하나도 없으면 WARN + "egress IP 고정 여부 확인 필요" |
| 위조 헤더(선택) | 같은 창 1에서 XFF·Forwarded·X-Real-IP·CF-Connecting-IP | 4개 모두 429면 PASS, 아니면 WARN |
| 공유 버킷(선택) | 정확 경로와 `//` 경로를 번갈아 21회 (창 2) | 21번째(정확 경로)에서 429면 PASS(두 경로가 같은 버킷). 창 1(login-21)이 PASS인데 429가 전혀 없으면 FAIL("`//`가 별도 버킷을 쓰는 우회 의심"). 창 1이 PASS가 아니면 NOT_VERIFIED(WARN, egress 사유). 더 일찍 429면 WARN |

## CORS Owner Gate 전 기대 결과

- CORS 적용은 Owner 승인 전이다. 그래서 DEV에서 가입·인증·세션 경로(`signup`, `email-verification/*`, `session/*`, `consent/*`)의 preflight는 FAIL이 나오는 것이 예상이다.
- 이 FAIL은 배포 결함이 아니라 아직 CORS가 열리지 않았다는 신호다. Owner 승인 후 CORS가 적용된 다음 같은 probe를 다시 돌린다.

## 한계 (확인하지 못한 것)

- 중복 슬래시(`//`) 2xx를 WARN으로 낮추는 근거는 platform-services 289d0a6 코드 분석이다. API Gateway가 `//`를 접어 정확 라우트로 넘기고(DEV에서 POST `//session/login`이 일반 401), Spring 방화벽은 `//`를 403으로 거부하므로 Lambda는 정규화된 경로를 받는다. 이 근거만으로는 우회 여부를 단정하지 못하므로 경계 검증을 같이 본다. Origin 없는 요청은 403(CSRF), 존재하지 않는 loginId는 401이어야 하며, 둘 중 하나라도 2xx이거나 기대와 다르면 `//` OPTIONS 2xx는 FAIL이다. 경계 검증은 상태 코드만 본다(응답 본문의 `CSRF_INVALID` 문자열은 확인하지 않는다). 다른 변형(끝 슬래시·대문자·`%2F`)은 2xx를 계속 FAIL로 본다.
- fetch는 URL의 점 세그먼트를 정규화한다. 그래서 `%2e`·`..` 경로는 보낼 수 없어 NOT_RUN으로 둔다. 수동 확인: `curl --path-as-is`로 같은 경로를 보낸다.
- 위조 헤더가 한도 버킷에 영향을 주는지는 밖에서 직접 볼 수 없다. 429 유지 여부로 간접 확인만 한다.
- 고정 egress IP가 아니면 한도 probe의 429를 관측할 수 없다. 이 경우 한도·공유 버킷 판정은 확인 불가다(WARN, NOT_VERIFIED).
- 전송기는 Node `https` Agent와 CONNECT 터널로 소켓을 1개에 고정한다. 실제 DEV 경로(프록시 CONNECT 뒤 TLS)로 한 번도 돌리지 않았다(DEV 요청 금지 조건). 로컬 가짜 프록시로 CONNECT 요청 형식과 거부 처리만 확인했다.
- 60초 로그인 창 길이와 창 리셋 방식(고정 창인지 슬라이딩 창인지)은 추정값이다. DEV에서 확인해야 한다.
- Gateway 응답 헤더 특징은 UNKNOWN이다. 상태 코드와 본문 형식만 기록한다.
- session/* 만 credentials를 허용한다는 정책은 점검 가정이다. 계약 원문(harness-foundation-docs PR #128, 고정 HEAD 997fd22)과 대조해 바뀌면 `probe-lib.mjs`의 `expectedCredentials`만 고친다.
- login 한도 20/60s는 입력 근거다(Owner 확인된 값). 존재하지 않는 loginId에 대해 서버가 어떤 상태 코드를 내는지는 DEV에서 확인해야 한다(UNKNOWN).
- Google 비활성 기본값은 platform-services 코드(컨트롤러 Bean 조건)에서 읽은 가정이다. DEV 설정 값은 이 저장소에서 확인하지 않았다(UNKNOWN). 404 근거를 detail에 남기므로, 404가 아닌 상태는 FAIL로 설정 불일치를 드러낸다.
- `--rate-limit-probe`는 이 IP를 60초 로그인 제한할 수 있다. 다른 DEV 로그인 점검과 겹치지 않는 시간에 실행한다.

## 테스트

```bash
node --test 'scripts/dev-identity-e2e/*.test.mjs'
```

- Node 22에서는 디렉터리 인자(`node --test scripts/dev-identity-e2e/`)를 받지 않으므로 글롭으로 실행한다.
- 테스트는 가짜 fetch를 쓴다. 전송기 테스트만 로컬 가짜 프록시(127.0.0.1)에 CONNECT 요청을 보내 형식과 거부 처리를 본다. DEV로 가는 요청은 없다.
- 검증 범위: 허용 호스트 거부, 실행 확인 이중 게이트(전송 0건), Google 404 근거·비404 FAIL, 중복 슬래시 경계 상호참조, 공유 버킷 판정, 창마다 60초 대기 횟수, login 본문 형식과 창별 ID당 4회 이하.
- CI 워크플로에는 아직 연결되지 않았다. 이 저장소에는 node 테스트 job이 없어 이 테스트는 CI에서 돌지 않는다. 연결은 별도 후속 작업으로 한다(이번 PR 범위 밖).
