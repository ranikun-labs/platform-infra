// execute 모드 전용 전송기 (RPL-450). 한도 probe가 같은 egress 연결을 쓰도록 소켓을 1개로 고정한다.
// 이유: 실행 환경의 egress가 바뀌면 DEV 카운터 버킷이 나뉘어 429가 관측되지 않는다.
// undici 의존성을 쓰지 않고 node:https Agent(keepAlive, maxSockets 1)로 같은 효과를 낸다.
// HTTPS_PROXY가 있으면 CONNECT 터널을 먼저 열고 그 위에 TLS를 올린다. 인증 정보는 출력하지 않는다.
import https from 'node:https';
import net from 'node:net';
import tls from 'node:tls';

function tunnelError(message) {
  return Object.assign(new Error(message), { name: 'TunnelError' });
}

// proxy를 거쳐 host:port 까지 CONNECT 터널을 열고, 그 위에 TLS 소켓을 만들어 cb(err, socket)로 넘긴다.
function openTunnel(proxy, host, port, cb) {
  const socket = net.connect(Number(proxy.port || 80), proxy.hostname);
  let buf = '';
  let settled = false;
  const done = (err, value) => {
    if (settled) return;
    settled = true;
    if (err) socket.destroy();
    cb(err, value);
  };
  socket.once('error', (e) => done(e));
  socket.once('connect', () => {
    const auth = proxy.username
      ? `Proxy-Authorization: Basic ${Buffer.from(
          `${decodeURIComponent(proxy.username)}:${decodeURIComponent(proxy.password)}`,
        ).toString('base64')}\r\n`
      : '';
    socket.write(`CONNECT ${host}:${port} HTTP/1.1\r\nHost: ${host}:${port}\r\n${auth}\r\n`);
  });
  socket.on('data', function onData(chunk) {
    buf += chunk.toString('latin1');
    const end = buf.indexOf('\r\n\r\n');
    if (end === -1) return;
    socket.removeListener('data', onData);
    const statusLine = buf.slice(0, buf.indexOf('\r\n'));
    if (!/^HTTP\/1\.[01] 200/.test(statusLine)) {
      done(tunnelError(`프록시가 CONNECT를 거부했다(${statusLine.split(' ')[1] ?? '응답 없음'})`));
      return;
    }
    const tlsSocket = tls.connect({ socket, servername: host });
    tlsSocket.once('secureConnect', () => done(null, tlsSocket));
    tlsSocket.once('error', (e) => done(e));
  });
  return socket;
}

function toResponse(status, rawHeaders, buf) {
  const headers = new Map(
    Object.entries(rawHeaders).map(([k, v]) => [k.toLowerCase(), Array.isArray(v) ? v.join(', ') : String(v)]),
  );
  return {
    status,
    headers,
    arrayBuffer: async () => buf,
    text: async () => buf.toString('utf8'),
  };
}

// fetch와 같은 모양(status, headers, text, arrayBuffer)을 돌려주는 함수를 만든다. 소켓 1개로 고정된 Agent를 쓴다.
export function createPinnedFetch({ env = process.env } = {}) {
  const proxyRaw = env.HTTPS_PROXY || env.https_proxy || '';
  const proxy = proxyRaw ? new URL(proxyRaw) : null;
  const agent = new https.Agent({ keepAlive: true, maxSockets: 1, maxFreeSockets: 1 });
  const seenSockets = new WeakSet();
  let socketCount = 0;
  if (proxy) {
    agent.createConnection = (options, oncreate) => {
      openTunnel(proxy, options.host, options.port ?? 443, (err, socket) => oncreate(err, socket));
    };
  }

  const pinnedFetch = (url, init = {}) =>
    new Promise((resolve, reject) => {
      const u = new URL(url);
      const body = init.body;
      const headers = { ...(init.headers ?? {}) };
      if (body !== undefined) headers['Content-Length'] = Buffer.byteLength(body);
      const req = https.request(
        {
          host: u.hostname,
          port: 443,
          method: init.method ?? 'GET',
          path: `${u.pathname}${u.search}`,
          headers,
          agent,
        },
        (res) => {
          const chunks = [];
          res.on('data', (c) => chunks.push(c));
          res.on('end', () => resolve(toResponse(res.statusCode, res.headers, Buffer.concat(chunks))));
          res.on('error', reject);
        },
      );
      // 요청이 배정받은 소켓을 센다. 같은 소켓 재사용은 한 번만 센다.
      req.on('socket', (s) => {
        if (!seenSockets.has(s)) {
          seenSockets.add(s);
          socketCount += 1;
        }
      });
      req.on('error', reject);
      if (init.signal) {
        init.signal.addEventListener('abort', () => {
          req.destroy(Object.assign(new Error('요청 시간 초과'), { name: 'TimeoutError' }));
        });
      }
      req.end(body);
    });
  pinnedFetch.agent = agent;
  pinnedFetch.socketCount = () => socketCount;
  return pinnedFetch;
}
