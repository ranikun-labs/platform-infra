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
export const SPOOF_HEADERS = Object.freeze({
  'X-Forwarded-For': '198.51.100.23',
  Forwarded: 'for=198.51.100.24',
  'X-Real-IP': '198.51.100.25',
  'CF-Connecting-IP': '198.51.100.26',
});
export const LOGIN_LIMIT_WARNING = '주의: 이 IP가 60초 동안 로그인 제한됨 (session/login 한도 초과 상태가 60초간 유지될 수 있다)';
// 한도 probe 본문: 형식이 맞는 JSON, 존재하지 않는 loginId. 실제 계정이 아니므로 잠금 대상이 없다.
// ID를 7개로 나눠 돌려 한 계정에 10회 이상 쌓이지 않게 한다(25회 / 7 = 최대 4회).
export const LOGIN_PROBE_LOGIN_IDS = Object.freeze(
  Array.from({ length: 7 }, (_, i) => `probe-nonexistent-${i + 1}@example.invalid`),
);
export const LOGIN_PROBE_PASSWORD = 'not-a-real-password';
export const GOOGLE_DISABLED_NOTE =
  'Google 비활성(PLATFORM_IDENTITY_DEVAIAUTH_GOOGLE_ENABLED=false 가정): 컨트롤러 Bean이 없어 Spring 404가 정상이다. Google을 켠 환경에서 --google-enabled 로 다시 본다';
// 정규화 변형 중 중복 슬래시 한 건만 별도 기준을 쓴다(아래 judgeDoubleSlash 주석 참고).
const DOUBLE_SLASH_LABEL = 'double-slash';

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

// 중복 슬래시(//)는 API Gateway가 접어 정확 라우트로 넘긴다(DEV 관측: POST //session/login 이 일반 401 응답,
// Spring 방화벽은 //를 403으로 거부하므로 Lambda는 정규화된 경로를 받는다). 그래서 2xx는 우회가 아니라
// 게이트웨이 정규화로 본다. 우회 여부를 가르는 근거는 정확 라우트와 같은 필터 체인을 타는지뿐이다.
export function judgeDoubleSlash(response) {
  if (response.error) return errorVerdict(response);
  const { status } = response;
  if (status >= 200 && status <= 299) {
    return warn(`중복 슬래시 경로가 ${status}로 응답. 게이트웨이 정규화, 정확 라우트와 같은 필터 체인으로 본다(우회 아님, 근거는 README 한계 절)`);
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
  // 실행 환경의 egress IP가 바뀌면 같은 IP 버킷이 쪼개져 429가 나오지 않는다(DEV DynamoDB RL#login# 버킷 15개 분산 관측).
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

// 점검 목록을 만든다. 각 check는 requests와 evaluate(responses)를 가진다.
// notRun이 있으면 요청을 보내지 않고 그 사유를 NOT_RUN으로 기록한다.
export function buildChecks({ baseUrl, rateLimitProbe = false, disconnectEnabled = false, googleEnabled = false }) {
  const url = (path) => `${baseUrl}${path}`;
  const checks = [];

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
  // Google 비활성이면 컨트롤러 Bean이 없어 google/* 는 Spring 404가 정상이다. 그래서 판정하지 않고 NOT_RUN으로 둔다.
  // 요청 목록(requests)은 남겨 두어 무엇을 켜면 보내지는지 보이게 한다. 실제 전송은 runProbe가 notRun이면 건너뛴다.
  const googleNotRun = googleEnabled ? undefined : GOOGLE_DISABLED_NOTE;
  // 1-b. GET 경로: google/start는 리다이렉트 형식만 본다(따라가지 않는다).
  checks.push({
    id: 'route:google/start',
    title: 'GET google/start: 리다이렉트 형식',
    notRun: googleNotRun,
    requests: [{ method: 'GET', url: url(`${API_PREFIX}/google/start`), headers: {} }],
    evaluate: ([r]) => judgeRedirect(r),
  });
  checks.push({
    id: 'route:google/callback',
    title: 'GET google/callback: 경로 존재',
    notRun: googleNotRun,
    requests: [{ method: 'GET', url: url(`${API_PREFIX}/google/callback`), headers: {} }],
    evaluate: ([r]) => judgeRoutePresence(r),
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

  // 3. 경로 정규화. 라우팅되는 메서드(OPTIONS+Origin)로 보내야 우회가 실제로 드러난다(R1 MAJOR-1).
  // fetch는 URL을 정규화하므로 점 세그먼트(%2e, ..)는 보낼 수 없다.
  const normalizationPaths = [
    ['session-encoded-slash', `${API_PREFIX}/session%2Flogin`],
    ['double-slash', `${API_PREFIX}//session/login`],
    ['trailing-slash', `${API_PREFIX}/session/login/`],
    ['uppercase', `${API_PREFIX}/SESSION/LOGIN`],
  ];
  for (const [label, path] of normalizationPaths) {
    checks.push({
      id: `normalize:${label}`,
      title: `경로 정규화(OPTIONS preflight): ${label}`,
      requests: [{
        method: 'OPTIONS',
        url: url(path),
        headers: { Origin: DEV_FE_ORIGIN, 'Access-Control-Request-Method': 'POST' },
      }],
      evaluate: ([r]) => (label === DOUBLE_SLASH_LABEL ? judgeDoubleSlash(r) : judgeNormalization(r)),
    });
  }
  checks.push({
    id: 'normalize:callback-trailing-slash',
    title: '경로 정규화(GET): google/callback/ 끝 슬래시',
    // Google 비활성이면 404가 "차단"으로 잘못 PASS되므로 google/callback과 함께 NOT_RUN으로 둔다.
    notRun: googleNotRun,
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
    notRun: googleNotRun,
    requests: [{ method: 'GET', url: url(`${API_PREFIX}/google/callback`), headers: {} }],
    evaluate: ([r]) => judgeSecurityHeaders(r),
  });

  // 5. 로그인 한도 probe (기본 꺼짐). 존재하지 않는 loginId라 계정 잠금 대상이 없다. 60초 제한을 유발할 수 있다.
  // 같은 egress IP에서 보내야 의미가 있다. 고정 IP 환경에서 실행한다(README 전제).
  if (!rateLimitProbe) {
    const notRun = '--rate-limit-probe 미지정(기본 꺼짐). 이 probe는 이 IP를 60초 로그인 제한할 수 있다';
    checks.push({ id: 'rate-limit:login-21', title: 'login 한도 21번째 요청 429', notRun, requests: [] });
    checks.push({ id: 'rate-limit:spoof-headers', title: '위조 헤더 4종에서도 429 유지', notRun, requests: [] });
  } else {
    const loginHeaders = { 'Content-Type': 'application/json', Origin: DEV_FE_ORIGIN };
    const twentyOne = Array.from({ length: LOGIN_LIMIT_PER_60S + 1 }, (_, i) =>
      postLogin(baseUrl, loginHeaders, loginProbeBody(i)),
    );
    checks.push({
      id: 'rate-limit:login-21',
      title: `login 한도(${LOGIN_LIMIT_PER_60S}/60s) +1회 후 429`,
      requests: twentyOne,
      evaluate: (rs) => judgeLoginLimit(rs),
    });
    // 위조 헤더 요청도 이어서 ID를 돌린다(21 + 4 = 25회, ID당 최대 4회).
    const spoofed = Object.entries(SPOOF_HEADERS).map(([name, value], i) =>
      postLogin(baseUrl, { ...loginHeaders, [name]: value }, loginProbeBody(LOGIN_LIMIT_PER_60S + 1 + i)),
    );
    checks.push({
      id: 'rate-limit:spoof-headers',
      title: '위조 헤더 4종(XFF·Forwarded·X-Real-IP·CF-Connecting-IP)에서도 429 유지',
      requests: spoofed,
      evaluate: (rs) => judgeSpoof(rs),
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
    await response.arrayBuffer().catch(() => {});
    return { status: response.status, headers };
  } catch (error) {
    return { error: error?.name ?? 'FetchError' };
  }
}

// 점검을 실행한다. mode가 'execute'가 아니면 fetchImpl을 한 번도 호출하지 않는다.
export async function runProbe({
  baseUrl,
  mode,
  rateLimitProbe = false,
  disconnectEnabled = false,
  googleEnabled = false,
  fetchImpl = globalThis.fetch,
  timeoutMs = DEFAULT_TIMEOUT_MS,
}) {
  const host = validateBaseUrl(baseUrl);
  if (mode !== 'dry-run' && mode !== 'execute') throw new ProbeConfigError(`알 수 없는 모드: ${mode}`);
  const checks = buildChecks({ baseUrl: host, rateLimitProbe, disconnectEnabled, googleEnabled });
  const startedAt = new Date().toISOString();
  const results = [];

  for (const check of checks) {
    const plannedRequests = check.requests.map((r) => ({ method: r.method, url: r.url, status: null }));
    if (mode !== 'execute' || check.notRun) {
      results.push({
        id: check.id,
        title: check.title,
        result: 'NOT_RUN',
        detail: check.notRun ?? 'dry-run: 요청을 보내지 않음',
        requests: plannedRequests,
      });
      continue;
    }
    const responses = [];
    for (const request of check.requests) {
      responses.push(await sendOne(fetchImpl, request, timeoutMs));
    }
    const verdict = check.evaluate(responses);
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
  return {
    mode,
    baseUrl: host,
    startedAt,
    finishedAt: new Date().toISOString(),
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
