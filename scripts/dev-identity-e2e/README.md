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

# 3. (선택, 기본 꺼짐) login 한도 probe. 이 IP가 60초 동안 로그인 제한됨.
DEV_E2E_CONFIRM=I_UNDERSTAND_DEV_ONLY node scripts/dev-identity-e2e/probe.mjs \
  --base-url https://api.devai.ranikunlabs.com --execute --rate-limit-probe
```

- 결과: stdout에 JSON(항목별 PASS·FAIL·WARN·NOT_RUN), stderr에 한국어 요약.
- 종료 코드: 0 = FAIL 없음, 1 = FAIL 있음, 2 = 설정 오류(허용 호스트 밖, 확인 환경변수 누락, 알 수 없는 옵션).
- `--disconnect-enabled`: handoff 경로가 켜진 상태라고 가정한다. 기본은 꺼짐 가정(handoff 404 기대).

## 안전 장치

- 허용 호스트는 `api.devai.ranikunlabs.com` 하나다. `.co` 같은 오타, http, 경로·쿼리·포트·계정 정보가 있으면 거부한다.
- 비밀번호·토큰·계정 번호 인자는 없다. 알 수 없는 옵션은 거부한다. 인증 흐름 전체는 수동 런북 몫이다.
- 전송은 `runProbe`에서 mode가 `execute`일 때만 일어난다.

## 점검 항목

| 항목 | 요청 | 판정 |
|---|---|---|
| preflight 8개 POST 경로 (`--disconnect-enabled`면 handoff 포함 9개) | OPTIONS, Origin 정확 일치, `Access-Control-Request-Headers: authorization,content-type` | 2xx + ACAO가 `https://devai.ranikunlabs.com`과 정확히 같음 + wildcard 없음 + Allow-Methods에 POST + Allow-Headers에 authorization·content-type. session/* 만 credentials `true`, 나머지는 헤더 없음 |
| google/start | GET, 따라가지 않음 | 3xx + Location |
| google/callback | GET | 404·5xx는 FAIL, 403은 WARN, 그 밖은 PASS |
| catch-all | GET unknown, GET signup | 404·403 PASS, 2xx FAIL, 그 밖은 "Tunnel 경로 존재 의심" WARN |
| handoff | POST, 본문·자격 없음 | disconnect 꺼짐 가정에서 404 PASS. 켜짐 가정에서 404·5xx는 FAIL |
| 경로 정규화 | OPTIONS + Origin으로 `session%2Flogin`, `//`, 끝 슬래시, 대문자 / GET `google/callback/` | 2xx FAIL, 404·403 PASS, 그 밖(401·405·5xx 등) WARN("게이트웨이 경유 의심") |
| 경로 정규화(점 세그먼트) | `%2e`, `..` | NOT_RUN (아래 한계 참고) |
| 보안 헤더 | callback 응답 | `Cache-Control: no-store`, `Referrer-Policy: no-referrer`. 없으면 WARN(기록) |
| login 한도(선택) | POST session/login 잘못된 본문 21회 | 21번째 429면 PASS |
| 위조 헤더(선택) | 같은 요청에 XFF·Forwarded·X-Real-IP·CF-Connecting-IP | 4개 모두 429면 PASS, 아니면 WARN |

## CORS Owner Gate 전 기대 결과

- CORS 적용은 Owner 승인 전이다. 그래서 DEV에서 가입·인증·세션 경로(`signup`, `email-verification/*`, `session/*`, `consent/*`)의 preflight는 FAIL이 나오는 것이 예상이다.
- 이 FAIL은 배포 결함이 아니라 아직 CORS가 열리지 않았다는 신호다. Owner 승인 후 CORS가 적용된 다음 같은 probe를 다시 돌린다.

## 한계 (확인하지 못한 것)

- fetch는 URL의 점 세그먼트를 정규화한다. 그래서 `%2e`·`..` 경로는 보낼 수 없어 NOT_RUN으로 둔다. 수동 확인: `curl --path-as-is`로 같은 경로를 보낸다.
- 위조 헤더가 한도 버킷에 영향을 주는지는 밖에서 직접 볼 수 없다. 429 유지 여부로 간접 확인만 한다.
- Gateway 응답 헤더 특징은 UNKNOWN이다. 상태 코드와 본문 형식만 기록한다.
- session/* 만 credentials를 허용한다는 정책은 점검 가정이다. 계약 원문(harness-foundation-docs PR #128, 고정 HEAD 997fd22)과 대조해 바뀌면 `probe-lib.mjs`의 `expectedCredentials`만 고친다.
- login 한도 20/60s는 입력 근거다(Owner 확인된 값). 서버가 잘못된 본문에 400을 내는지는 DEV에서 확인해야 한다(UNKNOWN).
- `--rate-limit-probe`는 이 IP를 60초 로그인 제한할 수 있다. 다른 DEV 로그인 점검과 겹치지 않는 시간에 실행한다.

## 테스트

```bash
node --test 'scripts/dev-identity-e2e/*.test.mjs'
```

- Node 22에서는 디렉터리 인자(`node --test scripts/dev-identity-e2e/`)를 받지 않으므로 글롭으로 실행한다.
- 테스트는 가짜 fetch를 쓴다. 허용 호스트 거부, 실행 확인 이중 게이트(전송 0건), 판정 규칙(200=FAIL, 404=PASS, 429 판정 등)을 검증한다.
- CI 워크플로에는 아직 연결되지 않았다. 이 저장소에는 node 테스트 job이 없어 이 테스트는 CI에서 돌지 않는다. 연결은 별도 후속 작업으로 한다(이번 PR 범위 밖).
