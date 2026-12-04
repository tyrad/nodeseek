import { execFileSync } from 'node:child_process';
import { randomBytes } from 'node:crypto';
import { readFileSync, writeFileSync } from 'node:fs';
import { createServer } from 'node:https';
import { join } from 'node:path';

export async function startKomariFixture(directory) {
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
  const alpha = { id: 'alpha', key: originalKey, cpu: 72, nodes: ['Alpha One', 'Alpha Two', 'Alpha Three', 'Alpha Four'] };
  const beta = { id: 'beta', key: secondKey, cpu: 37, nodes: ['Beta Server'] };
  const publicPanel = { id: 'public', key: null, cpu: 19, nodes: ['Public Server'] };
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
    switch (pathname) {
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
        body = { data: panel.nodes.map((name, index) => ({
          uuid: nodeId(index), name, cpu_cores: 2, mem_total: 100, disk_total: 100, weight: index,
        })) };
      } else if (pathname === '/api/rpc2') {
        body = { result: Object.fromEntries(panel.nodes.map((_, index) => [nodeId(index), {
          client: nodeId(index), online: true, cpu: panel.cpu, time: sampleAt, ram: 23, ram_total: 100, disk: 53, disk_total: 100,
        }])) };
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
    for (const server of servers) {
      server.close();
      server.closeAllConnections();
    }
  }
  try {
    for (const panel of [alpha, beta, publicPanel]) {
      const server = createServer(tls, (request, response) => respond(panel, request, response));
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
    requests, alpha, beta, publicPanel, originalKey, replacementKey, secondKey,
    ca: join(directory, 'ca.crt'),
    rotate() { alpha.key = replacementKey; alpha.cpu = 88; },
    close,
  };
}
