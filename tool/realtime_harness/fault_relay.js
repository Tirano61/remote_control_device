/*
 * Fault relay for physical tests of the /devices recovery (Prompts 35–36),
 * the authority recovery (Prompt 38), the idempotent close (Prompt 39) and the
 * ICE configuration (Prompt 49).
 *
 * Sits between a tablet and a real backend it never modifies:
 *
 *   tablet --(dev tunnel)--> 127.0.0.1:RELAY_PORT --> UPSTREAM (the backend)
 *
 * Everything passes through untouched unless a fault is armed on the control
 * port. The faults reproduce, byte for byte, what the backend itself would send:
 *
 *   rejectHandshakes n   the next n Socket.IO CONNECTs to /devices are answered
 *                        with the backend's DEVICE_AUTH_UNAUTHORIZED frame
 *                        (REALTIME.md, "Wire format") and not forwarded
 *   unavailableHandshakes n
 *                        the same, with the DEVICE_AUTH_UNAVAILABLE frame the
 *                        backend sends when its database fails
 *   legacyRejectHandshakes n
 *                        the same, with the bare `{"message":"Unauthorized"}`
 *                        of a backend older than the codes
 *   serverDisconnect     every open /devices socket receives `41/devices,`
 *                        (the namespace DISCONNECT that DevicePresenceService
 *                        .disconnectDevice produces) and is closed
 *   loginReject bool     POST /device-auth/login is answered with the exact
 *                        401 DEVICE_CREDENTIAL_REJECTED body, without reaching
 *                        the backend (nothing in the database changes)
 *   cutMs ms             drops every relayed connection and refuses new ones
 *   closeDevices         closes every open /devices WebSocket gracefully; behind
 *                        a dev tunnel the client notices at once, while a cut
 *                        only shows after the Engine.IO ping timeout
 *   blockDevicesMs ms    closes every open /devices WebSocket gracefully, as
 *                        closeDevices, and refuses every WebSocket upgrade for
 *                        ms. HTTP keeps passing: the socket is down, REST is up
 *                        (Prompt 38)
 *   failCurrentMs ms     GET /device/remote-sessions/current is answered 503
 *                        for ms without reaching the backend; everything else
 *                        passes (Prompt 38)
 *   failNextCurrent n    the next n GET /device/remote-sessions/current are
 *                        answered 503 without reaching the backend, whenever
 *                        they come: "the read the reconnection makes fails"
 *                        without having to guess when it will be made
 *                        (Prompt 46)
 *   loseCloseResponses n the next n POST /device/remote-sessions/:id/close are
 *                        forwarded to the backend, which closes the session,
 *                        and the answer is read here and then dropped: the
 *                        tablet's connection is destroyed instead. "The POST
 *                        arrived, the response was lost" (Prompt 39)
 *   holdCloseMs ms       the next device close is held ms before it is
 *                        forwarded, so the other side can close first while it
 *                        is in flight (Prompt 39)
 *   failNextDiagnostics n
 *                        the next n POST /device/diagnostics are answered with
 *                        failDiagnosticsStatus (503 unless set) without
 *                        reaching the backend: nothing is stored (Prompt 48)
 *   holdCurrentMs ms     the next GET /device/remote-sessions/current is
 *                        forwarded at once, and the backend's answer is held
 *                        here ms before it reaches the tablet: a read served
 *                        now that answers after the reads made behind it, as
 *                        the late answer of D1 did (Prompt 41). Keep it under
 *                        the client's 15 s receive timeout
 *   holdIceRequestMs ms  the next GET /device/remote-sessions/:id/ice-config is
 *                        held here ms before the backend sees it: whatever
 *                        happens meanwhile (a close, a deactivation) happened
 *                        before anything was issued (Prompt 49)
 *   holdIceMs ms         the next one is forwarded at once and the backend's
 *                        answer held ms: credentials issued before what happens
 *                        meanwhile, and delivered after it (Prompt 49)
 *   failNextIce n        the next n are answered with failIceStatus (503 unless
 *                        set) without reaching the backend (Prompt 49)
 *
 * Every GET /device/remote-sessions/current is numbered (`current#n`, in the
 * order it reached the relay) and its answer summarised like a device close,
 * with the moment it was sent back, so the order in which the tablet received
 * the answers can be read from the log (Prompt 41).
 *
 * Diagnostic requests made AS the tablet, with the last Device JWT this relay
 * saw on a /device/ request (Prompt 39). The token is kept in memory only and
 * never printed or returned; the answer is summarised like a device close:
 *
 *   deviceClose "<id>"   POST /device/remote-sessions/<id>/close
 *   deviceCurrent true   GET /device/remote-sessions/current
 *
 * Privacy: request and response bodies are never logged, with two exceptions:
 * the answer to a device close (and to the two diagnostics above) is
 * summarised as its id, status, endedBy and endedAt - operational fields of the
 * contract, nothing secret; and every POST /device/diagnostics is logged with
 * the readings it carried (app version, build, battery level, charging - the
 * four contract fields, which hold nothing secret), the names of any other
 * keys, and the answer's applied / code / retryAfterSeconds (Prompt 48). The
 * answer to an ice-config request is logged as how many STUN and TURN URLs it
 * has, over which transports, its policy and its validity - never a URL, a
 * username or a credential (Prompt 49). A Device JWT is only ever recorded as
 * `tok#n`, the order in which this relay first saw it; the mapping lives in
 * memory and dies with the process.
 *
 * Needs the `ws` package. Install it in a directory of its own
 * (`npm install ws@8` in a scratch folder) and point NODE_PATH there. Do not
 * load it from remote_control_backend/node_modules while that checkout is
 * served by `nest start --watch`: reading that tree has coincided with the
 * watcher restarting the shared backend (Prompts 35 and 37).
 *
 *   NODE_PATH=<scratch>/node_modules node tool/realtime_harness/fault_relay.js
 *
 * Env: RELAY_PORT (3010), CTL_PORT (3011), UPSTREAM (http://127.0.0.1:3000),
 * RELAY_HOST (127.0.0.1; the LAN address of this machine lets a tablet on the
 * same network use the relay with no tunnel. Only for an isolated backend).
 */
'use strict';

const http = require('http');
const crypto = require('crypto');
const { WebSocket, WebSocketServer } = require('ws');

const RELAY_PORT = Number(process.env.RELAY_PORT ?? 3010);
const RELAY_HOST = process.env.RELAY_HOST ?? '127.0.0.1';
const CTL_PORT = Number(process.env.CTL_PORT ?? 3011);
const UPSTREAM = new URL(process.env.UPSTREAM ?? 'http://127.0.0.1:3000');

const REJECTION_BODY = JSON.stringify({
  statusCode: 401,
  code: 'DEVICE_CREDENTIAL_REJECTED',
  message: 'Invalid device credentials',
  error: 'Unauthorized',
});

// The exact CONNECT_ERROR frames of remote_control_backend (Prompt 33).
const REFUSALS = {
  rejectHandshakes: '44/devices,{"message":"Unauthorized","data":{"code":"DEVICE_AUTH_UNAUTHORIZED"}}',
  unavailableHandshakes: '44/devices,{"message":"Service unavailable","data":{"code":"DEVICE_AUTH_UNAVAILABLE"}}',
  legacyRejectHandshakes: '44/devices,{"message":"Unauthorized"}',
};

const faults = {
  rejectHandshakes: 0,
  unavailableHandshakes: 0,
  legacyRejectHandshakes: 0,
  loginReject: false,
  cutUntil: 0,
  blockDevicesUntil: 0,
  failCurrentUntil: 0,
  failNextCurrent: 0,
  loseCloseResponses: 0,
  holdCloseMs: 0,
  holdCurrentMs: 0,
  failNextDiagnostics: 0,
  failDiagnosticsStatus: 503,
  holdIceRequestMs: 0,
  holdIceMs: 0,
  failNextIce: 0,
  failIceStatus: 503,
};
const DIAGNOSTICS_FIELDS = ['appVersion', 'appBuildNumber', 'batteryLevel', 'isCharging'];

/** The readings of a diagnostics body, and the names of anything else in it. */
const diagnosticsSent = (buffer) => {
  try {
    const json = JSON.parse(buffer.toString('utf8'));
    if (!json || typeof json !== 'object') return { body: typeof json };
    const sent = {};
    for (const k of DIAGNOSTICS_FIELDS) if (k in json) sent[k] = json[k];
    const extra = Object.keys(json).filter((k) => !DIAGNOSTICS_FIELDS.includes(k));
    return extra.length ? { ...sent, extraKeys: extra } : sent;
  } catch (_) {
    return { body: 'unparsed' };
  }
};

/** applied, or the code and wait of a refusal; nothing else. */
const diagnosticsAnswer = (buffer) => {
  try {
    const json = JSON.parse(buffer.toString('utf8'));
    if ('applied' in json) return { applied: json.applied };
    return { code: json.code ?? null, retryAfterSeconds: json.retryAfterSeconds ?? null };
  } catch (_) {
    return { answer: 'unparsed' };
  }
};

/** What an ice-config answer offers, or its code and wait; nothing else. */
const iceAnswer = (buffer) => {
  try {
    const json = JSON.parse(buffer.toString('utf8'));
    if (!Array.isArray(json.iceServers)) {
      return { code: json.code ?? null, retryAfterSeconds: json.retryAfterSeconds ?? null };
    }
    const urls = json.iceServers.flatMap((server) => server.urls);
    const turn = urls.filter((url) => /^turns?:/.test(url));
    return {
      stun: urls.length - turn.length,
      turn: turn.map((url) => (url.startsWith('turns:') ? 'tls' : /transport=tcp$/.test(url) ? 'tcp' : 'udp')),
      policy: json.iceTransportPolicy,
      ttlSeconds: json.ttlSeconds,
    };
  } catch (_) {
    return { answer: 'unparsed' };
  }
};
let currentCount = 0;
// The Authorization header of the last /device/ request, for the diagnostics.
// Never logged, never returned.
let lastDeviceAuthorization = null;
const events = [];
const t0 = Date.now();
const log = (e) => {
  const entry = { t: new Date().toISOString().slice(11, 23), ms: Date.now() - t0, ...e };
  events.push(entry);
  console.log(JSON.stringify(entry));
};

const tokens = new Map();
const label = (token) => {
  if (typeof token !== 'string' || token.length === 0) return 'none';
  const h = crypto.createHash('sha256').update(token).digest('hex');
  if (!tokens.has(h)) tokens.set(h, tokens.size + 1);
  return `tok#${tokens.get(h)}`;
};
const bearer = (headers) =>
  label(String(headers.authorization ?? '').replace(/^Bearer /, ''));

const cut = () => Date.now() < faults.cutUntil;

const CLOSE_PATH = /^\/device\/remote-sessions\/([^/?]+)\/close$/;
const ICE_PATH = /^\/device\/remote-sessions\/([^/?]+)\/ice-config$/;

/** id, status, endedBy, endedAt of a RemoteSession body; nothing else. */
const summarise = (buffer) => {
  try {
    const json = JSON.parse(buffer.toString('utf8'));
    const s = json && typeof json === 'object' && 'remoteSession' in json ? json.remoteSession : json;
    if (s === null) return { remoteSession: null };
    if (!s || typeof s !== 'object') return { body: typeof json };
    if (!('id' in s)) return { code: s.code ?? null, statusCode: s.statusCode ?? null };
    return { id: s.id, status: s.status, endedBy: s.endedBy, endedAt: s.endedAt };
  } catch (_) {
    return { body: 'unparsed' };
  }
};

/** A request to the backend as the tablet. Resolves to its summary. */
const asDevice = (method, path) =>
  new Promise((resolve) => {
    if (!lastDeviceAuthorization) return resolve({ error: 'no Device JWT seen yet' });
    const auth = lastDeviceAuthorization;
    const up = http.request(
      {
        hostname: UPSTREAM.hostname,
        port: UPSTREAM.port,
        path,
        method,
        headers: { authorization: auth, 'content-type': 'application/json', host: UPSTREAM.host },
      },
      (upRes) => {
        const chunks = [];
        upRes.on('data', (c) => chunks.push(c));
        upRes.on('end', () =>
          resolve({ http: upRes.statusCode, auth: label(auth.replace(/^Bearer /, '')), ...summarise(Buffer.concat(chunks)) }),
        );
      },
    );
    up.on('error', (e) => resolve({ error: e.code }));
    up.end();
  });
const liveSockets = new Set(); // raw TCP sockets of the relay server
const deviceSockets = new Set(); // { client, upstream } for /devices

// ------------------------------------------------------------------- HTTP

const server = http.createServer((req, res) => {
  if (cut()) {
    req.socket.destroy();
    return;
  }
  const isLogin = req.method === 'POST' && req.url.startsWith('/device-auth/login');
  const isCurrentSession =
    req.method === 'GET' && req.url.split('?')[0] === '/device/remote-sessions/current';

  const failThisCurrent =
    isCurrentSession && (Date.now() < faults.failCurrentUntil || faults.failNextCurrent > 0);
  if (failThisCurrent) {
    const counted = Date.now() >= faults.failCurrentUntil;
    if (counted) faults.failNextCurrent--;
    req.resume();
    req.on('end', () => {
      res.writeHead(503, { 'content-type': 'application/json; charset=utf-8' });
      res.end(JSON.stringify({ statusCode: 503, message: 'Service Unavailable' }));
      log({ ev: 'http', method: req.method, path: req.url, status: 503, note: `synthesised by relay (${counted ? 'failNextCurrent' : 'failCurrentMs'})` });
    });
    return;
  }

  if (isLogin && faults.loginReject) {
    req.resume(); // drain the credential, never read it
    req.on('end', () => {
      res.writeHead(401, { 'content-type': 'application/json; charset=utf-8' });
      res.end(REJECTION_BODY);
      log({ ev: 'http', method: req.method, path: req.url, status: 401, note: 'synthesised DEVICE_CREDENTIAL_REJECTED' });
    });
    return;
  }

  if (req.url.startsWith('/device/') && req.headers.authorization) {
    lastDeviceAuthorization = String(req.headers.authorization);
  }
  const closeMatch = req.method === 'POST' ? CLOSE_PATH.exec(req.url) : null;
  const headers = { ...req.headers, host: UPSTREAM.host };

  if (req.method === 'POST' && req.url.split('?')[0] === '/device/diagnostics') {
    const chunks = [];
    req.on('data', (c) => chunks.push(c));
    req.on('end', () => {
      const body = Buffer.concat(chunks);
      const entry = { ev: 'diagnostics', auth: bearer(req.headers), sent: diagnosticsSent(body) };
      if (faults.failNextDiagnostics > 0) {
        faults.failNextDiagnostics--;
        const status = faults.failDiagnosticsStatus;
        res.writeHead(status, { 'content-type': 'application/json; charset=utf-8' });
        res.end(JSON.stringify({ statusCode: status, message: 'synthesised' }));
        log({ ...entry, status, note: 'synthesised by relay (failNextDiagnostics)' });
        return;
      }
      const up = http.request(
        { hostname: UPSTREAM.hostname, port: UPSTREAM.port, path: req.url, method: req.method, headers },
        (upRes) => {
          const answer = [];
          upRes.on('data', (c) => answer.push(c));
          upRes.on('end', () => {
            const buffer = Buffer.concat(answer);
            res.writeHead(upRes.statusCode, upRes.headers);
            res.end(buffer);
            log({ ...entry, status: upRes.statusCode, ...diagnosticsAnswer(buffer) });
          });
        },
      );
      up.on('error', (e) => {
        res.writeHead(502);
        res.end();
        log({ ...entry, status: 502, error: e.code });
      });
      up.end(body);
    });
    return;
  }

  if (req.method === 'GET' && ICE_PATH.test(req.url)) {
    const entry = { ev: 'ice', session: ICE_PATH.exec(req.url)[1], auth: bearer(req.headers) };
    if (faults.failNextIce > 0) {
      faults.failNextIce--;
      const status = faults.failIceStatus;
      res.writeHead(status, { 'content-type': 'application/json; charset=utf-8' });
      res.end(JSON.stringify({ statusCode: status, message: 'synthesised' }));
      log({ ...entry, status, note: 'synthesised by relay (failNextIce)' });
      return;
    }
    const holdRequest = faults.holdIceRequestMs;
    const holdAnswer = faults.holdIceMs;
    faults.holdIceRequestMs = 0;
    faults.holdIceMs = 0;
    if (holdRequest > 0 || holdAnswer > 0) log({ ...entry, ev: 'ice-held', holdRequest, holdAnswer });
    setTimeout(() => {
      const up = http.request(
        { hostname: UPSTREAM.hostname, port: UPSTREAM.port, path: req.url, method: req.method, headers },
        (upRes) => {
          const body = [];
          upRes.on('data', (c) => body.push(c));
          upRes.on('end', () => {
            const buffer = Buffer.concat(body);
            const answered = { status: upRes.statusCode, ...iceAnswer(buffer) };
            setTimeout(() => {
              if (res.destroyed || req.socket.destroyed) {
                log({ ...entry, ...answered, note: 'client connection already gone' });
                return;
              }
              res.writeHead(upRes.statusCode, upRes.headers);
              res.end(buffer);
              log({ ...entry, ...answered });
            }, holdAnswer);
          });
        },
      );
      up.on('error', (e) => {
        res.writeHead(502);
        res.end();
        log({ ...entry, status: 502, error: e.code });
      });
      up.end();
    }, holdRequest);
    return;
  }

  if (isCurrentSession) {
    const n = ++currentCount;
    const hold = faults.holdCurrentMs;
    faults.holdCurrentMs = 0;
    const auth = bearer(req.headers);
    log({ ev: 'current-in', n: `current#${n}`, auth, ...(hold > 0 ? { holdMs: hold } : {}) });
    const up = http.request(
      { hostname: UPSTREAM.hostname, port: UPSTREAM.port, path: req.url, method: req.method, headers },
      (upRes) => {
        const body = [];
        upRes.on('data', (c) => body.push(c));
        upRes.on('end', () => {
          const buffer = Buffer.concat(body);
          const answer = summarise(buffer);
          if (hold > 0) log({ ev: 'current-held', n: `current#${n}`, status: upRes.statusCode, answer, ms: hold });
          setTimeout(() => {
            if (res.destroyed || req.socket.destroyed) {
              log({ ev: 'current-out', n: `current#${n}`, note: 'tablet connection already gone' });
              return;
            }
            res.writeHead(upRes.statusCode, upRes.headers);
            res.end(buffer);
            log({ ev: 'current-out', n: `current#${n}`, status: upRes.statusCode, answer, auth });
          }, hold);
        });
      },
    );
    up.on('error', (e) => {
      res.writeHead(502);
      res.end();
      log({ ev: 'current-out', n: `current#${n}`, status: 502, error: e.code });
    });
    req.pipe(up);
    return;
  }

  if (closeMatch) {
    const hold = faults.holdCloseMs;
    faults.holdCloseMs = 0;
    const lose = faults.loseCloseResponses > 0;
    if (lose) faults.loseCloseResponses--;
    const chunks = [];
    req.on('data', (c) => chunks.push(c));
    req.on('end', () => {
      if (hold > 0) log({ ev: 'close-held', path: req.url, ms: hold, auth: bearer(req.headers) });
      setTimeout(() => {
        const up = http.request(
          { hostname: UPSTREAM.hostname, port: UPSTREAM.port, path: req.url, method: req.method, headers },
          (upRes) => {
            const body = [];
            upRes.on('data', (c) => body.push(c));
            upRes.on('end', () => {
              const buffer = Buffer.concat(body);
              const entry = {
                ev: 'device-close',
                path: req.url,
                status: upRes.statusCode,
                auth: bearer(req.headers),
                answer: summarise(buffer),
              };
              if (lose) {
                req.socket.destroy();
                log({ ...entry, note: 'answer dropped by relay (loseCloseResponses)' });
                return;
              }
              res.writeHead(upRes.statusCode, upRes.headers);
              res.end(buffer);
              log(entry);
            });
          },
        );
        up.on('error', (e) => {
          res.writeHead(502);
          res.end();
          log({ ev: 'device-close', path: req.url, status: 502, error: e.code });
        });
        up.end(Buffer.concat(chunks));
      }, hold);
    });
    return;
  }

  const up = http.request(
    { hostname: UPSTREAM.hostname, port: UPSTREAM.port, path: req.url, method: req.method, headers },
    (upRes) => {
      if (isLogin && upRes.statusCode === 200) {
        // Only to label the issued token; the body is forwarded unchanged.
        const chunks = [];
        upRes.on('data', (c) => chunks.push(c));
        upRes.on('end', () => {
          const body = Buffer.concat(chunks);
          let issued = 'unparsed';
          try {
            issued = label(JSON.parse(body.toString('utf8')).token);
          } catch (_) {
            /* forwarded as is */
          }
          res.writeHead(upRes.statusCode, upRes.headers);
          res.end(body);
          log({ ev: 'http', method: req.method, path: req.url, status: 200, issued });
        });
        return;
      }
      res.writeHead(upRes.statusCode, upRes.headers);
      upRes.pipe(res);
      log({ ev: 'http', method: req.method, path: req.url.split('?')[0], status: upRes.statusCode, auth: bearer(req.headers) });
    },
  );
  up.on('error', (e) => {
    res.writeHead(502);
    res.end();
    log({ ev: 'http', method: req.method, path: req.url, status: 502, error: e.code });
  });
  req.pipe(up);
});

server.on('connection', (s) => {
  liveSockets.add(s);
  s.on('close', () => liveSockets.delete(s));
});

// -------------------------------------------------------------- WebSocket

const wss = new WebSocketServer({ noServer: true });

server.on('upgrade', (req, socket, head) => {
  if (cut()) {
    socket.destroy();
    return;
  }
  if (Date.now() < faults.blockDevicesUntil) {
    // An HTTP answer rather than a reset, so the tunnel passes it on at once.
    socket.end('HTTP/1.1 503 Service Unavailable\r\nConnection: close\r\nContent-Length: 0\r\n\r\n');
    log({ ev: 'upgrade-refused', note: 'blockDevicesMs' });
    return;
  }
  wss.handleUpgrade(req, socket, head, (client) => relayWebSocket(req, client));
});

function relayWebSocket(req, client) {
  const target = `ws://${UPSTREAM.host}${req.url}`;
  const upstream = new WebSocket(target);
  const pair = { client, upstream, nsp: null, token: null };
  const pending = [];

  const closeBoth = () => {
    deviceSockets.delete(pair);
    if (client.readyState <= 1) client.close();
    if (upstream.readyState <= 1) upstream.close();
  };

  upstream.on('open', () => {
    for (const m of pending) upstream.send(m.data, { binary: m.isBinary });
    pending.length = 0;
  });
  upstream.on('message', (data, isBinary) => {
    const text = isBinary ? null : data.toString('utf8');
    if (text && pair.nsp === '/devices' && text.startsWith('40/devices,')) {
      deviceSockets.add(pair);
      log({ ev: 'handshake', token: pair.token, result: 'accepted by backend' });
    } else if (text && text.startsWith('44/devices,')) {
      log({ ev: 'handshake', token: pair.token, result: 'refused by backend' });
    } else if (text && text.startsWith('41/devices')) {
      log({ ev: 'server-disconnect', token: pair.token, by: 'backend' });
    }
    if (client.readyState === 1) client.send(data, { binary: isBinary });
  });
  upstream.on('close', closeBoth);
  upstream.on('error', closeBoth);

  client.on('message', (data, isBinary) => {
    const text = isBinary ? null : data.toString('utf8');
    if (text && text.startsWith('40/devices,')) {
      pair.nsp = '/devices';
      let token = null;
      try {
        token = JSON.parse(text.slice('40/devices,'.length)).token;
      } catch (_) {
        /* no auth object */
      }
      pair.token = label(token);
      const fault = Object.keys(REFUSALS).find((k) => faults[k] > 0);
      if (fault) {
        faults[fault]--;
        client.send(REFUSALS[fault]);
        log({ ev: 'handshake', token: pair.token, result: `refused by relay (${fault})`, left: faults[fault] });
        return; // never reaches the backend
      }
    }
    if (upstream.readyState === 1) upstream.send(data, { binary: isBinary });
    else pending.push({ data, isBinary });
  });
  client.on('close', () => {
    if (pair.nsp) log({ ev: 'socket-closed', token: pair.token });
    closeBoth();
  });
  client.on('error', closeBoth);
}

server.listen(RELAY_PORT, RELAY_HOST, () =>
  log({ ev: 'listening', relay: RELAY_PORT, ctl: CTL_PORT, upstream: UPSTREAM.origin }),
);

// ---------------------------------------------------------------- control

http
  .createServer((req, res) => {
    let body = '';
    req.on('data', (c) => (body += c));
    req.on('end', () => {
      const reply = (code, obj) => {
        res.writeHead(code, { 'content-type': 'application/json' });
        res.end(JSON.stringify(obj));
      };
      try {
        const cmd = body ? JSON.parse(body) : {};
        if (req.url === '/log') return reply(200, { events, faults, openDeviceSockets: deviceSockets.size });
        if (req.url !== '/ctl') return reply(404, {});
        for (const k of Object.keys(REFUSALS)) if (typeof cmd[k] === 'number') faults[k] = cmd[k];
        if (typeof cmd.loginReject === 'boolean') faults.loginReject = cmd.loginReject;
        if (typeof cmd.cutMs === 'number') {
          faults.cutUntil = Date.now() + cmd.cutMs;
          for (const s of liveSockets) s.destroy();
          for (const p of deviceSockets) p.client.terminate();
        }
        if (typeof cmd.failCurrentMs === 'number') {
          faults.failCurrentUntil = Date.now() + cmd.failCurrentMs;
        }
        if (typeof cmd.loseCloseResponses === 'number') faults.loseCloseResponses = cmd.loseCloseResponses;
        if (typeof cmd.holdCloseMs === 'number') faults.holdCloseMs = cmd.holdCloseMs;
        if (typeof cmd.holdCurrentMs === 'number') faults.holdCurrentMs = cmd.holdCurrentMs;
        if (typeof cmd.failNextCurrent === 'number') faults.failNextCurrent = cmd.failNextCurrent;
        if (typeof cmd.failNextDiagnostics === 'number') faults.failNextDiagnostics = cmd.failNextDiagnostics;
        if (typeof cmd.failDiagnosticsStatus === 'number') faults.failDiagnosticsStatus = cmd.failDiagnosticsStatus;
        for (const k of ['holdIceRequestMs', 'holdIceMs', 'failNextIce', 'failIceStatus']) {
          if (typeof cmd[k] === 'number') faults[k] = cmd[k];
        }
        if (typeof cmd.deviceClose === 'string' || cmd.deviceCurrent === true) {
          const isClose = typeof cmd.deviceClose === 'string';
          if (isClose && !/^[0-9a-f-]{36}$/i.test(cmd.deviceClose)) return reply(400, { error: 'not a UUID' });
          const path = isClose
            ? `/device/remote-sessions/${cmd.deviceClose}/close`
            : '/device/remote-sessions/current';
          asDevice(isClose ? 'POST' : 'GET', path).then((answer) => {
            log({ ev: 'diagnostic', method: isClose ? 'POST' : 'GET', path, ...answer });
            reply(200, answer);
          });
          return;
        }
        if (typeof cmd.blockDevicesMs === 'number') {
          faults.blockDevicesUntil = Date.now() + cmd.blockDevicesMs;
          cmd.closeDevices = true;
        }
        if (cmd.closeDevices) {
          // A graceful WebSocket close, which the dev tunnel forwards: the
          // tablet sees a lost transport at once, instead of after the ~45 s
          // ping timeout that a TCP cut behind the tunnel costs.
          let n = 0;
          for (const p of [...deviceSockets]) {
            if (p.client.readyState === 1) {
              p.client.close(1001);
              n++;
            }
          }
          cmd.closed = n;
        }
        if (cmd.serverDisconnect) {
          let n = 0;
          for (const p of [...deviceSockets]) {
            if (p.client.readyState === 1) {
              p.client.send('41/devices,');
              n++;
              log({ ev: 'server-disconnect', token: p.token, by: 'relay' });
            }
            setTimeout(() => {
              if (p.client.readyState <= 1) p.client.close();
              if (p.upstream.readyState <= 1) p.upstream.close();
            }, 100);
          }
          cmd.disconnected = n;
        }
        log({ ev: 'ctl', ...cmd });
        reply(200, { ok: true, faults });
      } catch (e) {
        reply(500, { error: String(e && e.message) });
      }
    });
  })
  .listen(CTL_PORT, '127.0.0.1');
