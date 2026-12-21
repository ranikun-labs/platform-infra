// probe 판정·전송 게이트 테스트 (RPL-450). 실제 네트워크·DEV를 쓰지 않는다. fetch는 가짜로 바꾸고, 전송기 테스트는 로컬 가짜 프록시만 쓴다.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import net from 'node:net';
import {
  API_PREFIX,
  CONFIRM_ENV,
  CONFIRM_VALUE,
  CONTRACT_ROUTE_KEYS,
  DEV_FE_ORIGIN,
  GOOGLE_DISABLED_NOTE,
  LOGIN_PROBE_LOGIN_IDS,
  LOGIN_PROBE_PASSWORD,
  LOGIN_WINDOW_WAIT_MS,
  ProbeConfigError,
  buildChecks,
  judgeCatchAll,
  judgeDoubleSlash,
  judgeDoubleSlashCsrf,
  judgeDoubleSlashLogin,
  judgeGoogleOff,
  judgeHandoff,
  judgeLoginLimit,
  judgeNormalization,
  judgePreflight,
  judgeRedirect,
  judgeSecurityHeaders,
  judgeSharedBucket,
  judgeSpoof,
  resolveMode,
  runProbe,
  validateBaseUrl,
} from './probe-lib.mjs';
import { createPinnedFetch } from './probe-transport.mjs';
import { main } from './probe.mjs';

const HOST = 'https://api.devai.ranikunlabs.com';
// 정상 preflight 응답 기준(R1 m3: 허용 메서드·헤더 확인 포함).
const PREFLIGHT_OK = {
  'Access-Control-Allow-Origin': DEV_FE_ORIGIN,
  'Access-Control-Allow-Methods': 'POST, OPTIONS',
  'Access-Control-Allow-Headers': 'authorization, content-type',
};
const PASS = { result: 'PASS', detail: 'ok' };
const FAIL_V = { result: 'FAIL', detail: 'ng' };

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

const noSleep = async () => {};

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
  const fetchImpl = fakeFetch(() => ({ status: 404 }));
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

test('rate-limit probe 는 기본 꺼짐이고 켜면 21+4+21 요청을 보낸다', async () => {
  const quiet = await runProbe({ baseUrl: HOST, mode: 'dry-run' });
  const rate = quiet.checks.filter((c) => c.id.startsWith('rate-limit'));
  assert.equal(rate.length, 3);
  assert.ok(rate.every((c) => c.requests.length === 0));

  const plannedOn = buildChecks({ baseUrl: HOST, rateLimitProbe: true });
  const loginCheck = plannedOn.find((c) => c.id === 'rate-limit:login-21');
  const spoofCheck = plannedOn.find((c) => c.id === 'rate-limit:spoof-headers');
  const sharedCheck = plannedOn.find((c) => c.id === 'rate-limit:shared-bucket');
  assert.equal(loginCheck.requests.length, 21);
  assert.equal(spoofCheck.requests.length, 4);
  assert.equal(sharedCheck.requests.length, 21);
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

test('login 한도 판정: 전송 오류는 FAIL로 남는다', () => {
  const v = judgeLoginLimit([...Array(20).fill(resp(400)), { error: 'TimeoutError' }]);
  assert.equal(v.result, 'FAIL');
});

test('위조 헤더: 4종 모두 429면 PASS, 하나라도 아니면 WARN', () => {
  assert.equal(judgeSpoof([resp(429), resp(429), resp(429), resp(429)]).result, 'PASS');
  assert.equal(judgeSpoof([resp(429), resp(400), resp(429), resp(429)]).result, 'WARN');
});

test('공유 버킷: 교차 21번째(정확 경로)에서만 429면 PASS, 429 전무면 NOT_VERIFIED(WARN, egress 사유)', () => {
  const pass = judgeSharedBucket([...Array(20).fill(resp(401)), resp(429)]);
  assert.equal(pass.result, 'PASS');
  assert.match(pass.detail, /같은 버킷을 공유/);
  const none = judgeSharedBucket(Array.from({ length: 21 }, () => resp(401)));
  assert.equal(none.result, 'WARN');
  assert.match(none.detail, /NOT_VERIFIED/);
  assert.match(none.detail, /egress IP 고정 여부 확인 필요/);
  const early = judgeSharedBucket([...Array(4).fill(resp(401)), resp(429), ...Array(15).fill(resp(429)), resp(429)]);
  assert.equal(early.result, 'WARN');
});

test('공유 버킷 판정: 전송 오류는 FAIL', () => {
  assert.equal(judgeSharedBucket([...Array(20).fill(resp(401)), { error: 'TypeError' }]).result, 'FAIL');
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

// --- RPL-450 보정: 중복 슬래시 경계 상호참조, Google 404 근거, 공유 버킷, 전송기 ---

test('probe loginId는 서버 규칙 [a-z0-9._-] 4~32자를 지킨다(어기면 400으로 판정이 틀어진다)', () => {
  for (const id of LOGIN_PROBE_LOGIN_IDS) {
    assert.match(id, /^[a-z0-9._-]{4,32}$/, `규칙 위반 loginId: ${id}`);
  }
  assert.match(LOGIN_PROBE_PASSWORD, /^.{8,}$/);
});

test('중복 슬래시 경계: CSRF는 403만 PASS, 2xx는 FAIL, 그 밖은 WARN', () => {
  assert.equal(judgeDoubleSlashCsrf(resp(403)).result, 'PASS');
  assert.equal(judgeDoubleSlashCsrf(resp(200)).result, 'FAIL');
  assert.equal(judgeDoubleSlashCsrf(resp(401)).result, 'WARN');
});

test('중복 슬래시 경계: login 존재하지 않는 ID는 401만 PASS, 2xx는 FAIL, 그 밖은 WARN', () => {
  assert.equal(judgeDoubleSlashLogin(resp(401)).result, 'PASS');
  assert.equal(judgeDoubleSlashLogin(resp(200)).result, 'FAIL');
  assert.equal(judgeDoubleSlashLogin(resp(403)).result, 'WARN');
});

test('중복 슬래시 OPTIONS: 2xx는 경계 두 건이 모두 PASS일 때만 WARN, 그 밖은 FAIL', () => {
  assert.equal(judgeDoubleSlash(resp(200), [PASS, PASS]).result, 'WARN');
  assert.equal(judgeDoubleSlash(resp(204), [PASS, PASS]).result, 'WARN');
  assert.equal(judgeDoubleSlash(resp(200), [PASS, FAIL_V]).result, 'FAIL');
  assert.equal(judgeDoubleSlash(resp(200), [PASS, { result: 'WARN', detail: 'x' }]).result, 'FAIL');
  assert.equal(judgeDoubleSlash(resp(200)).result, 'FAIL'); // 경계 근거가 없으면 2xx를 넘기지 않는다
  assert.equal(judgeDoubleSlash(resp(200), []).result, 'FAIL');
});

test('중복 슬래시 OPTIONS: 2xx가 아니면 기존 정규화 기준을 따른다', () => {
  assert.equal(judgeDoubleSlash(resp(404), []).result, 'PASS');
  assert.equal(judgeDoubleSlash(resp(403), []).result, 'PASS');
  assert.equal(judgeDoubleSlash(resp(401), [PASS, PASS]).result, 'WARN');
});

test('중복 슬래시 외 변형은 2xx를 계속 FAIL로 둔다(우회 판정 유지)', () => {
  const checks = buildChecks({ baseUrl: HOST });
  const byId = (id) => checks.find((c) => c.id === id);
  assert.equal(byId('normalize:session-encoded-slash').evaluate([resp(200)]).result, 'FAIL');
  assert.equal(byId('normalize:trailing-slash').evaluate([resp(200)]).result, 'FAIL');
  assert.equal(byId('normalize:uppercase').evaluate([resp(200)]).result, 'FAIL');
  assert.deepEqual(byId('normalize:double-slash').dependsOn, ['boundary:double-slash-csrf', 'boundary:double-slash-login']);
  assert.equal(byId('normalize:double-slash').evaluate([resp(200)], [PASS, PASS]).result, 'WARN');
});

test('execute 중복 슬래시: 경계가 모두 맞으면 OPTIONS 200은 WARN, 인증 경계가 2xx면 FAIL', async () => {
  const ok = fakeFetch((url, init) => {
    if (url.includes('//session/login') && init.method === 'POST') return { status: init.headers.Origin ? 401 : 403 };
    if (url.includes('//session/login') && init.method === 'OPTIONS') return { status: 200 };
    return { status: 404 };
  });
  const r1 = await runProbe({ baseUrl: HOST, mode: 'execute', fetchImpl: ok });
  assert.equal(r1.checks.find((c) => c.id === 'boundary:double-slash-csrf').result, 'PASS');
  assert.equal(r1.checks.find((c) => c.id === 'boundary:double-slash-login').result, 'PASS');
  assert.equal(r1.checks.find((c) => c.id === 'normalize:double-slash').result, 'WARN');

  const leaky = fakeFetch((url, init) => {
    if (url.includes('//session/login') && init.method === 'POST') return { status: init.headers.Origin ? 200 : 403 };
    if (url.includes('//session/login') && init.method === 'OPTIONS') return { status: 200 };
    return { status: 404 };
  });
  const r2 = await runProbe({ baseUrl: HOST, mode: 'execute', fetchImpl: leaky });
  assert.equal(r2.checks.find((c) => c.id === 'boundary:double-slash-login').result, 'FAIL');
  assert.equal(r2.checks.find((c) => c.id === 'normalize:double-slash').result, 'FAIL');
});

test('Google 기본 꺼짐: 404면 NOT_RUN이고 근거(상태·본문)를 남기며, 그 밖 상태는 FAIL', () => {
  const off = buildChecks({ baseUrl: HOST });
  const start = off.find((c) => c.id === 'route:google/start');
  assert.equal(start.notRun, undefined); // 요청을 보내 근거를 본다
  const v404 = start.evaluate([{ status: 404, headers: {}, bodyPreview: '' }]);
  assert.equal(v404.result, 'NOT_RUN');
  assert.match(v404.detail, /404/);
  assert.match(v404.detail, /본문 \(본문 없음\)/);
  assert.ok(v404.detail.includes(GOOGLE_DISABLED_NOTE));
  assert.equal(start.evaluate([{ status: 500, headers: {}, bodyPreview: 'boom' }]).result, 'FAIL');
  assert.equal(judgeGoogleOff(resp(302, { Location: 'https://accounts.example/o' })).result, 'FAIL');
});

test('Google 404 출처: API Gateway 본문은 FAIL(라우트 누락 의심), Spring 형식·본문 없음은 NOT_RUN, 판별 불가는 FAIL', () => {
  const gateway = judgeGoogleOff({ status: 404, headers: {}, bodyPreview: '{"message":"Not Found"}' });
  assert.equal(gateway.result, 'FAIL');
  assert.match(gateway.detail, /API Gateway 404/);
  const spring = judgeGoogleOff({
    status: 404,
    headers: {},
    bodyPreview: '{"timestamp":"2026-12-21T00:00:00Z","status":404,"error":"Not Found","path":"/x"}',
  });
  assert.equal(spring.result, 'NOT_RUN');
  assert.equal(judgeGoogleOff({ status: 404, headers: {}, bodyPreview: '' }).result, 'NOT_RUN');
  assert.equal(judgeGoogleOff({ status: 404, headers: {}, bodyPreview: 'alien page' }).result, 'FAIL');
});

test('m3: normalize:callback-trailing-slash는 Google 설정과 무관하게 정규화 기준이다(API Gateway 404는 차단 PASS)', () => {
  for (const googleEnabled of [false, true]) {
    const c = buildChecks({ baseUrl: HOST, googleEnabled }).find((x) => x.id === 'normalize:callback-trailing-slash');
    assert.equal(c.evaluate([{ status: 404, headers: {}, bodyPreview: '{"message":"Not Found"}' }]).result, 'PASS');
    assert.equal(c.evaluate([{ status: 200, headers: {}, bodyPreview: '' }]).result, 'FAIL');
  }
});

test('m1: 창 1이 PASS인데 창 2 교차 21회에 429가 없으면 FAIL(우회 의심), 창 1이 PASS가 아니면 egress WARN', () => {
  const none = Array.from({ length: 21 }, () => resp(401));
  assert.equal(judgeSharedBucket(none, PASS).result, 'FAIL');
  assert.match(judgeSharedBucket(none, PASS).detail, /별도 버킷/);
  assert.equal(judgeSharedBucket(none, { result: 'WARN', detail: 'x' }).result, 'WARN');
  assert.match(judgeSharedBucket(none, FAIL_V).detail, /egress IP 고정 여부 확인 필요/);
  assert.equal(judgeSharedBucket(none).result, 'WARN'); // 창 1 판정이 없으면 근거 부족으로 WARN
});

test('m1 실행: 창 1 PASS 후 창 2에 429가 없으면 shared-bucket은 FAIL', async () => {
  let count = 0;
  let windowIdx = 0;
  const fetchImpl = fakeFetch((url) => {
    if (url.includes('/session/login')) {
      count += 1;
      return { status: windowIdx === 1 && count >= 21 ? 429 : 400 };
    }
    return { status: 404 };
  });
  const report = await runProbe({
    baseUrl: HOST,
    mode: 'execute',
    rateLimitProbe: true,
    fetchImpl,
    sleepImpl: async () => {
      windowIdx += 1;
      count = 0;
    },
  });
  assert.equal(report.checks.find((c) => c.id === 'rate-limit:login-21').result, 'PASS');
  assert.equal(report.checks.find((c) => c.id === 'rate-limit:shared-bucket').result, 'FAIL');
});

test('m4: 전송기는 소켓 수를 0에서 시작해 세고, 가짜 fetch 실행 결과에는 socketsCreated가 null이다', async () => {
  const pinned = createPinnedFetch({ env: {} });
  assert.equal(pinned.socketCount(), 0);
  const report = await runProbe({ baseUrl: HOST, mode: 'dry-run' });
  assert.equal(report.transport.socketsCreated, null);
  const fake = await runProbe({ baseUrl: HOST, mode: 'execute', fetchImpl: fakeFetch(() => ({ status: 404 })) });
  assert.equal(fake.transport.socketsCreated, null);
});

test('Google 켜짐: google/* 항목은 404 근거 없이 기존 판정(리다이렉트 PASS)을 쓴다', () => {
  const on = buildChecks({ baseUrl: HOST, googleEnabled: true });
  const start = on.find((c) => c.id === 'route:google/start');
  assert.equal(start.evaluate([resp(302, { Location: 'https://accounts.example/o' })]).result, 'PASS');
  assert.equal(start.evaluate([resp(404)]).result, 'FAIL');
  const sec = on.find((c) => c.id === 'security-headers:callback');
  assert.equal(sec.evaluate([resp(404)]).result, 'NOT_RUN');
});

test('execute Google 꺼짐: google 경로를 보내고, 404는 NOT_RUN, 500은 FAIL', async () => {
  const f404 = fakeFetch(() => ({ status: 404 }));
  const r1 = await runProbe({ baseUrl: HOST, mode: 'execute', fetchImpl: f404 });
  assert.ok(f404.calls.some((c) => c.url === `${HOST}${API_PREFIX}/google/start`));
  assert.equal(r1.checks.find((c) => c.id === 'route:google/start').result, 'NOT_RUN');
  assert.equal(r1.checks.find((c) => c.id === 'security-headers:callback').result, 'NOT_RUN');
  assert.equal(r1.checks.find((c) => c.id === 'normalize:callback-trailing-slash').result, 'PASS'); // m3: 정규화 기준

  const f500 = fakeFetch((url) => (url.includes('/google/') ? { status: 500 } : { status: 404 }));
  const r2 = await runProbe({ baseUrl: HOST, mode: 'execute', fetchImpl: f500 });
  assert.equal(r2.checks.find((c) => c.id === 'route:google/start').result, 'FAIL');
  assert.equal(r2.checks.find((c) => c.id === 'route:google/callback').result, 'FAIL');
  assert.equal(r2.checks.find((c) => c.id === 'security-headers:callback').result, 'FAIL');
});

test('main --google-enabled: 켜면 google 경로를 실제로 보낸다(404 callback은 FAIL, 헤더는 NOT_RUN)', async () => {
  const fetchImpl = fakeFetch(() => ({ status: 404 }));
  const io = captureIo();
  const env = { [CONFIRM_ENV]: CONFIRM_VALUE };
  await main(['--base-url', HOST, '--execute', '--google-enabled'], env, { ...io, fetchImpl });
  assert.ok(fetchImpl.calls.some((c) => c.url === `${HOST}${API_PREFIX}/google/start`));
  const report = JSON.parse(io.out.join(''));
  assert.equal(report.checks.find((c) => c.id === 'route:google/callback').result, 'FAIL');
  assert.equal(report.checks.find((c) => c.id === 'security-headers:callback').result, 'NOT_RUN');
});

test('callback 보안 헤더: 404는 NOT_RUN, 헤더 있으면 PASS, 없으면 WARN', () => {
  assert.equal(judgeSecurityHeaders(resp(404)).result, 'NOT_RUN');
  const ok = resp(200, { 'Cache-Control': 'no-store', 'Referrer-Policy': 'no-referrer' });
  assert.equal(judgeSecurityHeaders(ok).result, 'PASS');
  assert.equal(judgeSecurityHeaders(resp(302, { Location: 'https://accounts.example/o' })).result, 'WARN');
  assert.equal(judgeSecurityHeaders(resp(200, { 'Cache-Control': 'no-store' })).result, 'WARN');
});

test('login 본문: 형식이 맞는 JSON이고 존재하지 않는 loginId만 쓰며 한 창 안에서 ID당 최대 4회다', () => {
  const checks = buildChecks({ baseUrl: HOST, rateLimitProbe: true });
  const windows = [
    checks.find((c) => c.id === 'rate-limit:login-21').requests,
    [...checks.find((c) => c.id === 'rate-limit:spoof-headers').requests],
    checks.find((c) => c.id === 'rate-limit:shared-bucket').requests,
  ];
  for (const requests of [windows[0].concat(windows[1]), windows[2]]) {
    const counts = new Map();
    for (const r of requests) {
      const body = JSON.parse(r.body); // 형식이 깨지면 여기서 실패한다
      assert.ok(LOGIN_PROBE_LOGIN_IDS.includes(body.loginId), `알 수 없는 loginId: ${body.loginId}`);
      assert.equal(typeof body.password, 'string');
      assert.equal(r.headers['Content-Type'], 'application/json');
      counts.set(body.loginId, (counts.get(body.loginId) ?? 0) + 1);
    }
    assert.ok(Math.max(...counts.values()) <= 4, '한 창에서 한 계정에 4회를 넘기면 잠금 위험');
  }
  for (const r of windows[0].concat(windows[1])) {
    assert.equal(r.headers.Origin, DEV_FE_ORIGIN);
  }
});

test('공유 버킷 요청: 정확 경로와 // 경로가 번갈아 나오고 마지막(21번째)은 정확 경로다', () => {
  const checks = buildChecks({ baseUrl: HOST, rateLimitProbe: true });
  const mixed = checks.find((c) => c.id === 'rate-limit:shared-bucket').requests;
  assert.equal(mixed.length, 21);
  mixed.forEach((r, i) => {
    assert.equal(r.url, i % 2 === 0 ? `${HOST}${API_PREFIX}/session/login` : `${HOST}${API_PREFIX}//session/login`);
  });
  assert.equal(mixed[20].url, `${HOST}${API_PREFIX}/session/login`);
});

test('rate-limit 실행: 창 두 개 앞에 60초 대기하고, 창마다 카운터가 새로 시작되면 두 판정 모두 PASS', async () => {
  let count = 0;
  const fetchImpl = fakeFetch((url) => {
    if (url.includes('/session/login')) {
      count += 1;
      return { status: count >= 21 ? 429 : 400 };
    }
    return { status: 404 };
  });
  const waits = [];
  const report = await runProbe({
    baseUrl: HOST,
    mode: 'execute',
    rateLimitProbe: true,
    fetchImpl,
    sleepImpl: async (ms) => {
      waits.push(ms);
      count = 0; // 60초 창이 지났다고 본다(테스트 가정)
    },
  });
  assert.deepEqual(waits, [LOGIN_WINDOW_WAIT_MS, LOGIN_WINDOW_WAIT_MS]);
  assert.equal(report.checks.find((c) => c.id === 'rate-limit:login-21').result, 'PASS');
  assert.equal(report.checks.find((c) => c.id === 'rate-limit:shared-bucket').result, 'PASS');
});

test('rate-limit 실행: 429가 전혀 없으면 공유 버킷과 한도 check는 FAIL이 아니라 WARN(egress 사유)', async () => {
  const fetchImpl = fakeFetch((url) => (url.includes('/session/login') ? { status: 400 } : { status: 404 }));
  const report = await runProbe({ baseUrl: HOST, mode: 'execute', rateLimitProbe: true, fetchImpl, sleepImpl: noSleep });
  const shared = report.checks.find((c) => c.id === 'rate-limit:shared-bucket');
  assert.equal(shared.result, 'WARN');
  assert.match(shared.detail, /NOT_VERIFIED/);
  assert.equal(report.checks.find((c) => c.id === 'rate-limit:login-21').result, 'WARN');
});

test('전송기: 소켓 1개 keepAlive로 고정하고, 프록시가 CONNECT를 거부하면 TunnelError (로컬 가짜 프록시만 사용)', async () => {
  const seen = [];
  const server = net.createServer((sock) => {
    sock.once('data', (d) => {
      seen.push(d.toString('latin1').split('\r\n')[0]);
      sock.end('HTTP/1.1 502 Bad Gateway\r\n\r\n');
    });
  });
  await new Promise((resolve) => server.listen(0, '127.0.0.1', resolve));
  try {
    const port = server.address().port;
    const pinned = createPinnedFetch({ env: { HTTPS_PROXY: `http://127.0.0.1:${port}` } });
    assert.equal(pinned.agent.maxSockets, 1);
    assert.equal(pinned.agent.keepAlive, true);
    await assert.rejects(
      () => pinned(`${HOST}${API_PREFIX}/session/login`, { method: 'POST', headers: {}, body: '{}' }),
      (e) => e.name === 'TunnelError',
    );
    assert.equal(seen[0], 'CONNECT api.devai.ranikunlabs.com:443 HTTP/1.1');
  } finally {
    server.close();
  }
});

test('전송기: 프록시 설정이 없으면 직접 연결용 Agent를 쓰며 소켓 1개로 고정된다', () => {
  const pinned = createPinnedFetch({ env: {} });
  assert.equal(pinned.agent.maxSockets, 1);
  assert.equal(Object.hasOwn(pinned.agent, 'createConnection'), false); // 프록시 터널 override가 없어야 한다
});
