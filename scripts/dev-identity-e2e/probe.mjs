#!/usr/bin/env node
// DEV Identity Lambda 경로·보안 probe CLI (RPL-450).
// 기본은 dry-run(요청 목록만 출력). 실제 전송은 --execute 와 DEV_E2E_CONFIRM=I_UNDERSTAND_DEV_ONLY 가 둘 다 있을 때만.
// 사용법은 README.md 를 본다.
import { parseArgs } from 'node:util';
import { pathToFileURL } from 'node:url';
import { createPinnedFetch } from './probe-transport.mjs';
import {
  CONFIRM_ENV,
  CONFIRM_VALUE,
  LOGIN_LIMIT_WARNING,
  ProbeConfigError,
  formatSummaryKo,
  resolveMode,
  runProbe,
  validateBaseUrl,
} from './probe-lib.mjs';

const USAGE = `사용법: node scripts/dev-identity-e2e/probe.mjs --base-url <https://api.devai.ranikunlabs.com> [옵션]

옵션:
  --base-url <url>        대상 호스트(허용 목록만). 필수.
  --execute               실제 DEV 요청을 보낸다. 환경변수 ${CONFIRM_ENV}=${CONFIRM_VALUE} 도 필요하다.
  --rate-limit-probe      login 한도 probe를 켠다(기본 꺼짐). 이 IP가 60초 로그인 제한될 수 있다. 고정 egress IP에서 실행한다.
  --disconnect-enabled    handoff 경로가 켜진 상태라고 가정한다(기본: 꺼짐).
  --google-enabled        Google 로그인 라우트가 켜진 상태라고 가정한다(기본: 꺼짐). 꺼지면 google/* 항목은 NOT_RUN이다.
  --help                  이 도움말.

결과: stdout 에 JSON, stderr 에 한국어 요약. 실패(FAIL)가 있으면 종료 코드 1, 설정 오류는 2.`;

export async function main(argv, env = process.env, io = {}) {
  const stdout = io.stdout ?? process.stdout;
  const stderr = io.stderr ?? process.stderr;
  try {
    const { values } = parseArgs({
      args: argv,
      strict: true,
      options: {
        'base-url': { type: 'string' },
        execute: { type: 'boolean', default: false },
        'rate-limit-probe': { type: 'boolean', default: false },
        'disconnect-enabled': { type: 'boolean', default: false },
        'google-enabled': { type: 'boolean', default: false },
        help: { type: 'boolean', default: false },
      },
    });
    if (values.help) {
      stdout.write(`${USAGE}\n`);
      return 0;
    }
    const baseUrl = validateBaseUrl(values['base-url']);
    const mode = resolveMode({ execute: values.execute, env });
    if (mode === 'execute' && values['rate-limit-probe']) {
      stderr.write(`${LOGIN_LIMIT_WARNING}\n`);
    }
    if (mode === 'execute') {
      stderr.write(`실행 시작: ${baseUrl} (DEV 확인 환경변수 확인됨)\n`);
    }
    const report = await runProbe({
      baseUrl,
      mode,
      rateLimitProbe: values['rate-limit-probe'],
      disconnectEnabled: values['disconnect-enabled'],
      googleEnabled: values['google-enabled'],
      // execute는 소켓 1개로 고정한 전송기를 쓴다(한도 probe의 egress 고정). dry-run은 전송하지 않는다.
      fetchImpl: io.fetchImpl ?? (mode === 'execute' ? createPinnedFetch({ env }) : globalThis.fetch),
      timeoutMs: io.timeoutMs,
      sleepImpl: io.sleepImpl,
    });
    stdout.write(`${JSON.stringify(report, null, 2)}\n`);
    stderr.write(`${formatSummaryKo(report)}\n`);
    return report.ok ? 0 : 1;
  } catch (error) {
    if (error instanceof ProbeConfigError) {
      stderr.write(`설정 오류: ${error.message}\n`);
      return error.exitCode;
    }
    stderr.write(`실행 오류: ${error?.message ?? error}\n`);
    return 2;
  }
}

const isEntrypoint = process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href;
if (isEntrypoint) {
  process.exitCode = await main(process.argv.slice(2));
}
