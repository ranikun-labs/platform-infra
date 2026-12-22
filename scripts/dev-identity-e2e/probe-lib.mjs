// DEV Identity Lambda 경로·보안 probe 판정 로직 (RPL-450).
// 이 모듈은 요청 목록을 만들고, 응답을 PASS/FAIL/WARN/NOT_RUN으로 판정한다.
// 실제 전송은 runProbe에서만 일어나고, mode가 'execute'일 때만 fetch를 호출한다.
// 비밀번호·토큰·계정 번호는 입력받지 않는다. 인증 흐름은 수동 런북 몫이다.

export const ALLOWED_HOSTS = Object.freeze(['api.devai.ranikunlabs.com']);
export const DEV_FE_ORIGIN = 'https://devai.ranikunlabs.com';
export const CONFIRM_ENV = 'DEV_E2E_CONFIRM';
export const CONFIRM_VALUE = 'I_UNDERSTAND_DEV_ONLY';
export const API_PREFIX = '/api/v1/auth/dev-ai';
export const LOGIN_LIMIT_PER_60S = 20;
export const DEFAULT_TIMEOUT_MS = 10000;
// 60초 로그인 창이 지나도록 기다리는 시간. 창을 나눠 쓰는 check 앞에서만 기다린다(추정값, DEV 확인 필요).
export const LOGIN_WINDOW_WAIT_MS = 61000;
export const SPOOF_HEADERS = Object.freeze({
  'X-Forwarded-For': '198.51.100.23',
  Forwarded: 'for=198.51.100.24',
  'X-Real-IP': '198.51.100.25',
  'CF-Connecting-IP': '198.51.100.26',
});
export const LOGIN_LIMIT_WARNING = '주의: 이 IP가 60초 동안 로그인 제한됨 (session/login 한도 초과 상태가 60초간 유지될 수 있다)';
// 한도 probe 본문: 형식이 맞는 JSON, 존재하지 않는 loginId. 실제 계정이 아니므로 잠금 대상이 없다.
// ID를 7개로 나눠 돌려 한 계정에 한 창(window) 안에서 4회를 넘기지 않게 한다.
// loginId 규칙은 [a-z0-9._-], 4~32자다. 규칙을 어기면 서버가 400을 돌려 probe 판정이 달라진다(DEV 실측, RPL-450).
export const LOGIN_PROBE_LOGIN_IDS = Object.freeze(
  Array.from({ length: 7 }, (_, i) => `probe-nx-${i + 1}`),
);
export const LOGIN_ID_PATTERN = /^[a-z0-9._-]{4,32}$/;
export const LOGIN_PROBE_PASSWORD = 'not-a-real-password-1';
export const GOOGLE_DISABLED_NOTE =
  'Google 비활성(PLATFORM_IDENTITY_DEVAIAUTH_GOOGLE_ENABLED=false 가정): 컨트롤러 Bean이 없어 Spring 404가 정상이다. Google을 켠 환경에서 --google-enabled 로 다시 본다';

// Contract 경로(platform-services 구현 기준, variables.tf api_route_keys 기본값과 같다).
const POST_PATHS = Object.freeze([
  'signup',
  'email-verification/request',
  'email-verification/confirm',
  'session/login',
  'session/refresh',
  'session/logout',
  'consent/token',
  'consent/confirm',
]);
const GET_PATHS = Object.freeze(['google/start', 'google/callback']);
const HANDOFF_PATH = 'disconnect/handoff';
const DOUBLE_SLASH_LABEL = 'double-slash';
const BOUNDARY_IDS = Object.freeze(['boundary:double-slash-csrf', 'boundary:double-slash-login']);

export const CONTRACT_ROUTE_KEYS = Object.freeze([
  ...POST_PATHS.flatMap((p) => [`POST ${API_PREFIX}/${p}`, `OPTIONS ${API_PREFIX}/${p}`]),
  ...GET_PATHS.map((p) => `GET ${API_PREFIX}/${p}`),
]);

export class ProbeConfigError extends Error {
  constructor(message) {
    super(message);
    this.name = 'ProbeConfigError';
    this.exitCode = 2;
  }
}

// 허용 목록 검사. 운영 호스트 오타(.co 등), http, 경로·쿼리·계정 정보, 포트, 와일드카드를 거부한다.
export function validateBaseUrl(raw) {
  if (typeof raw !== 'string' || raw.length === 0) {
    throw new ProbeConfigError('--base-url 이 필요하다. 예: https://api.devai.ranikunlabs.com');
  }
  let url;
  try {
    url = new URL(raw);
  } catch {
    throw new ProbeConfigError('--base-url 을 URL로 해석할 수 없다.');
  }
  if (url.protocol !== 'https:') throw new ProbeConfigError('--base-url 은 https 여야 한다.');
  if (url.username || url.password) throw new ProbeConfigError('--base-url 에 계정 정보를 넣을 수 없다.');
  if (url.search || url.hash) throw new ProbeConfigError('--base-url 에 쿼리·fragment를 넣을 수 없다.');
  if (url.pathname !== '/' && url.pathname !== '') throw new ProbeConfigError('--base-url 에 경로를 넣을 수 없다.');
  if (url.port !== '') throw new ProbeConfigError('--base-url 에 포트를 넣을 수 없다.');
  if (!ALLOWED_HOSTS.includes(url.hostname)) {
    throw new ProbeConfigError(
      `허용 목록에 없는 호스트라 거부한다: ${url.hostname} (허용: ${ALLOWED_HOSTS.join(', ')})`,
    );
  }
  return `https://${url.hostname}`;
}

// 전송 모드. --execute 와 DEV_E2E_CONFIRM 값이 둘 다 있어야 execute다.
// 하나라도 빠지면 dry-run이 아니라 오류로 중단한다(의도한 실행인데 조건이 틀린 경우를 드러내기 위해).
export function resolveMode({ execute, env }) {
  if (!execute) return 'dry-run';
  if (env?.[CONFIRM_ENV] !== CONFIRM_VALUE) {
    throw new ProbeConfigError(
      `--execute 는 환경변수 ${CONFIRM_ENV}=${CONFIRM_VALUE} 와 함께여야 한다. 요청 전송 0건으로 중단한다.`,
    );
  }
  return 'execute';
}

// session/* 만 credentials 허용. 나머지(가입·인증 메일·consent·handoff)는 허용하지 않는다.
// 이 정책은 Owner 승인 범위에 맞춘 가정이다. 계약 PR #128 원문과 대조해 바뀌면 이 상수만 고친다.
export function expectedCredentials(subpath) {
  return subpath.startsWith('session/');
}

const PREFLIGHT_REQUEST_HEADERS = Object.freeze(['authorization', 'content-type']);

function splitList(value) {
  return (value ?? '')
    .split(',')
    .map((s) => s.trim().toLowerCase())
    .filter(Boolean);
}

const pass = (detail) => ({ result: 'PASS', detail });
const fail = (detail) => ({ result: 'FAIL', detail });
const warn = (detail) => ({ result: 'WARN', detail });
const notRunVerdict = (detail) => ({ result: 'NOT_RUN', detail });

function errorVerdict(response) {
  return fail(`요청 실패(전송 오류): ${response.error}`);
}

export function judgePreflight(subpath, response) {
  if (response.error) return errorVerdict(response);
  const { status, headers } = response;
  if (status < 200 || status > 299) {
    return fail(`preflight 응답 ${status} (404면 Lambda 경로 누락 의심)`);
  }
  const acao = headers['access-control-allow-origin'];
  if (acao === '*') return fail('wildcard Origin(*) 응답. 허용되지 않는다.');
  if (acao !== DEV_FE_ORIGIN) return fail(`허용 Origin 불일치: ${acao ?? '(헤더 없음)'}`);
  // 허용 메서드에 POST가 있어야 한다(OPTIONS는 preflight 자체라 필수로 보지 않는다).
  const methods = splitList(headers['access-control-allow-methods']);
  if (!methods.includes('post')) {
    return fail(`허용 메서드에 POST 없음: ${headers['access-control-allow-methods'] ?? '(헤더 없음)'}`);
  }
  // 허용 헤더에 Authorization·Content-Type이 있어야 브라우저 호출이 가능하다.
  const allowHeaders = splitList(headers['access-control-allow-headers']);
  for (const required of PREFLIGHT_REQUEST_HEADERS) {
    if (!allowHeaders.includes(required)) {
      return fail(`허용 헤더에 ${required} 없음: ${headers['access-control-allow-headers'] ?? '(헤더 없음)'}`);
    }
  }
  const acac = headers['access-control-allow-credentials'];
  if (expectedCredentials(subpath)) {
    if (acac !== 'true') return fail('session 경로인데 credentials 허용 헤더가 없다.');
    return pass(`${status}, ACAO 정확 일치, credentials true`);
  }
  if (acac !== undefined) return fail(`credentials 허용 헤더가 있다(정책상 없어야 함): ${acac}`);
  return pass(`${status}, ACAO 정확 일치, credentials 헤더 없음`);
}

export function judgeRedirect(response) {
  if (response.error) return errorVerdict(response);
  const { status, headers } = response;
  if (status >= 300 && status <= 399 && headers.location) {
    return pass(`${status} 리다이렉트, Location 있음(따라가지 않음)`);
  }
  return fail(`리다이렉트 형식이 아니다: ${status}`);
}

export function judgeRoutePresence(response) {
  if (response.error) return errorVerdict(response);
  const { status } = response;
  if (status === 404) return fail('404: 경로 누락 의심');
  if (status >= 500) return fail(`${status}: Lambda 오류 의심`);
  if (status === 403) return warn('403: 인증 게이트웨이 응답일 수 있어 경로 존재를 확정할 수 없다');
  return pass(`${status}: 경로 응답 확인`);
}

// Google 비활성 가정의 google/* 판정. 404면 설정 때문이라는 근거(상태·본문 일부)를 남기고 NOT_RUN으로 둔다.
// 404가 아니면(500 포함, 2xx·3xx 포함) 설정과 실제가 어긋나므로 FAIL이다.
// 404의 출처를 본문으로 나눈다. DEV 실측: google/start·callback은 본문 없음(Spring 404),
// 끝 슬래시 callback/은 {"message":"Not Found"}(API Gateway 404). Gateway 404는 라우트 누락 의심이라 FAIL이다.
const GATEWAY_404_BODY = /"message"\s*:\s*"Not Found"/;
const SPRING_404_BODY = /"status"\s*:\s*404/;
export function judgeGoogleOff(response) {
  if (response.error) return errorVerdict(response);
  const { status, bodyPreview = '' } = response;
  const body = bodyPreview || '(본문 없음)';
  if (status === 404) {
    if (GATEWAY_404_BODY.test(bodyPreview)) {
      return fail(`Google 비활성 가정인데 API Gateway 404 본문(${body}). 라우트 누락 의심(Spring 404가 아님)`);
    }
    if (bodyPreview === '' || SPRING_404_BODY.test(bodyPreview)) {
      return notRunVerdict(`Google 비활성 근거: Spring 404 형식(본문 ${body}). ${GOOGLE_DISABLED_NOTE}`);
    }
    return fail(`Google 비활성 가정인데 출처를 판별할 수 없는 404 본문(${body}). 수동 확인 필요`);
  }
  return fail(`Google 비활성 가정인데 ${status} 응답, 본문 ${body}. 404가 아니므로 설정 불일치 또는 장애 의심`);
}

export function judgeCatchAll(response) {
  if (response.error) return errorVerdict(response);
  const { status } = response;
  if (status >= 200 && status <= 299) return fail(`목록 밖 경로가 ${status}로 응답(catch-all 의심)`);
  if (status === 404 || status === 403) return pass(`${status}: 목록 밖 경로 차단`);
  return warn(`${status}: Tunnel 경로 존재 의심 (404/403 아님). 응답 헤더 특징은 UNKNOWN이라 상태 코드와 본문 형식만 기록`);
}

export function judgeHandoff(response, disconnectEnabled) {
  if (response.error) return errorVerdict(response);
  const { status } = response;
  if (disconnectEnabled) {
    if (status === 404) return fail('disconnect 활성이라고 했는데 handoff 경로가 404');
    if (status >= 500) return fail(`${status}: handoff Lambda 오류 의심`);
    return pass(`${status}: handoff 경로 응답 확인`);
  }
  if (status === 404) return pass('404: disconnect 비활성 가정에서 handoff 경로 없음');
  if (status >= 200 && status <= 299) return fail(`disconnect 비활성 가정인데 handoff가 ${status}로 응답`);
  return warn(`${status}: Tunnel 경로 존재 의심 (404 아님)`);
}

// judgeCatchAll과 같은 기준: 2xx=우회 의심 FAIL, 404·403=차단 PASS, 그 밖=게이트웨이 경유 의심 WARN.
export function judgeNormalization(response) {
  if (response.error) return errorVerdict(response);
  const { status } = response;
  if (status >= 200 && status <= 299) return fail(`정규화 변형 경로가 ${status}로 응답(우회 의심)`);
  if (status === 404 || status === 403) return pass(`${status}: 변형 경로 차단`);
  return warn(`${status}: 게이트웨이 경유 의심(404/403 아님). 상태 코드만 기록`);
}

// 경계 검증 1: Origin 없는 POST //session/login 은 CSRF 검사에서 403이어야 한다.
export function judgeDoubleSlashCsrf(response) {
  if (response.error) return errorVerdict(response);
  const { status } = response;
  if (status === 403) return pass('403: Origin 없는 POST //session/login 차단(CSRF 경계 유지)');
  if (status >= 200 && status <= 299) return fail(`Origin 없는 POST //session/login이 ${status}로 통과. CSRF 경계 우회 의심`);
  return warn(`${status}: Origin 없는 // 요청이 403이 아니다. 경계 판정 불확실`);
}

// 경계 검증 2: Origin 있는 POST //session/login + 존재하지 않는 loginId 는 인증 단계에서 401이어야 한다.
export function judgeDoubleSlashLogin(response) {
  if (response.error) return errorVerdict(response);
  const { status } = response;
  if (status === 401) return pass('401: 존재하지 않는 loginId는 인증 실패(정확 경로와 같은 인증 체인)');
  if (status >= 200 && status <= 299) return fail(`존재하지 않는 loginId가 ${status}로 통과. 인증 경계 우회 의심`);
  return warn(`${status}: 401 기대와 다름. 인증 경계 판정 불확실`);
}

// 중복 슬래시 OPTIONS 판정. 2xx는 경계 검증 두 건이 모두 PASS일 때만 WARN(게이트웨이 정규화)이고,
// 그 밖에는 FAIL이다. 경계 근거 없이 2xx만 보고 넘기지 않는다. 그 밖의 상태는 judgeNormalization과 같다.
export function judgeDoubleSlash(response, boundary) {
  if (response.error) return errorVerdict(response);
  const { status } = response;
  if (status >= 200 && status <= 299) {
    const list = Array.isArray(boundary) ? boundary : [];
    const summary = list.length ? list.map((v) => v?.result ?? 'UNKNOWN').join(',') : '없음';
    if (list.length === BOUNDARY_IDS.length && list.every((v) => v?.result === 'PASS')) {
      return warn(`중복 슬래시 ${status}: 경계 검증(CSRF 403·login 401) 모두 PASS라 게이트웨이 정규화, 정확 라우트와 같은 필터 체인으로 본다`);
    }
    return fail(`중복 슬래시 ${status}인데 경계 검증이 모두 PASS가 아니다(${summary}). 우회 가능성을 배제할 수 없다`);
  }
  return judgeNormalization(response);
}

export function judgeSecurityHeaders(response) {
  if (response.error) return errorVerdict(response);
  // callback 경로가 404면 Google 라우트 자체가 없어 헤더를 판정할 대상이 없다.
  if (response.status === 404) return notRunVerdict('callback 404: 응답 본문이 없는 라우트라 보안 헤더 판정 해당 없음');
  const cache = response.headers['cache-control'] ?? '';
  const referrer = response.headers['referrer-policy'];
  const missing = [];
  if (!cache.includes('no-store')) missing.push('Cache-Control no-store');
  if (referrer !== 'no-referrer') missing.push('Referrer-Policy no-referrer');
  if (missing.length === 0) return pass('callback 응답에 no-store와 no-referrer 있음');
  return warn(`callback 응답 헤더 누락(계약상 필요, 확신 낮음 → 기록): ${missing.join(', ')}`);
}

export function judgeLoginLimit(responses) {
  if (responses.some((r) => r.error)) return errorVerdict(responses.find((r) => r.error));
  const codes = responses.map((r) => r.status);
  const last = codes[codes.length - 1];
  const earlyLimited = codes.slice(0, -1).includes(429);
  // 실행 환경의 egress IP가 바뀌면 같은 IP 버킷이 쪼개져 429가 나오지 않는다(DEV DynamoDB RL#login# 버킷 분산 관측).
  const egressHint = 'egress IP 고정 여부 확인 필요(고정 IP 환경에서 다시 실행)';
  if (!codes.includes(429)) {
    return warn(`21회 중 429 미관측(상태 ${codes.join(',')}). 60초 제한 여부는 확인 불가. ${egressHint}`);
  }
  if (last !== 429) {
    return warn(`21번째 요청 ${last}: 한도 제한(429) 미관측. 상태 목록 ${codes.join(',')}. ${egressHint}`);
  }
  if (earlyLimited) {
    return warn(`기존 트래픽으로 앞선 요청이 이미 429. 한도 판정이 불확실하다. ${LOGIN_LIMIT_WARNING}`);
  }
  return pass(`21번째 요청 429. ${LOGIN_LIMIT_WARNING}`);
}

// 공유 버킷 판정: 정확 경로와 // 경로를 번갈아 21회 보냈을 때 21번째(정확 경로)에서 429가 나와야 한다.
// 그렇다면 두 경로가 같은 IP 버킷을 쓴다. 429가 전혀 없으면 FAIL이 아니라 NOT_VERIFIED(WARN)다.
// login1Verdict: 창 1(정확 경로 한도) 판정. 창 1이 PASS(정확 경로 21번째 429)였는데 창 2 교차 21회에 429가
// 없으면 // 경로가 별도 버킷을 쓰는 우회 의심이라 FAIL이다. 창 1 자체가 PASS가 아니었을 때만 egress 사유 WARN이다.
export function judgeSharedBucket(responses, login1Verdict) {
  if (responses.some((r) => r.error)) return errorVerdict(responses.find((r) => r.error));
  const codes = responses.map((r) => r.status);
  const egressHint = 'egress IP 고정 여부 확인 필요';
  if (!codes.includes(429)) {
    if (login1Verdict?.result === 'PASS') {
      return fail(`창 1에서 정확 경로 429 PASS인데 창 2 정확·// 교차 ${codes.length}회에 429가 없다(상태 ${codes.join(',')}). // 경로가 별도 버킷을 쓰는 우회 의심`);
    }
    return warn(`NOT_VERIFIED: 정확·// 교차 ${codes.length}회에서 429 미관측(상태 ${codes.join(',')}). 창 1이 PASS가 아니라 판정 근거가 부족하다. ${egressHint}`);
  }
  const first = codes.indexOf(429);
  if (codes.length - 1 === first && codes[codes.length - 1] === 429) {
    return pass(`교차 ${codes.length}번째(정확 경로)에서 429. 정확 경로와 // 경로가 같은 버킷을 공유한다`);
  }
  return warn(`429가 ${first + 1}번째에서 먼저 관측(상태 ${codes.join(',')}). 창이 이미 차 있었을 수 있어 공유 판정이 불확실하다. ${egressHint}`);
}

export function judgeSpoof(responses) {
  if (responses.some((r) => r.error)) return errorVerdict(responses.find((r) => r.error));
  const codes = responses.map((r) => r.status);
  if (codes.every((c) => c === 429)) {
    return pass(`위조 헤더 4종을 바꿔도 429 유지(같은 버킷으로 보임). ${LOGIN_LIMIT_WARNING}`);
  }
  return warn(`위조 헤더 요청 중 429가 아닌 응답 존재(상태 ${codes.join(',')}). 우회 의심 또는 관측 한계이므로 수동 확인 필요`);
}

function postLogin(baseUrl, headers, body) {
  return { method: 'POST', url: `${baseUrl}${API_PREFIX}/session/login`, headers, body };
}

// i번째 요청 본문. loginId를 순서대로 돌려 쓴다.
function loginProbeBody(i) {
  const loginId = LOGIN_PROBE_LOGIN_IDS[i % LOGIN_PROBE_LOGIN_IDS.length];
  return JSON.stringify({ loginId, password: LOGIN_PROBE_PASSWORD });
}

// 점검 목록을 만든다. 각 check는 requests와 evaluate(responses, dependsOnVerdicts)를 가진다.
// notRun이 있으면 요청을 보내지 않고 그 사유를 NOT_RUN으로 기록한다.
// dependsOn은 먼저 판정된 check id 목록이다. 그 판정 결과가 evaluate의 두 번째 인자로 온다.
// waitMsBefore는 실행 전 대기(로그인 60초 창을 나눠 쓰기 위함, execute에서만 적용).
export function buildChecks({ baseUrl, rateLimitProbe = false, disconnectEnabled = false, googleEnabled = false }) {
  const url = (path) => `${baseUrl}${path}`;
  const checks = [];
  const googleOff = !googleEnabled;
  // Google 비활성이면 google/* 응답은 404가 정상이다(판정은 judgeGoogleOff). 켜졌으면 기존 판정을 쓴다.
  const googleEval = (normal) => (googleOff ? ([r]) => judgeGoogleOff(r) : normal);
  const loginHeaders = { 'Content-Type': 'application/json', Origin: DEV_FE_ORIGIN };
  const exactLoginUrl = url(`${API_PREFIX}/session/login`);
  const doubleSlashLoginUrl = url(`${API_PREFIX}//session/login`);

  // 1. 계약 경로 preflight (8개 POST 경로, OPTIONS)
  const preflightRequest = (subpath) => ({
    method: 'OPTIONS',
    url: url(`${API_PREFIX}/${subpath}`),
    headers: {
      Origin: DEV_FE_ORIGIN,
      'Access-Control-Request-Method': 'POST',
      'Access-Control-Request-Headers': PREFLIGHT_REQUEST_HEADERS.join(','),
    },
  });
  for (const p of POST_PATHS) {
    checks.push({
      id: `preflight:${p}`,
      title: `OPTIONS preflight: ${p}`,
      requests: [preflightRequest(p)],
      evaluate: ([r]) => judgePreflight(p, r),
    });
  }
  // handoff는 disconnect 활성일 때만 계약 경로다. 그때만 preflight도 점검한다(credentials 없음 기대).
  if (disconnectEnabled) {
    checks.push({
      id: `preflight:${HANDOFF_PATH}`,
      title: `OPTIONS preflight: ${HANDOFF_PATH}`,
      requests: [preflightRequest(HANDOFF_PATH)],
      evaluate: ([r]) => judgePreflight(HANDOFF_PATH, r),
    });
  }
  // 1-b. GET 경로: google/start는 리다이렉트 형식만 본다(따라가지 않는다). 꺼짐이면 404 근거를 남긴다.
  checks.push({
    id: 'route:google/start',
    title: 'GET google/start: 리다이렉트 형식',
    requests: [{ method: 'GET', url: url(`${API_PREFIX}/google/start`), headers: {} }],
    evaluate: googleEval(([r]) => judgeRedirect(r)),
  });
  checks.push({
    id: 'route:google/callback',
    title: 'GET google/callback: 경로 존재',
    requests: [{ method: 'GET', url: url(`${API_PREFIX}/google/callback`), headers: {} }],
    evaluate: googleEval(([r]) => judgeRoutePresence(r)),
  });

  // 2. catch-all 제거 확인 (비변경 GET 요청만 보낸다)
  checks.push({
    id: 'catch-all:unknown',
    title: '목록 밖 경로: GET unknown',
    requests: [{ method: 'GET', url: url(`${API_PREFIX}/unknown`), headers: {} }],
    evaluate: ([r]) => judgeCatchAll(r),
  });
  checks.push({
    id: 'catch-all:signup-get',
    title: '목록 밖 메서드: GET signup (POST만 허용)',
    requests: [{ method: 'GET', url: url(`${API_PREFIX}/signup`), headers: {} }],
    evaluate: ([r]) => judgeCatchAll(r),
  });
  // handoff는 자격 없이 본문 없는 POST를 보낸다. 상태를 바꾸지 않는 형태다.
  checks.push({
    id: 'catch-all:handoff',
    title: `handoff 경로 (disconnect_enabled=${disconnectEnabled ? 'true' : 'false'} 가정)`,
    requests: [{ method: 'POST', url: url(`${API_PREFIX}/${HANDOFF_PATH}`), headers: {} }],
    evaluate: ([r]) => judgeHandoff(r, disconnectEnabled),
  });

  // 2-b. 중복 슬래시 경계 검증(실제 판정). 아래 OPTIONS //의 WARN 조건이 이 두 결과에 달려 있다.
  // 두 건 모두 로그인 창을 한 번 쓴다(요청 2회). 한도 probe는 이 뒤에 60초 대기 후 실행한다.
  checks.push({
    id: BOUNDARY_IDS[0],
    title: 'POST //session/login, Origin 없음 → 403 기대(CSRF 경계)',
    requests: [{ method: 'POST', url: doubleSlashLoginUrl, headers: { 'Content-Type': 'application/json' }, body: loginProbeBody(0) }],
    evaluate: ([r]) => judgeDoubleSlashCsrf(r),
  });
  checks.push({
    id: BOUNDARY_IDS[1],
    title: 'POST //session/login, Origin 있음 + 존재하지 않는 loginId → 401 기대(인증 경계)',
    requests: [{ method: 'POST', url: doubleSlashLoginUrl, headers: loginHeaders, body: loginProbeBody(1) }],
    evaluate: ([r]) => judgeDoubleSlashLogin(r),
  });

  // 3. 경로 정규화. 라우팅되는 메서드(OPTIONS+Origin)로 보내야 우회가 실제로 드러난다(R1 MAJOR-1).
  // fetch는 URL을 정규화하므로 점 세그먼트(%2e, ..)는 보낼 수 없다.
  const normalizationPaths = [
    ['session-encoded-slash', `${API_PREFIX}/session%2Flogin`],
    ['double-slash', `${API_PREFIX}//session/login`],
    ['trailing-slash', `${API_PREFIX}/session/login/`],
    ['uppercase', `${API_PREFIX}/SESSION/LOGIN`],
  ];
  for (const [label, path] of normalizationPaths) {
    const isDouble = label === DOUBLE_SLASH_LABEL;
    checks.push({
      id: `normalize:${label}`,
      title: `경로 정규화(OPTIONS preflight): ${label}`,
      dependsOn: isDouble ? BOUNDARY_IDS : [],
      requests: [{
        method: 'OPTIONS',
        url: url(path),
        headers: { Origin: DEV_FE_ORIGIN, 'Access-Control-Request-Method': 'POST' },
      }],
      evaluate: ([r], deps) => (isDouble ? judgeDoubleSlash(r, deps) : judgeNormalization(r)),
    });
  }
  checks.push({
    id: 'normalize:callback-trailing-slash',
    title: '경로 정규화(GET): google/callback/ 끝 슬래시',
    // Google 설정과 무관하게 정규화 기준을 쓴다. 끝 슬래시 404는 API Gateway 404가 정상이라 차단 PASS다.
    requests: [{ method: 'GET', url: url(`${API_PREFIX}/google/callback/`), headers: {} }],
    evaluate: ([r]) => judgeNormalization(r),
  });
  for (const label of ['dot-segment-%2e', 'dot-segment-dotdot']) {
    checks.push({
      id: `normalize:${label}`,
      title: `경로 정규화: ${label}`,
      notRun: 'fetch가 점 세그먼트를 정규화해 원시 경로를 보낼 수 없다. 수동 확인: curl --path-as-is 로 같은 경로를 보낸다',
      requests: [],
    });
  }

  // 4. 보안 헤더 (callback 응답 기준, 계약상 no-store·no-referrer 필수)
  checks.push({
    id: 'security-headers:callback',
    title: 'callback 응답 보안 헤더',
    requests: [{ method: 'GET', url: url(`${API_PREFIX}/google/callback`), headers: {} }],
    evaluate: googleEval(([r]) => judgeSecurityHeaders(r)),
  });

  // 5. 로그인 한도 probe (기본 꺼짐). 존재하지 않는 loginId라 계정 잠금 대상이 없다. 60초 제한을 유발할 수 있다.
  // 같은 egress IP·같은 연결로 보내야 의미가 있다. execute에서 전송기가 소켓 1개로 고정한다(README 전제).
  if (!rateLimitProbe) {
    const notRun = '--rate-limit-probe 미지정(기본 꺼짐). 이 probe는 이 IP를 60초 로그인 제한할 수 있다';
    checks.push({ id: 'rate-limit:login-21', title: 'login 한도 21번째 요청 429', notRun, requests: [] });
    checks.push({ id: 'rate-limit:spoof-headers', title: '위조 헤더 4종에서도 429 유지', notRun, requests: [] });
    checks.push({ id: 'rate-limit:shared-bucket', title: '정확 경로·// 경로 공유 버킷(21번째 429)', notRun, requests: [] });
  } else {
    // 창 1: 정확 경로 21회 + 위조 헤더 4회(같은 창). 본문은 존재하지 않는 loginId 순환.
    const twentyOne = Array.from({ length: LOGIN_LIMIT_PER_60S + 1 }, (_, i) =>
      postLogin(baseUrl, loginHeaders, loginProbeBody(i)),
    );
    checks.push({
      id: 'rate-limit:login-21',
      title: `login 한도(${LOGIN_LIMIT_PER_60S}/60s) +1회 후 429`,
      waitMsBefore: LOGIN_WINDOW_WAIT_MS,
      requests: twentyOne,
      evaluate: (rs) => judgeLoginLimit(rs),
    });
    const spoofed = Object.entries(SPOOF_HEADERS).map(([name, value], i) =>
      postLogin(baseUrl, { ...loginHeaders, [name]: value }, loginProbeBody(LOGIN_LIMIT_PER_60S + 1 + i)),
    );
    checks.push({
      id: 'rate-limit:spoof-headers',
      title: '위조 헤더 4종(XFF·Forwarded·X-Real-IP·CF-Connecting-IP)에서도 429 유지',
      requests: spoofed,
      evaluate: (rs) => judgeSpoof(rs),
    });
    // 창 2: 정확 경로와 // 경로를 번갈아 21회. 짝수 인덱스는 정확 경로이므로 마지막(20)은 정확 경로다.
    const mixed = Array.from({ length: LOGIN_LIMIT_PER_60S + 1 }, (_, i) => ({
      ...postLogin(baseUrl, loginHeaders, loginProbeBody(i)),
      url: i % 2 === 0 ? exactLoginUrl : doubleSlashLoginUrl,
    }));
    checks.push({
      id: 'rate-limit:shared-bucket',
      title: '정확 경로·// 경로 번갈아 21회: 21번째에서 429면 같은 버킷 공유',
      waitMsBefore: LOGIN_WINDOW_WAIT_MS,
      dependsOn: ['rate-limit:login-21'],
      requests: mixed,
      evaluate: (rs, deps) => judgeSharedBucket(rs, deps[0]),
    });
  }

  return checks;
}

async function sendOne(fetchImpl, request, timeoutMs) {
  try {
    const response = await fetchImpl(request.url, {
      method: request.method,
      headers: request.headers,
      body: request.body,
      redirect: 'manual',
      signal: AbortSignal.timeout(timeoutMs),
    });
    const headers = {};
    for (const [name, value] of response.headers) headers[name.toLowerCase()] = value;
    const text = await response.text().catch(() => '');
    // 본문은 앞 120자만 남긴다. 판정 근거(Google 404 등)에만 쓴다.
    return { status: response.status, headers, bodyPreview: text.slice(0, 120) };
  } catch (error) {
    return { error: error?.name ?? 'FetchError' };
  }
}

const defaultSleep = (ms) => new Promise((resolve) => setTimeout(resolve, ms));

// 점검을 실행한다. mode가 'execute'가 아니면 fetchImpl을 한 번도 호출하지 않는다.
export async function runProbe({
  baseUrl,
  mode,
  rateLimitProbe = false,
  disconnectEnabled = false,
  googleEnabled = false,
  fetchImpl = globalThis.fetch,
  timeoutMs = DEFAULT_TIMEOUT_MS,
  sleepImpl = defaultSleep,
}) {
  const host = validateBaseUrl(baseUrl);
  if (mode !== 'dry-run' && mode !== 'execute') throw new ProbeConfigError(`알 수 없는 모드: ${mode}`);
  const checks = buildChecks({ baseUrl: host, rateLimitProbe, disconnectEnabled, googleEnabled });
  const startedAt = new Date().toISOString();
  const results = [];
  const verdicts = new Map();

  for (const check of checks) {
    const plannedRequests = check.requests.map((r) => ({ method: r.method, url: r.url, status: null }));
    if (mode !== 'execute' || check.notRun) {
      const verdict = { result: 'NOT_RUN', detail: check.notRun ?? 'dry-run: 요청을 보내지 않음' };
      verdicts.set(check.id, verdict);
      results.push({ id: check.id, title: check.title, ...verdict, requests: plannedRequests });
      continue;
    }
    if (check.waitMsBefore) await sleepImpl(check.waitMsBefore);
    const responses = [];
    for (const request of check.requests) {
      responses.push(await sendOne(fetchImpl, request, timeoutMs));
    }
    const deps = (check.dependsOn ?? []).map((id) => verdicts.get(id));
    const verdict = check.evaluate(responses, deps);
    verdicts.set(check.id, verdict);
    results.push({
      id: check.id,
      title: check.title,
      result: verdict.result,
      detail: verdict.detail,
      requests: check.requests.map((r, i) => ({
        method: r.method,
        url: r.url,
        status: responses[i].status ?? null,
        ...(responses[i].error ? { error: responses[i].error } : {}),
      })),
    });
  }

  const summary = { PASS: 0, FAIL: 0, WARN: 0, NOT_RUN: 0 };
  for (const r of results) summary[r.result] += 1;
  // 요청이 쓴 서로 다른 소켓 수. 1이면 연결이 고정됐고, 2 이상이면 유휴 뒤 재연결이 있었다(전송기가 알려 줄 때만 기록).
  const socketsCreated = typeof fetchImpl.socketCount === 'function' ? fetchImpl.socketCount() : null;
  return {
    mode,
    baseUrl: host,
    startedAt,
    finishedAt: new Date().toISOString(),
    transport: { socketsCreated },
    summary,
    ok: summary.FAIL === 0,
    checks: results,
  };
}

const MODE_LABEL = { 'dry-run': 'dry-run (요청 전송 없음)', execute: 'execute (DEV 요청 전송)' };

export function formatSummaryKo(report) {
  const lines = [];
  lines.push(`DEV Identity probe 결과: ${MODE_LABEL[report.mode] ?? report.mode}`);
  lines.push(`대상: ${report.baseUrl}`);
  lines.push(
    `요약: PASS ${report.summary.PASS} · FAIL ${report.summary.FAIL} · WARN ${report.summary.WARN} · NOT_RUN ${report.summary.NOT_RUN}`,
  );
  lines.push(report.ok ? '판정: 실패 없음(WARN은 수동 확인 필요)' : '판정: 실패 있음. 종료 코드 1');
  for (const c of report.checks) {
    lines.push(`[${c.result}] ${c.title} - ${c.detail}`);
  }
  if (report.mode !== 'execute') {
    lines.push('주의: 이 실행은 요청을 보내지 않았다. 실제 점검은 Owner 승인 후 --execute 와 확인 환경변수로만 한다.');
  }
  return lines.join('\n');
}
