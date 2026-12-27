import { execFileSync } from 'node:child_process';
import { createHash, randomBytes } from 'node:crypto';
import { readFileSync, writeFileSync } from 'node:fs';
import { createServer } from 'node:https';
import { join } from 'node:path';

export async function startKomariFixture(directory, { cfOnly = false, nzOnly = false } = {}) {
  const openssl = (...args) => execFileSync('openssl', args, { cwd: directory, stdio: 'ignore' });
  openssl('req', '-x509', '-newkey', 'rsa:2048', '-nodes', '-days', '1', '-subj', '/CN=NodeSeek Widget E2E',
    '-addext', 'basicConstraints=critical,CA:TRUE', '-addext', 'keyUsage=critical,keyCertSign,cRLSign',
    '-keyout', 'ca.key', '-out', 'ca.crt');
  openssl('req', '-newkey', 'rsa:2048', '-nodes', '-subj', '/CN=127.0.0.1', '-keyout', 'server.key', '-out', 'server.csr');
  writeFileSync(join(directory, 'server.ext'), 'basicConstraints=critical,CA:FALSE\n' +
    'keyUsage=critical,digitalSignature,keyEncipherment\nextendedKeyUsage=serverAuth\nsubjectAltName=IP:127.0.0.1\n');
  openssl('x509', '-req', '-in', 'server.csr', '-CA', 'ca.crt', '-CAkey', 'ca.key', '-CAcreateserial',
    '-days', '1', '-sha256', '-extfile', 'server.ext', '-out', 'server.crt');

  const credential = () => 'fixture-' + randomBytes(8).toString('hex');
  const originalKey = credential(), replacementKey = credential(), secondKey = credential();
  const secrets = [originalKey, replacementKey, secondKey];
  const redact = value => secrets.reduce((text, secret) => text.replaceAll(secret, '[redacted]'), value);
  const requests = [];
  const nezha = { id: 'nezha' };
  const sockets = new Set();
  function stream(request, socket) {
    const fromWidget = /ProbeWidget/i.test(request.headers['user-agent']);
    const item = { path: request.url, fromWidget, closed: false, frames: 0 };
    requests.push(item);
    if (request.headers.cookie || request.headers.authorization || request.headers.origin !== nezha.url ||
        request.url !== '/api/v1/ws/server') return socket.destroy();
    if (nezha.private) {
      const body = JSON.stringify({ error: 'ApiErrorUnauthorized' });
      return socket.end('HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nConnection: close\r\nContent-Length: ' +
        Buffer.byteLength(body) + '\r\n\r\n' + body);
    }
    const key = request.headers['sec-websocket-key'];
    const accept = createHash('sha1').update(key + '258EAFA5-E914-47DA-95CA-C5AB0DC85B11').digest('base64');
    socket.write(['HTTP/1.1 101 Switching Protocols', 'Upgrade: websocket', 'Connection: Upgrade',
      'Sec-WebSocket-Accept: ' + accept, '', ''].join('\r\n'));
    sockets.add(socket);
    function send() {
      const servers = ['HK-01', 'SG-02', 'JP-03'].map((name, i) => ({
        name, id: 1 + i, last_active: new Date().toISOString(), host: { mem_total: 100 },
        state: { cpu: i ? 12 : fromWidget ? 93 : 71, mem_used: 32 },
      }));
      const frame = Buffer.from(JSON.stringify({ now: Date.now(), online: 19, servers }));
      socket.write(Buffer.concat([Buffer.from([129, 126, frame.length >> 8, frame.length & 255]), frame]));
      item.frames++;
    }
    const timer = setInterval(send, 2000);
    socket.on('error', () => socket.destroy());
    socket.on('data', chunk => { if (chunk[0] === 136) socket.end(Buffer.from([136, 0])); });
    socket.on('close', () => { clearInterval(timer); sockets.delete(socket); item.closed = true; });
    send();
  }
  const alpha = { id: 'alpha', key: originalKey, cpu: 72, nodes: ['Alpha One', 'Alpha Two', 'Alpha Three', 'Alpha Four'] };
  const beta = { id: 'beta', key: secondKey, cpu: 37, nodes: ['Beta Server'] };
  const publicPanel = { id: 'public', key: null, cpu: 19, nodes: ['Public Server'] };
  // 「需要关注」小组件用的公开面板：每台机器单独给 CPU、内存、硬盘、在线和到期时间。
  const hours = value => new Date(Date.now() + value * 3_600_000).toISOString();
  // 组件按日历日计数，固定多加几小时会使晚间运行跨到第 4 天。
  const expiry = days => {
    const date = new Date();
    date.setDate(date.getDate() + days);
    return date.toISOString();
  };
  const attentionFleet = [
    { name: 'Fleet Down', online: false, cpu: 0, ram: 0, disk: 30, seenHoursAgo: 2.5 },
    { name: 'Fleet Hot', cpu: 95, ram: 41 },
    { name: 'Fleet Disk', cpu: 6, ram: 22, disk: 96 },
    { name: 'Fleet Renew', cpu: 12, ram: 31, expiresInDays: 3 },
    { name: 'Fleet Edge', cpu: 72, ram: 58 },
    { name: 'Fleet Cache', cpu: 61, ram: 84 },
    { name: 'Fleet Batch', cpu: 40, ram: 70 },
  ];
  // 负载恢复，只剩一台快到期：到期机器排第一，再按 CPU 列两台，其余四台汇总上限（CPU 61%、内存 87%）。
  const calmFleet = [
    { name: 'Fleet Down', cpu: 18, ram: 79 },
    { name: 'Fleet Hot', cpu: 83, ram: 41 },
    { name: 'Fleet Disk', cpu: 6, ram: 22 },
    { name: 'Fleet Renew', cpu: 12, ram: 31, expiresInDays: 3 },
    { name: 'Fleet Edge', cpu: 72, ram: 58 },
    { name: 'Fleet Cache', cpu: 61, ram: 87 },
    { name: 'Fleet Batch', cpu: 37, ram: 70 },
  ];
  const fleet = { id: 'fleet', key: null, cpu: 0, specs: attentionFleet, nodes: attentionFleet.map(spec => spec.name) };
  const cfsm = { id: 'cfsm', key: null };
  const tls = { key: readFileSync(join(directory, 'server.key')), cert: readFileSync(join(directory, 'server.crt')) };
  const servers = [];

  const respond = (panel, request, response) => {
    request.resume();
    const { pathname, searchParams } = new URL(request.url, 'https://localhost');
    const nodeId = index => `${panel.id}-${index + 1}`;
    const key = request.headers.authorization;
    const auth = key === undefined ? 'missing' : (panel.key && key === 'Bearer ' + panel.key ? 'valid' : 'invalid');
    const allowed = !request.headers.cookie && (panel.key ? auth === 'valid' : auth === 'missing');
    const agent = (request.headers['user-agent'] ?? '').split(' CFNetwork/')[0];
    const fromWidget = /ProbeWidget/i.test(agent);
    const sampleAt = new Date().toISOString();
    let http, body;
    if (panel === nezha && panel.key && !allowed) {
      http = 401;
      body = { error: 'ApiErrorUnauthorized' };
    } else if (panel === nezha) {
      http = 200;
      let data = {};
      if (pathname === '/api/v1/server') data = [{ id: 1, name: 'Private HK', last_active: new Date().toISOString(),
        state: { cpu: fromWidget ? 86 : 39, mem_used: 45 }, host: { mem_total: 100 } }];
      if (pathname.endsWith('/setting')) data = { tsdb_enabled: true, config: {} };
      if (pathname === '/api/v1/service') data = { services: { 7: { service_name: 'CU-HK' } } };
      const metric = pathname.match(/^\/api\/v1\/server\/(\d+)\/metrics$/);
      if (metric) data = { metric: 'cpu', server_id: Number(metric[1]),
        data_points: Array.from({ length: 36 }, (_, index) => ({ ts: Date.now() - (36 - index) * 90_000, value: 20 + index })) };
      const match = pathname.match(/^\/api\/v1\/server\/(\d+)\/service$/);
      if (match) data = [{ monitor_id: 7, monitor_name: 'CU-HK', server_id: Number(match[1]),
        created_at: [Date.now() - 300000], avg_delay: [fromWidget ? 165 : 28] }];
      body = nezha.private && auth !== 'valid' ? { error: 'ApiErrorUnauthorized' } : { success: true, data };
    } else if (panel === cfsm) {
      http = 200;
      if (pathname === '/api/config') {
        body = { version: '2.8.8 Beta3', is_public: true, turnstile_enabled: false };
      } else if (pathname === '/api/servers') {
        const base = { last_updated: Date.now(), cpu: 12, ram_used: 32, ram_total: 100, disk_used: 20, disk_total: 100 };
        body = {
          sysConfig: { custom_ct_name: 'CT-HK', custom_cu_name: 'CU-HK', node_1_name: 'Tokyo' },
          servers: [
            { ...base, id: 'a', name: 'HK-01', ping_mode: 'tcp', ping_ct: 40, loss_ct: 0, ping_cu: null, loss_cu: 100,
              ping_node_1: null, loss_node_1: 100, ping: [{ ts: Date.now() - 60000, ct: 39, cu: 171 }] },
            { ...base, id: 'b', name: 'SG-02', ping_mode: 'icmp', ping_ct: 267, loss_ct: 25, ping_cu: null, loss_cu: 100 },
            { ...base, id: 'c', name: 'JP-03', ping_ct: false, loss_ct: false, ping_cu: 'false' },
          ],
          // 与列表同一时刻的即时值。小组件必须自己请求，复用 App 快照只能得到 152 ms。
          latestReportUpdates: [
            { serverId: 'a', samples: [
              { ts: base.last_updated, data: { ping_ct: 28, loss_ct: 0, ping_cu: fromWidget ? 165 : 152 } },
              // 下一轮只有残缺字段，不能抹掉 CT 读数，也不能给已恢复的 CU 补上旧丢包率。
              { ts: base.last_updated + 1, data: { ping_ct: null, loss_cu: 100 } },
            ] },
          ],
        };
      } else if (pathname === '/api/history/all') {
        body = [];
      } else {
        http = 404;
        body = {};
      }
    } else switch (pathname) {
    case '/api/version':
      http = 200;
      body = { data: { version: '1.6.1-e2e' } };
      break;
    case '/api/public':
      http = 200;
      body = { data: { private_site: Boolean(panel.key) } };
      break;
    default:
      if (!allowed) {
        http = 401;
        body = { status: 'error', message: 'Private site is enabled, please login first.' };
        break;
      }
      http = 200;
      if (pathname === '/api/nodes') {
        body = { data: panel.nodes.map((name, index) => {
          const spec = panel.specs?.[index];
          return {
            uuid: nodeId(index), name, region: spec ? '🇺🇸' : undefined, cpu_cores: 2, mem_total: 100, disk_total: 100, weight: index,
            expired_at: spec?.expiresInDays === undefined ? undefined : expiry(spec.expiresInDays),
          };
        }) };
      } else if (pathname === '/api/task/ping' && panel === fleet) {
        body = { data: [
          { id: 1, name: 'HK Telecom', type: 'tcp', clients: [nodeId(1), nodeId(3)] },
          { id: 2, name: '广东联通', type: 'icmp', clients: [nodeId(1), nodeId(3), nodeId(4)] },
          { id: 3, name: 'Tokyo HTTP 健康检查线路', type: 'http', clients: [nodeId(1)] },
        ] };
      } else if (pathname === '/api/rpc2') {
        body = { result: Object.fromEntries(panel.nodes.map((_, index) => {
          const spec = panel.specs?.[index] ?? {};
          return [nodeId(index), {
            ping: panel === fleet && [1, 3].includes(index) ? {
              1: { name: 'HK Telecom', latest: 165, avg: 168, loss: 0 },
              2: { name: '广东联通', latest: index === 1 ? -1 : 28, avg: index === 1 ? 0 : 34, loss: index === 1 ? 100 : 0 },
              ...(index === 1 ? { 3: { name: 'Tokyo HTTP 健康检查线路', latest: 265, avg: 270, loss: 0 } } : {}),
            } : undefined,
            client: nodeId(index), online: spec.online ?? true, cpu: spec.cpu ?? panel.cpu,
            time: spec.seenHoursAgo === undefined ? sampleAt : hours(-spec.seenHoursAgo),
            ram: spec.ram ?? 23, ram_total: 100, disk: spec.disk ?? 53, disk_total: 100,
          }];
        })) };
      } else if (pathname === '/api/records/load' && panel.nodes.some((_, index) => searchParams.get('uuid') === nodeId(index))) {
        body = { data: { records: Array.from({ length: 6 }, (_, index) => ({
          time: new Date(Date.now() - (5 - index) * 60_000).toISOString(), cpu: panel.cpu - 5 + index,
        })) } };
      } else {
        http = 404;
        body = {};
      }
    }
    const node = searchParams.get('uuid');
    requests.push({
      at: sampleAt, panel: panel.id, path: redact(pathname), node: node === null ? null : redact(node),
      auth, http, fromWidget, agent: redact(agent), keyInURL: secrets.some(secret => request.url.includes(secret)),
    });
    response.writeHead(http, { 'Content-Type': 'application/json' });
    response.end(JSON.stringify(body));
  };

  function close() {
    for (const socket of sockets) socket.destroy();
    for (const server of servers) {
      server.close();
      server.closeAllConnections();
    }
  }
  try {
    const panels = nzOnly ? [nezha] : cfOnly ? [cfsm] : [alpha, beta, publicPanel, fleet];
    for (const panel of panels) {
      const server = createServer(tls, (request, response) => respond(panel, request, response));
      if (panel === nezha) server.on("upgrade", stream);
      servers.push(server);
      await new Promise((resolve, reject) => {
        server.once('error', reject);
        server.listen(0, '127.0.0.1', resolve);
      });
      panel.url = 'https://127.0.0.1:' + server.address().port;
    }
  } catch (error) {
    close();
    throw error;
  }

  return {
    requests, nezha, alpha, beta, publicPanel, fleet, cfsm, originalKey, replacementKey, secondKey,
    ca: join(directory, 'ca.crt'),
    secureNezha() {
      nezha.private = true;
      nezha.key = 'nzp_' + randomBytes(16).toString('hex');
      secrets.push(nezha.key);
    },
    rotate() { alpha.key = replacementKey; alpha.cpu = 88; },
    calmFleet() { fleet.specs = calmFleet; },
    close,
  };
}
