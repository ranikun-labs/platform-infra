// probe 판정·전송 게이트 테스트 (RPL-450). 실제 네트워크를 쓰지 않는다. fetch는 가짜로 바꾼다.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import {
  API_PREFIX,
  CONFIRM_ENV,
  CONFIRM_VALUE,
  CONTRACT_ROUTE_KEYS,
  DEV_FE_ORIGIN,
  ProbeConfigError,
  buildChecks,
  judgeCatchAll,
  judgeHandoff,
  judgeLoginLimit,
  judgeNormalization,
  judgePreflight,
  judgeRedirect,
  judgeSpoof,
  resolveMode,
  runProbe,
  validateBaseUrl,
} from './probe-lib.mjs';
import { main } from './probe.mjs';

const HOST = 'https://api.devai.ranikunlabs.com';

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

test('preflight: 정확한 Origin과 session 자격 증명은 PASS', () => {
  assert.equal(
    judgePreflight('session/login', resp(204, {
      'Access-Control-Allow-Origin': DEV_FE_ORIGIN,
      'Access-Control-Allow-Credentials': 'true',
    })).result,
    'PASS',
  );
  assert.equal(
    judgePreflight('signup', resp(204, { 'Access-Control-Allow-Origin': DEV_FE_ORIGIN })).result,
    'PASS',
  );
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
