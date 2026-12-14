# Realtime harness

An isolated backend for testing how `remote_control_device` recovers its
`/devices` Socket.IO connection. It is built from **the backend's own code**:
`DevicesGateway` with its namespace middleware, `DeviceAuthController`,
`DeviceAuthService`, `DeviceJwtStrategy`, `DevicesService` and presence. The
TypeORM repositories are replaced by in-memory doubles with fault injection.

It uses no PostgreSQL, no Neon and no shared backend. The device and its secret
are fictitious, and it records only the issue number of each token, never the
token itself.

```text
127.0.0.1:3100  TCP relay — what the Dart client talks to; it can be cut
127.0.0.1:3101  Nest app (HTTP + Socket.IO)
127.0.0.1:3102  control API: POST /ctl, POST /log, POST /reset
```

## Run

It needs the sibling checkout `../remote_control_backend` with its
`node_modules` installed. Set `BACKEND_SRC` to use another location. When
that checkout is being served by `nest start --watch`, prefer an exported
copy, which nothing watches:

```bash
git -C ../remote_control_backend archive main src tsconfig.json | tar -x -C /tmp/be
BACKEND_SRC=/tmp/be/src TS_NODE_PROJECT=/tmp/be/tsconfig.json ...
```

Each `handshake` entry of `/log` carries `code`: the `data.code` the
backend's own `classifyHandshakeFailure` gives that failure.

```bash
BE=../remote_control_backend
NODE_PATH=$BE/node_modules TS_NODE_TRANSPILE_ONLY=1 TS_NODE_PROJECT=$BE/tsconfig.json \
  node $BE/node_modules/ts-node/dist/bin.js tool/realtime_harness/isolated_backend.ts
```

Then, in another shell:

```bash
REALTIME_HARNESS=1 flutter test test/integration/socket_reconnect_isolated_test.dart
```

Without `REALTIME_HARNESS=1` the integration test is skipped, so a plain
`flutter test` does not need the harness.

## Faults (`POST /ctl`, JSON body)

| Field | Effect |
|---|---|
| `rejectHandshakes: n` | the next *n* handshakes are refused by the auth step with an `UnauthorizedException`, so the gateway answers `DEVICE_AUTH_UNAUTHORIZED` |
| `dbFailHandshakes: n` | the next *n* handshakes hit a simulated PostgreSQL error inside the real `authorizePayload`, so the gateway answers `DEVICE_AUTH_UNAVAILABLE` |
| `dbDown: bool` | every repository call fails, so login answers `500` and the handshake answers `DEVICE_AUTH_UNAVAILABLE` (an expired token is still `DEVICE_AUTH_UNAUTHORIZED`: expiry is checked first) |
| `tokenTtlSeconds: s \| null` | expiry of the tokens issued from now on |
| `cutMs: ms` | drops every relayed connection and refuses new ones for *ms* |
| `setActive: bool` | `DevicesService.update(isActive)`, the real admin path; deactivating closes the sockets (`io server disconnect`) |
| `serverDisconnect: true` | `DevicePresenceService.disconnectDevice` on a device that stays active |

## Fault relay for physical tests

`fault_relay.js` sits between a tablet and a **real** backend, which it never
modifies:

```text
tablet --(dev tunnel)--> 127.0.0.1:3010 --> 127.0.0.1:3000 (the backend)
```

Everything passes through untouched until a fault is armed on
`127.0.0.1:3011` (`POST /ctl`). The faults reproduce byte for byte what the
backend itself sends:

| Field | Effect |
|---|---|
| `rejectHandshakes: n` | the next *n* `/devices` CONNECTs get the `DEVICE_AUTH_UNAUTHORIZED` frame and are not forwarded |
| `unavailableHandshakes: n` | the same with the `DEVICE_AUTH_UNAVAILABLE` frame |
| `legacyRejectHandshakes: n` | the same with the bare `{"message":"Unauthorized"}` of a backend older than the codes |
| `serverDisconnect: true` | every open `/devices` socket gets `41/devices,` (namespace DISCONNECT) and is closed |
| `loginReject: bool` | `POST /device-auth/login` gets the exact `401 DEVICE_CREDENTIAL_REJECTED` body without reaching the backend, so nothing in the database changes |
| `cutMs: ms` | drops every relayed connection and refuses new ones |
| `closeDevices: true` | closes every open `/devices` WebSocket gracefully; behind a dev tunnel the tablet notices in seconds instead of after the ping timeout |
| `blockDevicesMs: ms` | `closeDevices`, then every WebSocket upgrade is answered `503` for *ms* while HTTP keeps passing: socket down, REST up |
| `failCurrentMs: ms` | `GET /device/remote-sessions/current` is answered `503` for *ms* without reaching the backend; everything else passes |
| `holdCurrentMs: ms` | the next `GET /device/remote-sessions/current` is served by the backend at once and its answer held *ms* before it reaches the tablet, so it arrives after the reads made behind it (D1, Prompt 41). Keep it under the client's 15 s receive timeout |

Every `GET /device/remote-sessions/current` is logged as `current-in` and
`current-out` with a number (`current#n`) and the answer's id and status, so
the order in which the tablet received the answers can be read from `/log`.

Bodies are never logged, and tokens appear only as `tok#n`. It needs the `ws`
package, installed in a folder of its own (`npm install ws@8` in a scratch
directory): `NODE_PATH=<that folder>/node_modules node tool/realtime_harness/fault_relay.js`.
Do not load it from `remote_control_backend/node_modules` while that checkout is
served by `nest start --watch`; reading that tree has coincided with the watcher
restarting the shared backend.
The tablet needs a build whose `BACKEND_BASE_URL` points at the forwarded relay
port.

### Diagnostics (Prompt 48)

Every `POST /device/diagnostics` is logged as `ev: "diagnostics"` with the
readings it carried (the four contract fields, nothing secret; any other key is
listed by name in `extraKeys`), the status, and `applied` or `code` /
`retryAfterSeconds`. `failNextDiagnostics: n` answers the next *n* with
`failDiagnosticsStatus` (503 unless set) without reaching the backend.

`test/integration/diagnostics_isolated_test.dart` drives the production graph
through this relay against a real backend on a disposable PostgreSQL:

```bash
DIAGNOSTICS_HARNESS=1 DIAGNOSTICS_ADMIN_EMAIL=... DIAGNOSTICS_ADMIN_PASSWORD=... \
DIAGNOSTICS_RELAY=http://127.0.0.1:3010 DIAGNOSTICS_CTL=http://127.0.0.1:3011 \
DIAGNOSTICS_BACKEND=http://127.0.0.1:3200 DIAGNOSTICS_JWT_TTL_S=45 \
flutter test test/integration/diagnostics_isolated_test.dart
```

The backend must run with `DEVICE_JWT_EXPIRES_IN` equal to
`DIAGNOSTICS_JWT_TTL_S`. The test creates, enrolls and finally deactivates a
device of its own: run it only against a disposable backend.

## Heartbeat watchdog (Prompt 42)

`half_open_relay.js` is a plain TCP relay with no dependencies. While a
direction is blocked it **holds** everything entering it (data, FIN, RST), so
neither end sees an error or a close: the half-open connection that only the
Engine.IO heartbeat can notice. Lifting the block delivers what was held, in
order. It logs, without content, the Engine.IO handshake values, every PING
and PONG at the instant it is delivered, Socket.IO event names, close frames,
FIN/RST and HTTP method + path.

```text
POST 127.0.0.1:CTL_PORT/ctl
  {"block": "both" | "toServer" | "toClient", "ms": 15000}
  {"unblock": true}
  {"closeAll": true}
GET  127.0.0.1:CTL_PORT/state
Env: RELAY_PORT (3010), UPSTREAM_PORT (3200), CTL_PORT (3011)
```

`heartbeat_server.js` is a bare socket.io 4.8.1 server (`/devices` accepts
anyone) with a short heartbeat, 2 s / 5 s by default, for the integration test
that runs the real `socket_io_client` against a real heartbeat:

```bash
npm install socket.io@4.8.1     # in a scratch folder of its own
NODE_PATH=<scratch>/node_modules node tool/realtime_harness/heartbeat_server.js
RELAY_PORT=3121 UPSTREAM_PORT=3120 CTL_PORT=3122 node tool/realtime_harness/half_open_relay.js
HEARTBEAT_HARNESS=1 flutter test test/integration/heartbeat_watchdog_isolated_test.dart
```

Without `HEARTBEAT_HARNESS=1` the test is skipped.

## Network restore (Prompt 46)

`test/integration/network_restore_reconnect_isolated_test.dart` runs the real
`SocketIoDeviceRealtimeClient` with the production reconnection settings against
`heartbeat_server.js` (10 s / 10 s) through a TCP relay inside the test that
stands for the Wi-Fi: cutting it destroys every connection and refuses new ones
at once. It prints, per cut, how long the channel took to be connected again
after the network came back, with and without a network event.

```bash
HEARTBEAT_PORT=3130 PING_INTERVAL_MS=10000 PING_TIMEOUT_MS=10000 \
  NODE_PATH=<scratch>/node_modules node tool/realtime_harness/heartbeat_server.js
NETWORK_HARNESS=1 flutter test test/integration/network_restore_reconnect_isolated_test.dart
```

`fault_relay.js` gained `failNextCurrent: n`: the next *n* `GET
/device/remote-sessions/current` are answered 503 whenever they come, so "the
read the reconnection makes fails" can be armed before the reconnection.
