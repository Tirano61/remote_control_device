/*
 * A technician for transport tests (Prompt 49). remote_control_web does not ask
 * for the ICE configuration yet, so it cannot show a connection in which both
 * ends use TURN. This does: a headless Chrome of its own, with a throwaway
 * profile, running ice_technician.html against an isolated backend.
 *
 *   node tool/realtime_harness/ice_technician.js
 *   curl -X POST 127.0.0.1:3014 -d '{"do":"assign"}'
 *
 *   assign                     takes the WAITING request and answers its id
 *   session                    creates the remote session once the tablet's user
 *                              accepted, and joins its room
 *   negotiate {onlyRelay}      a new peer connection and its offer, with the
 *                              configuration the backend issues to the
 *                              technician. onlyRelay drops the tablet's
 *                              candidates that are not `relay`, so that the
 *                              connection exists only if its TURN works.
 *                              bare: no ICE server on this side, which is what
 *                              remote_control_web does today
 *   adopt                      after a restart of this script: joins the session
 *                              the technician has live, as the console does
 *   stats                      the selected pair, types only: no address
 *   activate | close           POST /remote-sessions/:id/...
 *   command {message}          one control command, and its ack
 *   setDevice {deviceId, isActive}   PATCH /devices/:id as the admin
 *   newDevice                  creates a device and an enrollment code
 *
 * The accounts come from LAB_ENV (see ice_lab.js). Nothing it prints or answers
 * carries a token, a credential, an SDP or an address. The enrollment code is
 * the exception, in the answer to newDevice only: somebody has to type it.
 *
 * Env: LAB_ENV, BACKEND (http://127.0.0.1:3200), PAGE_PORT (5174, the origin the
 * backend must allow), CTL_PORT (3014), CHROME, SOCKET_IO_JS (the browser build
 * of socket.io-client 4).
 */
'use strict';

const fs = require('fs');
const http = require('http');
const os = require('os');
const path = require('path');
const { spawn } = require('child_process');

const env = process.env;
const BACKEND = env.BACKEND ?? 'http://127.0.0.1:3200';
const PAGE_PORT = Number(env.PAGE_PORT ?? 5174);
const CTL_PORT = Number(env.CTL_PORT ?? 3014);
const CHROME = env.CHROME ?? 'C:/Program Files/Google/Chrome/Application/chrome.exe';
const accounts = JSON.parse(fs.readFileSync(env.LAB_ENV, 'utf8'));
const sleep = (ms) => new Promise((resolve) => setTimeout(resolve, ms));

// -------------------------------------------------------------------- REST

const rest = async (method, route, token, body) => {
  const response = await fetch(`${BACKEND}${route}`, {
    method,
    headers: { 'content-type': 'application/json', ...(token ? { authorization: `Bearer ${token}` } : {}) },
    body: body === undefined ? undefined : JSON.stringify(body),
  });
  const json = await response.json().catch(() => null);
  if (!response.ok) throw new Error(`${method} ${route} → ${response.status} ${json?.message ?? ''}`);
  return json;
};
const login = async (email, password) =>
  (await rest('POST', '/auth/login', null, { email, password })).token;
const asAdmin = () => login(accounts.ADMIN_EMAIL, accounts.ADMIN_PASSWORD);

const asTechnician = async () => {
  try {
    return await login(accounts.TECH_EMAIL, accounts.TECH_PASSWORD);
  } catch (_) {
    await rest('POST', '/auth/register', await asAdmin(), {
      email: accounts.TECH_EMAIL,
      password: accounts.TECH_PASSWORD,
      fullName: 'P49 Tecnico',
      roles: ['tecnico'],
    });
    return login(accounts.TECH_EMAIL, accounts.TECH_PASSWORD);
  }
};

// ------------------------------------------------------------------ Chrome

http
  .createServer((req, res) => {
    const file = req.url === '/socket.io.js' ? env.SOCKET_IO_JS : path.join(__dirname, 'ice_technician.html');
    res.writeHead(200, { 'content-type': req.url.endsWith('.js') ? 'text/javascript' : 'text/html' });
    fs.createReadStream(file).pipe(res);
  })
  .listen(PAGE_PORT, 'localhost');

const launch = async () => {
  const profile = fs.mkdtempSync(path.join(os.tmpdir(), 'rc-ice-'));
  const chrome = spawn(
    CHROME,
    [
      ...['--headless=new', '--remote-debugging-port=0', `--user-data-dir=${profile}`],
      ...['--no-first-run', '--no-default-browser-check', '--disable-extensions', '--disable-sync'],
      ...['--autoplay-policy=no-user-gesture-required', 'about:blank'],
    ],
    { stdio: 'ignore' },
  );
  const portFile = path.join(profile, 'DevToolsActivePort');
  for (let i = 0; i < 100 && !fs.existsSync(portFile); i++) await sleep(100);
  await sleep(200);
  const base = `http://127.0.0.1:${fs.readFileSync(portFile, 'utf8').split('\n')[0].trim()}`;
  const target = await (
    await fetch(`${base}/json/new?http://localhost:${PAGE_PORT}/`, { method: 'PUT' })
  ).json();
  const socket = new WebSocket(target.webSocketDebuggerUrl);
  await new Promise((resolve, reject) => ((socket.onopen = resolve), (socket.onerror = reject)));
  const pending = new Map();
  let nextId = 0;
  socket.onmessage = ({ data }) => {
    const { id, result, error } = JSON.parse(data);
    if (!id) return;
    const { resolve, reject } = pending.get(id);
    pending.delete(id);
    if (error) reject(new Error(error.message));
    else resolve(result);
  };
  const evaluate = async (expression) => {
    const { result, exceptionDetails } = await new Promise((resolve, reject) => {
      const id = ++nextId;
      pending.set(id, { resolve, reject });
      const params = { expression, awaitPromise: true, returnByValue: true };
      socket.send(JSON.stringify({ id, method: 'Runtime.evaluate', params }));
    });
    if (exceptionDetails) throw new Error(exceptionDetails.exception?.description ?? exceptionDetails.text);
    return result.value;
  };
  const stop = async () => {
    chrome.kill();
    await sleep(800);
    fs.rmSync(profile, { recursive: true, force: true, maxRetries: 10, retryDelay: 300 });
  };
  for (let i = 0; i < 50 && !(await evaluate('typeof window.technician')).includes('object'); i++) await sleep(100);
  return { pid: chrome.pid, evaluate, stop };
};

// ----------------------------------------------------------------- actions

(async () => {
  const page = await launch();
  let token = null;
  let requestId = null;
  let sessionId = null;
  const call = (name, ...args) =>
    page.evaluate(`window.technician.${name}(${args.map((it) => JSON.stringify(it)).join(',')})`);
  const waitFor = async (read, what, seconds = 120) => {
    for (let i = 0; i < seconds * 4; i++) {
      const value = await read();
      if (value) return value;
      await sleep(250);
    }
    throw new Error(`timed out: ${what}`);
  };

  const actions = {
    async newDevice({ name = 'P49 T10A' }) {
      const admin = await asAdmin();
      const device = await rest('POST', '/devices', admin, { name });
      const enrollment = await rest('POST', `/devices/${device.id}/enrollment`, admin);
      return { deviceId: device.id, publicId: device.publicId, code: enrollment.enrollmentCode };
    },
    async assign() {
      token = await asTechnician();
      await call('connect', BACKEND, token);
      const waiting = await waitFor(async () => {
        const list = await rest('GET', '/support-requests?status=WAITING', token);
        return (Array.isArray(list) ? list : list.data ?? list.items ?? [])[0];
      }, 'a WAITING request');
      requestId = waiting.id;
      await rest('POST', `/support-requests/${requestId}/assign`, token);
      return { requestId };
    },
    async session() {
      await waitFor(
        async () => (await rest('GET', `/support-requests/${requestId}`, token)).status === 'ACCEPTED',
        'the user to accept',
        300,
      );
      sessionId = (await rest('POST', '/remote-sessions', token, { supportRequestId: requestId })).id;
      return { sessionId, join: await call('join', sessionId) };
    },
    async adopt() {
      token = await asTechnician();
      const { remoteSession } = await rest('GET', '/remote-sessions/current', token);
      sessionId = remoteSession.id;
      await call('connect', BACKEND, token);
      return { sessionId, status: remoteSession.status, join: await call('join', sessionId) };
    },
    async negotiate({ onlyRelay = false, bare = false }) {
      const configuration = bare
        ? { iceServers: [], iceTransportPolicy: 'all', ttlSeconds: null }
        : await rest('GET', `/remote-sessions/${sessionId}/ice-config`, token);
      const ack = await call('negotiate', { remoteSessionId: sessionId, configuration, onlyRelay });
      return { ack, ttlSeconds: configuration.ttlSeconds };
    },
    stats: () => call('stats'),
    activate: async () => (await rest('POST', `/remote-sessions/${sessionId}/activate`, token)).status,
    async close() {
      const { status } = await rest('POST', `/remote-sessions/${sessionId}/close`, token, {});
      await call('hangUp');
      return status;
    },
    command: ({ message }) => call('command', message),
    hangUp: () => call('hangUp'),
    setDevice: async ({ deviceId, isActive }) =>
      (await rest('PATCH', `/devices/${deviceId}`, await asAdmin(), { isActive })).isActive,
    async quit() {
      setTimeout(() => page.stop().then(() => process.exit(0)), 50);
      return true;
    },
  };

  http
    .createServer((req, res) => {
      let body = '';
      req.on('data', (chunk) => (body += chunk));
      req.on('end', async () => {
        const at = new Date().toISOString().slice(11, 23);
        let answer;
        try {
          const { do: action, ...args } = JSON.parse(body);
          if (!actions[action]) throw new Error('unknown action');
          answer = { at, result: await actions[action](args) };
          if (action !== 'newDevice') console.log(JSON.stringify({ at, action, result: answer.result }));
        } catch (error) {
          answer = { at, error: String(error.message).split('\n')[0] };
          console.log(JSON.stringify(answer));
        }
        res.writeHead(200, { 'content-type': 'application/json' });
        res.end(`${JSON.stringify(answer, null, 1)}\n`);
      });
    })
    .listen(CTL_PORT, '127.0.0.1', () =>
      console.log(JSON.stringify({ ev: 'listening', port: CTL_PORT, pid: process.pid, chrome: page.pid })),
    );
})();
