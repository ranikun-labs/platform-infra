// probe 판정·전송 게이트 테스트 (RPL-450). 실제 네트워크를 쓰지 않는다. fetch는 가짜로 바꾼다.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import {
  API_PREFIX,
  CONFIRM_ENV,
  CONFIRM_VALUE,
  CONTRACT_ROUTE_KEYS,
  DEV_FE_ORIGIN,
  GOOGLE_DISABLED_NOTE,
  LOGIN_PROBE_LOGIN_IDS,
  ProbeConfigError,
  buildChecks,
  judgeCatchAll,
  judgeDoubleSlash,
  judgeHandoff,
  judgeLoginLimit,
  judgeNormalization,
  judgePreflight,
  judgeRedirect,
  judgeSecurityHeaders,
  judgeSpoof,
  resolveMode,
  runProbe,
  validateBaseUrl,
} from './probe-lib.mjs';
import { main } from './probe.mjs';

const HOST = 'https://api.devai.ranikunlabs.com';
// 정상 preflight 응답 기준(R1 m3: 허용 메서드·헤더 확인 포함).
const PREFLIGHT_OK = {
  'Access-Control-Allow-Origin': DEV_FE_ORIGIN,
  'Access-Control-Allow-Methods': 'POST, OPTIONS',
  'Access-Control-Allow-Headers': 'authorization, content-type',
};

function resp(status, headers = {}) {
  return { status, headers: Object.fromEntries(Object.entries(headers).map(([k, v]) => [k.toLowerCase(), v])) };
}

function fakeFetch(handler) {
  const calls = [];
  const fn = async (url, init) => {
    calls.push({ url, init });
    const { status, headers = {} } = handler(url, init);
    return new Response(null, { status, headers });
  };
  fn.calls = calls;
  return fn;
}

function captureIo() {
  const out = [];
  const err = [];
  return {
    stdout: { write: (s) => out.push(s) },
    stderr: { write: (s) => err.push(s) },
    out,
    err,
  };
}

test('계약 경로는 정확히 18개이고 ANY·proxy·와일드카드가 없다', () => {
  assert.equal(CONTRACT_ROUTE_KEYS.length, 18);
  assert.equal(new Set(CONTRACT_ROUTE_KEYS).size, 18);
  for (const key of CONTRACT_ROUTE_KEYS) {
    assert.match(key, /^(GET|POST|OPTIONS) \/api\/v1\/auth\/dev-ai\/[A-Za-z0-9_\/-]+$/);
    assert.ok(!key.includes('{') && !key.includes('*') && !key.includes('ANY'));
  }
});

test('허용 호스트는 통과하고 운영 호스트 오타·http·경로·포트·계정 정보는 거부한다', () => {
  assert.equal(validateBaseUrl(HOST), HOST);
  assert.equal(validateBaseUrl(`${HOST}/`), HOST);
  const refused = [
    'https://api.devai.ranikunlabs.co',
    'https://api.devai.ranikunlabs.com.',
    'https://api-devai.ranikunlabs.com',
    'https://devai.ranikunlabs.com',
    'https://*.devai.ranikunlabs.com',
    'http://api.devai.ranikunlabs.com',
    `${HOST}/api/v1/auth/dev-ai`,
    `${HOST}?x=1`,
    `${HOST}#frag`,
    'https://api.devai.ranikunlabs.com:8443',
    'https://user:pw@api.devai.ranikunlabs.com',
    'not a url',
    '',
    undefined,
  ];
  for (const raw of refused) {
    assert.throws(() => validateBaseUrl(raw), ProbeConfigError, `거부되어야 함: ${raw}`);
  }
});

test('전송 모드: --execute 와 확인 환경변수가 둘 다 있을 때만 execute', () => {
  assert.equal(resolveMode({ execute: false, env: {} }), 'dry-run');
  assert.equal(resolveMode({ execute: false, env: { [CONFIRM_ENV]: CONFIRM_VALUE } }), 'dry-run');
  assert.throws(() => resolveMode({ execute: true, env: {} }), ProbeConfigError);
  assert.throws(() => resolveMode({ execute: true, env: { [CONFIRM_ENV]: 'yes' } }), ProbeConfigError);
  assert.equal(resolveMode({ execute: true, env: { [CONFIRM_ENV]: CONFIRM_VALUE } }), 'execute');
});

test('dry-run은 fetch를 한 번도 호출하지 않고 보낼 요청 목록만 남긴다', async () => {
  const fetchImpl = fakeFetch(() => ({ status: 500 }));
  const report = await runProbe({ baseUrl: HOST, mode: 'dry-run', rateLimitProbe: true, fetchImpl });
  assert.equal(fetchImpl.calls.length, 0);
  assert.equal(report.ok, true);
  assert.equal(report.summary.FAIL, 0);
  assert.ok(report.checks.some((c) => c.requests.length > 0));
  assert.ok(report.checks.every((c) => c.result === 'NOT_RUN'));
});

test('execute 모드가 아니면 mode 값과 무관하게 fetch 호출 0건(잘못된 모드도 거부)', async () => {
  const fetchImpl = fakeFetch(() => ({ status: 200 }));
  await assert.rejects(() => runProbe({ baseUrl: HOST, mode: 'bogus', fetchImpl }), ProbeConfigError);
  assert.equal(fetchImpl.calls.length, 0);
});

test('main: --execute 만 있고 확인 환경변수가 없으면 종료 2, 전송 0건', async () => {
  const fetchImpl = fakeFetch(() => ({ status: 200 }));
  const io = captureIo();
  const code = await main(['--base-url', HOST, '--execute'], {}, { ...io, fetchImpl });
  assert.equal(code, 2);
  assert.equal(fetchImpl.calls.length, 0);
});

test('main: 허용 목록 밖 호스트면 확인 환경변수가 있어도 종료 2, 전송 0건', async () => {
  const fetchImpl = fakeFetch(() => ({ status: 200 }));
  const io = captureIo();
  const env = { [CONFIRM_ENV]: CONFIRM_VALUE };
  const code = await main(['--base-url', 'https://api.devai.ranikunlabs.co', '--execute'], env, { ...io, fetchImpl });
  assert.equal(code, 2);
  assert.equal(fetchImpl.calls.length, 0);
});

test('main: 비밀번호·토큰 인자는 알 수 없는 옵션으로 거부', async () => {
  const fetchImpl = fakeFetch(() => ({ status: 200 }));
  const io = captureIo();
  const code = await main(['--base-url', HOST, '--password', 'x'], {}, { ...io, fetchImpl });
  assert.equal(code, 2);
  assert.equal(fetchImpl.calls.length, 0);
});

test('main: dry-run 은 종료 0이고 전송하지 않는다', async () => {
  const fetchImpl = fakeFetch(() => ({ status: 200 }));
  const io = captureIo();
  const code = await main(['--base-url', HOST], {}, { ...io, fetchImpl });
  assert.equal(code, 0);
  assert.equal(fetchImpl.calls.length, 0);
});

test('execute: 모든 요청은 허용 호스트로 가고 preflight 404가 있으면 종료 1', async () => {
  const fetchImpl = fakeFetch((url, init) => {
    if (init.method === 'OPTIONS') return { status: 404 };
    return { status: 404 };
  });
  const io = captureIo();
  const env = { [CONFIRM_ENV]: CONFIRM_VALUE };
  const code = await main(['--base-url', HOST, '--execute'], env, { ...io, fetchImpl });
  assert.equal(code, 1);
  assert.ok(fetchImpl.calls.length > 0);
  for (const call of fetchImpl.calls) {
    assert.ok(call.url.startsWith(`${HOST}/`), `허용 호스트 밖 요청: ${call.url}`);
    assert.equal(call.init.redirect, 'manual');
  }
  const report = JSON.parse(io.out.join(''));
  assert.equal(report.ok, false);
  assert.ok(report.summary.FAIL >= 8);
});

test('execute: rate-limit probe 는 기본 꺼짐이고 켜면 21+4 요청을 보낸다', async () => {
  const quiet = await runProbe({
    baseUrl: HOST,
    mode: 'dry-run',
  });
  const rate = quiet.checks.filter((c) => c.id.startsWith('rate-limit'));
  assert.ok(rate.every((c) => c.requests.length === 0));

  const plannedOn = buildChecks({ baseUrl: HOST, rateLimitProbe: true });
  const loginCheck = plannedOn.find((c) => c.id === 'rate-limit:login-21');
  const spoofCheck = plannedOn.find((c) => c.id === 'rate-limit:spoof-headers');
  assert.equal(loginCheck.requests.length, 21);
  assert.equal(spoofCheck.requests.length, 4);
  for (const r of [...loginCheck.requests, ...spoofCheck.requests]) {
    assert.equal(r.method, 'POST');
    assert.equal(r.url, `${HOST}${API_PREFIX}/session/login`);
    assert.ok(!('Authorization' in r.headers));
  }
});

test('preflight: 정확한 Origin·메서드·헤더와 session 자격 증명은 PASS', () => {
  assert.equal(
    judgePreflight('session/login', resp(204, { ...PREFLIGHT_OK, 'Access-Control-Allow-Credentials': 'true' })).result,
    'PASS',
  );
  assert.equal(judgePreflight('signup', resp(204, PREFLIGHT_OK)).result, 'PASS');
});

test('preflight: 허용 메서드(POST) 또는 헤더(authorization, content-type) 누락은 FAIL (R1 m3)', () => {
  const noMethod = { ...PREFLIGHT_OK, 'Access-Control-Allow-Methods': 'OPTIONS' };
  const noAuthHeader = { ...PREFLIGHT_OK, 'Access-Control-Allow-Headers': 'content-type' };
  const noHeaderAtAll = { 'Access-Control-Allow-Origin': DEV_FE_ORIGIN };
  assert.equal(judgePreflight('signup', resp(204, noMethod)).result, 'FAIL');
  assert.equal(judgePreflight('signup', resp(204, noAuthHeader)).result, 'FAIL');
  assert.equal(judgePreflight('signup', resp(204, noHeaderAtAll)).result, 'FAIL');
});

test('preflight 요청은 Access-Control-Request-Headers 에 authorization,content-type 을 보낸다 (R1 m3)', () => {
  const checks = buildChecks({ baseUrl: HOST, disconnectEnabled: true });
  const preflights = checks.filter((c) => c.id.startsWith('preflight:'));
  assert.equal(preflights.length, 9); // 8 POST 경로 + disconnect/handoff(disconnect 활성일 때만)
  for (const c of preflights) {
    assert.equal(c.requests[0].headers['Access-Control-Request-Headers'], 'authorization,content-type');
  }
});

test('disconnect 활성 시 handoff preflight 추가: credentials 없음, ACAO 정확 일치 (R1 m2)', () => {
  const off = buildChecks({ baseUrl: HOST, disconnectEnabled: false });
  assert.ok(!off.some((c) => c.id === 'preflight:disconnect/handoff'));
  const on = buildChecks({ baseUrl: HOST, disconnectEnabled: true });
  const handoffPre = on.find((c) => c.id === 'preflight:disconnect/handoff');
  assert.ok(handoffPre);
  assert.equal(handoffPre.requests[0].method, 'OPTIONS');
  assert.equal(handoffPre.requests[0].url, `${HOST}${API_PREFIX}/disconnect/handoff`);
  assert.equal(
    judgePreflight('disconnect/handoff', resp(204, { ...PREFLIGHT_OK, 'Access-Control-Allow-Credentials': 'true' })).result,
    'FAIL',
  );
  assert.equal(judgePreflight('disconnect/handoff', resp(204, PREFLIGHT_OK)).result, 'PASS');
});

test('handoff: disconnect 활성 가정에서 5xx는 FAIL (R1 m1)', () => {
  assert.equal(judgeHandoff(resp(500), true).result, 'FAIL');
  assert.equal(judgeHandoff(resp(503), true).result, 'FAIL');
  assert.equal(judgeHandoff(resp(401), true).result, 'PASS');
});

test('정규화 변형은 라우팅되는 OPTIONS+Origin 요청이고 google/callback 변형도 있다 (R1 MAJOR-1)', () => {
  const checks = buildChecks({ baseUrl: HOST });
  const norm = checks.filter((c) => c.id.startsWith('normalize:') && !c.id.includes('dot-segment'));
  assert.ok(norm.length >= 5);
  const opt = norm.filter((c) => c.id !== 'normalize:callback-trailing-slash');
  for (const c of opt) {
    assert.equal(c.requests[0].method, 'OPTIONS');
    assert.equal(c.requests[0].headers.Origin, DEV_FE_ORIGIN);
    assert.equal(c.requests[0].headers['Access-Control-Request-Method'], 'POST');
  }
  assert.ok(checks.some((c) => c.id === 'normalize:callback-trailing-slash' && c.requests[0].method === 'GET'));
});

test('정규화 판정: 200은 FAIL, 401·405·500은 WARN(게이트웨이 경유 의심), 404·403은 PASS (R1 MAJOR-1)', () => {
  assert.equal(judgeNormalization(resp(200)).result, 'FAIL');
  assert.equal(judgeNormalization(resp(204)).result, 'FAIL');
  assert.equal(judgeNormalization(resp(401)).result, 'WARN');
  assert.equal(judgeNormalization(resp(405)).result, 'WARN');
  assert.equal(judgeNormalization(resp(500)).result, 'WARN');
  assert.equal(judgeNormalization(resp(404)).result, 'PASS');
  assert.equal(judgeNormalization(resp(403)).result, 'PASS');
});

test('preflight: wildcard, Origin 불일치, 404, 정책 위반 credentials 는 FAIL', () => {
  assert.equal(judgePreflight('signup', resp(204, { 'Access-Control-Allow-Origin': '*' })).result, 'FAIL');
  assert.equal(
    judgePreflight('signup', resp(204, { 'Access-Control-Allow-Origin': 'https://evil.example' })).result,
    'FAIL',
  );
  assert.equal(judgePreflight('signup', resp(404)).result, 'FAIL');
  assert.equal(
    judgePreflight('consent/token', resp(204, {
      'Access-Control-Allow-Origin': DEV_FE_ORIGIN,
      'Access-Control-Allow-Credentials': 'true',
    })).result,
    'FAIL',
  );
  assert.equal(
    judgePreflight('session/refresh', resp(204, { 'Access-Control-Allow-Origin': DEV_FE_ORIGIN })).result,
    'FAIL',
  );
});

test('catch-all: 200은 FAIL, 404·403은 PASS, 그 밖은 Tunnel 경로 의심 WARN', () => {
  assert.equal(judgeCatchAll(resp(200)).result, 'FAIL');
  assert.equal(judgeCatchAll(resp(404)).result, 'PASS');
  assert.equal(judgeCatchAll(resp(403)).result, 'PASS');
  const suspicious = judgeCatchAll(resp(302));
  assert.equal(suspicious.result, 'WARN');
  assert.match(suspicious.detail, /Tunnel 경로 존재 의심/);
});

test('handoff: 비활성 가정에서 404는 PASS, 2xx는 FAIL, 활성 가정에서 404는 FAIL', () => {
  assert.equal(judgeHandoff(resp(404), false).result, 'PASS');
  assert.equal(judgeHandoff(resp(200), false).result, 'FAIL');
  assert.equal(judgeHandoff(resp(404), true).result, 'FAIL');
  assert.equal(judgeHandoff(resp(401), true).result, 'PASS');
});

test('정규화: 200은 FAIL, 비허용 응답은 PASS', () => {
  assert.equal(judgeNormalization(resp(200)).result, 'FAIL');
  assert.equal(judgeNormalization(resp(404)).result, 'PASS');
  assert.equal(judgeNormalization(resp(403)).result, 'PASS');
});

test('redirect: 3xx와 Location이 있으면 PASS, 아니면 FAIL', () => {
  assert.equal(judgeRedirect(resp(302, { Location: 'https://accounts.example/o' })).result, 'PASS');
  assert.equal(judgeRedirect(resp(302)).result, 'FAIL');
  assert.equal(judgeRedirect(resp(200)).result, 'FAIL');
});

test('login 한도: 21번째 429면 PASS(60초 제한 경고 포함), 아니면 WARN', () => {
  const twentyNine = (last) => [...Array(20).fill(resp(400)), resp(last)];
  const pass = judgeLoginLimit(twentyNine(429));
  assert.equal(pass.result, 'PASS');
  assert.match(pass.detail, /이 IP가 60초 동안 로그인 제한됨/);
  assert.equal(judgeLoginLimit(twentyNine(400)).result, 'WARN');
});

test('위조 헤더: 4종 모두 429면 PASS, 하나라도 아니면 WARN', () => {
  assert.equal(judgeSpoof([resp(429), resp(429), resp(429), resp(429)]).result, 'PASS');
  assert.equal(judgeSpoof([resp(429), resp(400), resp(429), resp(429)]).result, 'WARN');
});

test('전송 오류는 FAIL로 기록하고 실행을 멈추지 않는다', async () => {
  const fetchImpl = async () => {
    throw Object.assign(new Error('boom'), { name: 'TypeError' });
  };
  const report = await runProbe({ baseUrl: HOST, mode: 'execute', fetchImpl });
  assert.equal(report.ok, false);
  assert.ok(report.checks.some((c) => c.result === 'FAIL' && c.detail.includes('요청 실패')));
});

test('정규화 점 세그먼트 두 건은 fetch가 보낼 수 없으므로 NOT_RUN 사유를 남긴다', async () => {
  const report = await runProbe({ baseUrl: HOST, mode: 'dry-run' });
  const dots = report.checks.filter((c) => c.id.startsWith('normalize:dot-segment'));
  assert.equal(dots.length, 2);
  for (const d of dots) {
    assert.equal(d.result, 'NOT_RUN');
    assert.match(d.detail, /curl --path-as-is/);
  }
});

// --- RPL-450 판정 보정: Google 비활성, 중복 슬래시, 보안 헤더 404, login 본문·egress 안내 ---

const GOOGLE_PATHS = [`${API_PREFIX}/google/start`, `${API_PREFIX}/google/callback`, `${API_PREFIX}/google/callback/`];

test('Google 기본 꺼짐: google/* 항목과 callback 보안 헤더는 NOT_RUN(사유 포함)이고 요청 목록은 남는다', () => {
  const checks = buildChecks({ baseUrl: HOST });
  const google = checks.filter((c) => GOOGLE_PATHS.some((p) => c.requests.some((r) => r.url === `${HOST}${p}`)));
  assert.equal(google.length, 4); // start, callback, callback 끝 슬래시, 보안 헤더(callback)
  for (const c of google) {
    assert.equal(c.notRun, GOOGLE_DISABLED_NOTE, `${c.id} 사유 누락`);
    assert.ok(c.requests.length > 0, `${c.id} 요청 목록이 비면 안 된다`);
  }
  assert.ok(checks.find((c) => c.id === 'security-headers:callback').notRun);
});

test('Google 켜짐: google/* 항목은 notRun 없이 판정 대상이다', () => {
  const checks = buildChecks({ baseUrl: HOST, googleEnabled: true });
  for (const id of ['route:google/start', 'route:google/callback', 'normalize:callback-trailing-slash', 'security-headers:callback']) {
    const c = checks.find((x) => x.id === id);
    assert.equal(c.notRun, undefined, `${id} 는 켜짐이면 실행해야 한다`);
  }
});

test('Google 기본 꺼짐 execute: google 경로에 요청을 보내지 않는다', async () => {
  const fetchImpl = fakeFetch(() => ({ status: 404 }));
  const report = await runProbe({ baseUrl: HOST, mode: 'execute', fetchImpl });
  assert.equal(fetchImpl.calls.some((c) => c.url.includes('/google/')), false);
  const start = report.checks.find((c) => c.id === 'route:google/start');
  assert.equal(start.result, 'NOT_RUN');
  assert.equal(report.checks.find((c) => c.id === 'security-headers:callback').result, 'NOT_RUN');
});

test('main --google-enabled: 켜면 google 경로를 실제로 보낸다(404면 FAIL)', async () => {
  const fetchImpl = fakeFetch(() => ({ status: 404 }));
  const io = captureIo();
  const env = { [CONFIRM_ENV]: CONFIRM_VALUE };
  await main(['--base-url', HOST, '--execute', '--google-enabled'], env, { ...io, fetchImpl });
  assert.ok(fetchImpl.calls.some((c) => c.url === `${HOST}${API_PREFIX}/google/start`));
  const report = JSON.parse(io.out.join(''));
  assert.equal(report.checks.find((c) => c.id === 'route:google/callback').result, 'FAIL');
  // 404 callback은 보안 헤더 해당 없음(NOT_RUN)이다.
  assert.equal(report.checks.find((c) => c.id === 'security-headers:callback').result, 'NOT_RUN');
});

test('callback 보안 헤더: 404는 NOT_RUN, 헤더 있으면 PASS, 없으면 WARN', () => {
  assert.equal(judgeSecurityHeaders(resp(404)).result, 'NOT_RUN');
  const ok = resp(200, { 'Cache-Control': 'no-store', 'Referrer-Policy': 'no-referrer' });
  assert.equal(judgeSecurityHeaders(ok).result, 'PASS');
  assert.equal(judgeSecurityHeaders(resp(302, { Location: 'https://accounts.example/o' })).result, 'WARN');
  assert.equal(judgeSecurityHeaders(resp(200, { 'Cache-Control': 'no-store' })).result, 'WARN');
});

test('중복 슬래시: 2xx는 FAIL이 아니라 WARN(게이트웨이 정규화), 404·403은 PASS, 그 밖은 WARN', () => {
  assert.equal(judgeDoubleSlash(resp(200)).result, 'WARN');
  assert.equal(judgeDoubleSlash(resp(204)).result, 'WARN');
  assert.match(judgeDoubleSlash(resp(401)).detail, /게이트웨이 경유 의심|404\/403 아님/);
  assert.equal(judgeDoubleSlash(resp(401)).result, 'WARN');
  assert.equal(judgeDoubleSlash(resp(404)).result, 'PASS');
  assert.equal(judgeDoubleSlash(resp(403)).result, 'PASS');
});

test('중복 슬래시 외 변형은 2xx를 계속 FAIL로 둔다(우회 판정 유지)', () => {
  const checks = buildChecks({ baseUrl: HOST });
  const byId = (id) => checks.find((c) => c.id === id);
  assert.equal(byId('normalize:session-encoded-slash').evaluate([resp(200)]).result, 'FAIL');
  assert.equal(byId('normalize:trailing-slash').evaluate([resp(200)]).result, 'FAIL');
  assert.equal(byId('normalize:uppercase').evaluate([resp(200)]).result, 'FAIL');
  assert.equal(byId('normalize:double-slash').evaluate([resp(200)]).result, 'WARN');
});

test('login 본문: 형식이 맞는 JSON이고 존재하지 않는 loginId만 쓰며 ID당 최대 4회다(25회 기준)', () => {
  const checks = buildChecks({ baseUrl: HOST, rateLimitProbe: true });
  const all = [
    ...checks.find((c) => c.id === 'rate-limit:login-21').requests,
    ...checks.find((c) => c.id === 'rate-limit:spoof-headers').requests,
  ];
  assert.equal(all.length, 25);
  const counts = new Map();
  for (const r of all) {
    const body = JSON.parse(r.body); // 형식이 깨지면 여기서 실패한다
    assert.ok(LOGIN_PROBE_LOGIN_IDS.includes(body.loginId), `알 수 없는 loginId: ${body.loginId}`);
    assert.equal(typeof body.password, 'string');
    assert.equal(r.headers.Origin, DEV_FE_ORIGIN);
    assert.equal(r.headers['Content-Type'], 'application/json');
    counts.set(body.loginId, (counts.get(body.loginId) ?? 0) + 1);
  }
  assert.ok(Math.max(...counts.values()) <= 4, '한 계정에 4회를 넘기면 잠금 위험');
  assert.equal(counts.size, LOGIN_PROBE_LOGIN_IDS.length);
});

test('login 한도: 429가 하나도 없으면 egress IP 고정 여부 확인 문구를 포함한다', () => {
  const none = judgeLoginLimit(Array.from({ length: 21 }, () => resp(400)));
  assert.equal(none.result, 'WARN');
  assert.match(none.detail, /egress IP 고정 여부 확인 필요/);
});

test('login 한도: 앞선 요청만 429이고 마지막이 아니면 WARN이며 egress 문구를 포함한다', () => {
  const codes = [...Array(10).fill(resp(429)), ...Array(10).fill(resp(400)), resp(400)];
  const v = judgeLoginLimit(codes);
  assert.equal(v.result, 'WARN');
  assert.match(v.detail, /egress IP 고정 여부 확인 필요/);
});

test('login 한도 probe 실행 중 전송 오류는 FAIL로 남는다(판정 추가 후에도)', () => {
  const v = judgeLoginLimit([...Array(20).fill(resp(400)), { error: 'TimeoutError' }]);
  assert.equal(v.result, 'FAIL');
});
