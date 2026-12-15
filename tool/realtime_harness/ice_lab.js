/*
 * ICE lab (Prompt 49): an isolated remote_control_backend whose ICE
 * configuration can be changed between scenarios, and a check of the
 * credentials it issues against a real coturn.
 *
 *   tests --> fault_relay.js :3010 --> this backend 127.0.0.1:BACKEND_PORT
 *                                          ┆ same TURN_AUTH_SECRET
 *                                        coturn TURN_HOST:TURN_PORT
 *
 * It never touches the shared backend: it runs the `dist` of a copy
 * (BACKEND_DIR) against a disposable database. The secrets come from LAB_ENV, a
 * JSON file outside the repository; they reach the backend through its
 * environment and are never printed. coturn is started apart, with the same
 * secret; see README.md, "ICE configuration (Prompt 49)".
 *
 *   POST /backend {"stun": bool, "turn": ["udp","tcp"], "ttlSeconds": n,
 *                  "env": {...}}
 *        restarts the backend with exactly that ICE configuration, plus any
 *        other variable in "env", and answers once it listens
 *   POST /turn {"username": "...", "credential": "...", "transport": "udp"}
 *        runs coturn's own client with those credentials: allocation,
 *        permission, channel and data both ways. Answers whether coturn
 *        accepted them; the credentials are not logged
 *
 * Env: BACKEND_DIR, LAB_ENV, BACKEND_HOST (127.0.0.1), BACKEND_PORT (3200),
 * LAB_PORT (3012), TURN_HOST, TURN_PORT (3478), TURN_URL_HOST (TURN_HOST: what
 * goes in the URLs, when clients reach coturn through another address),
 * TURN_CLIENT: the command that runs turnutils_uclient, as a JSON array
 * (["wsl.exe","-d","<distro>","--","turnutils_uclient"]).
 */
'use strict';

const fs = require('fs');
const http = require('http');
const net = require('net');
const path = require('path');
const { spawn, execFile } = require('child_process');

const env = process.env;
const BACKEND_DIR = env.BACKEND_DIR;
const BACKEND_HOST = env.BACKEND_HOST ?? '127.0.0.1';
const BACKEND_PORT = Number(env.BACKEND_PORT ?? 3200);
const LAB_PORT = Number(env.LAB_PORT ?? 3012);
const TURN_HOST = env.TURN_HOST;
const TURN_PORT = Number(env.TURN_PORT ?? 3478);
const TURN_URL_HOST = env.TURN_URL_HOST ?? TURN_HOST;
const TURN_CLIENT = JSON.parse(env.TURN_CLIENT ?? '["turnutils_uclient"]');
const secrets = JSON.parse(fs.readFileSync(env.LAB_ENV, 'utf8'));

const log = (entry) =>
  console.log(JSON.stringify({ t: new Date().toISOString().slice(11, 23), ...entry }));

// ---------------------------------------------------------------- backend

let backend = null;

const stopBackend = () =>
  new Promise((resolve) => {
    const child = backend;
    backend = null;
    if (!child || child.exitCode !== null) return resolve();
    child.once('exit', () => resolve());
    child.kill();
  });

const listening = async (timeoutMs) => {
  const deadline = Date.now() + timeoutMs;
  while (Date.now() < deadline) {
    const up = await new Promise((resolve) => {
      const socket = net.connect(BACKEND_PORT, BACKEND_HOST);
      socket.once('connect', () => (socket.destroy(), resolve(true)));
      socket.once('error', () => resolve(false));
    });
    if (up) return true;
    await new Promise((resolve) => setTimeout(resolve, 150));
  }
  return false;
};

const startBackend = async ({ stun = false, turn = [], ttlSeconds = 3600, env: extra = {} }) => {
  await stopBackend();
  const ice = {
    ICE_STUN_URLS: stun ? `stun:${TURN_URL_HOST}:${TURN_PORT}` : '',
    TURN_ENABLED: String(turn.length > 0),
    ICE_TURN_URLS: turn
      .map((transport) => `turn:${TURN_URL_HOST}:${TURN_PORT}?transport=${transport}`)
      .join(','),
    TURN_CREDENTIAL_TTL_SECONDS: String(ttlSeconds),
  };
  const out = fs.openSync(path.join(BACKEND_DIR, 'lab-backend.log'), 'a');
  backend = spawn(process.execPath, ['dist/main.js'], {
    cwd: BACKEND_DIR,
    stdio: ['ignore', out, out],
    env: {
      ...env,
      DATABASE_URL: secrets.DATABASE_URL,
      JWT_SECRET_KEY: secrets.JWT_SECRET_KEY,
      DEVICE_JWT_SECRET: secrets.DEVICE_JWT_SECRET,
      TURN_AUTH_SECRET: secrets.TURN_AUTH_SECRET,
      PORT: String(BACKEND_PORT),
      ...ice,
      ...extra,
    },
  });
  fs.closeSync(out);
  const child = backend;
  child.once('exit', (code) => log({ ev: 'backend-exit', pid: child.pid, code }));
  const up = await listening(30000);
  log({ ev: 'backend', pid: child.pid, up, stun, turn, ttlSeconds, extra: Object.keys(extra) });
  return { up, pid: child.pid };
};

// ------------------------------------------------------------------ coturn

/** Whether coturn lets these credentials allocate a relay and send through it. */
const checkTurn = ({ username, credential, transport = 'udp' }) =>
  new Promise((resolve) => {
    const [command, ...prefix] = TURN_CLIENT;
    const args = [
      ...prefix,
      ...['-y', '-n', '5', '-l', '100', '-m', '1', '-p', String(TURN_PORT)],
      ...(transport === 'tcp' ? ['-t'] : []),
      ...['-u', username, '-w', credential, TURN_HOST],
    ];
    execFile(command, args, { timeout: 25000 }, (error, stdout, stderr) => {
      const text = `${stdout}${stderr}`.replace(/\0/g, '');
      const lost = /Total lost packets (\d+)/.exec(text);
      const refused = /error (4\d\d)/i.exec(text);
      const answer = {
        transport,
        accepted: lost !== null && Number(lost[1]) === 0,
        lostPackets: lost ? Number(lost[1]) : null,
        refusedWith: refused ? Number(refused[1]) : null,
        ...(error?.killed ? { timedOut: true } : {}),
      };
      log({ ev: 'turn', ...answer });
      resolve(answer);
    });
  });

// ----------------------------------------------------------------- control

http
  .createServer((req, res) => {
    let body = '';
    req.on('data', (chunk) => (body += chunk));
    req.on('end', async () => {
      const reply = (status, value) => {
        res.writeHead(status, { 'content-type': 'application/json' });
        res.end(JSON.stringify(value));
      };
      try {
        const command = body ? JSON.parse(body) : {};
        if (req.url === '/backend') return reply(200, await startBackend(command));
        if (req.url === '/turn') return reply(200, await checkTurn(command));
        reply(404, {});
      } catch (error) {
        // Only the message: the command may carry credentials.
        reply(500, { error: error.code ?? error.name });
      }
    });
  })
  .listen(LAB_PORT, '127.0.0.1', () => log({ ev: 'listening', port: LAB_PORT, pid: process.pid }));

const shutdown = () => stopBackend().then(() => process.exit(0));
process.on('SIGINT', shutdown);
process.on('SIGTERM', shutdown);
