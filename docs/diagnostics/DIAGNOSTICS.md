# Device diagnostics (Prompt 48)

What the tablet publishes about itself with `POST /device/diagnostics`, where
each value comes from, when it is published, and what it never does.

Contract: [`docs/backend/ENDPOINTS.md`](../backend/ENDPOINTS.md) — *Device
diagnostics* and *POST /device/diagnostics* (backend Prompt 41, copied from
`remote_control_backend` 08c3824).

## In one paragraph

While the device session is `READY`, the tablet publishes its installed app
version and build, its battery level and whether Android says it is charging:
once after every login, and again only when something relevant changes (the
charging state, or the level moving 5 points). Every publication waits a 5 s
settle delay and at least 60 s since the previous one, carries only the latest
values, and never shares the wire with another. It goes through the same Device
JWT authentication as every other device call. It is informative only: it
authorises nothing, and nothing in the remote-control path waits for it or
knows it exists.

## What is published

```json
{ "appVersion": "1.4.8", "appBuildNumber": "48", "batteryLevel": 100, "isCharging": true }
```

Only those four keys, and only the ones with a value. Never a `deviceId`,
`publicId`, credential, token or client time: the device is the one of the
Device JWT and `reportedAt` is the backend's clock. An unknown value is left
out — the contract keeps the stored one — and is never replaced by `0`,
`false` or an empty string.

| Field | Source | Unknown when |
|---|---|---|
| `appVersion` | `versionName` of the **installed** APK, through `package_info_plus` (`PackageInfoAppBuildSource`) | the plugin fails, or the value breaks the contract (64 chars, one printable line, no leading/trailing space) |
| `appBuildNumber` | `versionCode` of the installed APK, as the decimal string `package_info_plus` gives | the plugin fails, or not `[0-9A-Za-z._+-]{1,32}` |
| `batteryLevel` | `ACTION_BATTERY_CHANGED`: `EXTRA_LEVEL * 100 ~/ EXTRA_SCALE`, Android Settings' formula | no battery (`EXTRA_PRESENT` false), `-1`, a scale ≤ 0, a level outside `0..scale` |
| `isCharging` | `EXTRA_STATUS` of the same broadcast, see below | `BATTERY_STATUS_UNKNOWN`, an undocumented value, no battery |

`pubspec.yaml`'s `version: 1.0.0+1` is never read at run time and nothing is
hard-coded: `flutter build --build-name=1.4.8 --build-number=48` produced an
APK the T10A reported as `1.4.8` / `48`. The installed version cannot change
under a running process (an update restarts it), so the first answer is kept;
a failure is not, and the next publication asks again.

The values are validated with the backend's own rules before sending
(`DeviceDiagnostics.fromReadings`): `appVersion` with the backend's exact
pattern (`\p{C}`, line separators and outer whitespace refused) and a length
counted in UTF-16 units, never fewer than the characters the backend counts.
One odd value is dropped instead of costing the whole publication a `400`.

### What `isCharging` means

`true` only when Android reports `BATTERY_STATUS_CHARGING`.

| Android `EXTRA_STATUS` | `isCharging` |
|---|---|
| `CHARGING` (2) | `true` |
| `DISCHARGING` (3) | `false` |
| `NOT_CHARGING` (4) — power connected, battery not taking charge (hot, charge limit, weak charger; some devices also report it unplugged) | `false` |
| `FULL` (5) — power connected, charge complete | `false` |
| `UNKNOWN` (1), anything else, no battery | not sent |

**A tablet on its charger with a full battery publishes `isCharging: false`**
when Android reports `FULL`. Whether a device reports `FULL` or keeps reporting
`CHARGING` at 100 % is the device's choice: the T10A on USB at 100 % reports
`CHARGING` (`dumpsys battery`: `status: 2`), so it publishes `true`. The field
says what Android says, not whether a cable is plugged in; the plug type is not
part of the contract.

## Architecture

```text
lib/features/diagnostics/
  domain/
    entities/      BatteryReading + BatteryChargeStatus, AppBuildInfo,
                   DeviceDiagnostics (contract validation),
                   DiagnosticsPublication (outcomes)
    services/      BatteryMonitor, AppBuildSource                 (ports)
    repositories/  DeviceDiagnosticsRepository                    (port)
    usecases/      PublishDeviceDiagnostics   gather + publish
    diagnostics_reporter.dart  DiagnosticsReporter: when to publish
  data/
    platform/      EventChannelBatteryMonitor, PackageInfoAppBuildSource
    datasources/   DeviceDiagnosticsRemoteDataSource (POST, 429 code)
    models/        request (four keys), receipt (applied)
    network/       diagnostics_rate_limit.dart
    repositories/  DeviceDiagnosticsRepositoryImpl
lib/app/diagnostics_coordinator.dart   session / socket / logins -> reporter
lib/core/session/device_login_events.dart
android/.../BatteryStatusChannel.kt, BatterySnapshot.kt
```

- **Android data source.** `BatteryStatusChannel` (EventChannel
  `remote_control_device/battery`) registers a receiver for
  `ACTION_BATTERY_CHANGED` when Dart listens and unregisters it when Dart
  stops. The broadcast is sticky and protected: registering returns the
  current state at once, needs no permission, and only the system can send
  it (`RECEIVER_NOT_EXPORTED` from API 33). `BatterySnapshotDeduplicator`
  forwards a snapshot only when presence, level, scale or status changed, so
  the frequent temperature/voltage broadcasts never reach Dart. No polling,
  no timer, no foreground service, no new permission.
- **Use case.** `PublishDeviceDiagnostics` reads the version at publication
  time, builds the payload with the battery reading it is handed, and sends
  everything known. A complete publication is harmless to repeat and lets a
  lost or superseded one be made good by the next.
- **Repository.** `DeviceDiagnosticsRepositoryImpl` posts through the shared
  `ApiClient` and the shared `AuthenticatedDeviceRequest` — no second HTTP
  client, no second authentication.
- **Reporter.** `DiagnosticsReporter` decides when, keeps one timer and at
  most one publication on the wire, and tracks generations.
- **Coordinator.** `DiagnosticsCoordinator` maps the session (`READY` or not),
  the `/devices` socket (stepping up to connected) and the login events onto
  the reporter. It only listens; it is separate from the remote-control
  coordinators and none of them knows it exists.

## When it publishes

```text
session READY             start(): a new generation, one publication owed
a Device JWT installed    onLogin(): owed again (contract: after every login)
battery reading           owed if the charging state changed, or the level is
                          5+ points from the last published level
socket connected again    onBackendReachable(): what is still owed is tried
                          now, with a fresh backoff
session not READY         stop(): nothing more for this generation
```

Every reason waits for the same three things, and only one timer exists:

| Rule | Value | Why |
|---|---|---|
| settle delay | 5 s | groups a burst (a charger moves status and level within a second) into one publication with the latest values, and lets the socket handshake and the authority's REST reads go first |
| minimum interval | 60 s between two attempts of the process, whatever prompted them | ≤ 1/min, against the backend's 10 at once and one every 6 s |
| level step | 5 points from the last **published** level | a discharge from 100 % to 0 % is about 20 publications; a level wobbling by one point publishes nothing |

A reading that reverts before its publication leaves (charging → not charging
→ charging inside the window) publishes nothing: relevance is checked again
when the timer fires. A reading that changes while a publication is on the
wire is published once more afterwards. There is no queue: only the latest
reading is ever sent.

What never publishes: a timer of its own, a Socket.IO heartbeat, a video
frame, a remote-control command, a signaling message, a support request or a
remote session event. A device whose battery does not change and whose
session does not move publishes once per login and nothing else.

## Answers, retries and backoff

| Answer | Reporter |
|---|---|
| `200`, `applied: true` | done; published again only for a new reason |
| `200`, `applied: false` (superseded) | done, not repeated (contract) |
| `429 DEVICE_DIAGNOSTICS_RATE_LIMITED` | waits `retryAfterSeconds` (1 s – 10 min; 60 s if the field is unusable), then sends the latest reading; a relevant change meanwhile does not bring it forward |
| network error, timeout, `5xx`, `408`, a `429` **without** the code (an intermediary), an unreadable body, a redirect, a renewal that could not reach the backend | retried after 1, 2, 5, 10 and 20 min (always ≥ 60 s since the last attempt); then nothing until a reason: the socket back, a login, a new session |
| `401` after the one renewal, or not sent (no Device JWT, authorisation withdrawn) | nothing until the next login or session: no login loop |
| renewal answered `401 DEVICE_CREDENTIAL_REJECTED` | reported once through `DeviceCredentialRevocation`; the session withdraws and stops the reporter |
| `400` | that reading is not repeated; the next change is published |
| `404` (a backend without the endpoint), `409`, other `4xx` | nothing more in this generation |

While retrying, waiting out a `429` or stopped, new battery readings are
recorded and go with the next attempt; they never shorten a wait.

## Authentication and renewal

The repository runs through `AuthenticatedDeviceRequest`, shared with the
support and remote-session repositories:

```text
POST /device/diagnostics ──401──> POST /device-auth/login (shared, one at a time)
                                    ├── 200 ──> the same body once more, new JWT
                                    ├── 401 DEVICE_CREDENTIAL_REJECTED ──> report
                                    └── anything else ──> transient, retried
```

On the T10A with a 45 s Device JWT: `diagnostics 401 → login 200 →
diagnostics 200` with the same body, 0.4–1.1 s end to end through the tunnel.

One rule is the repository's own: **a publication is only sent under the
authorisation it started under.** It reads the token store's `epoch` before the
first send and checks it, and that a JWT exists, before every send — the repeat
after a renewal included. If authorisation was withdrawn meanwhile (a refusal,
a new attempt, a new enrollment), nothing is sent: a publication is never made
with an older generation's credential or a newer generation's token, and
diagnostics never start a login on a device that is not authorised.

`DeviceLoginEvents` reports every login whose token was installed — at startup
and every renewal, by the socket or by any REST call — so diagnostics publish
after each one, as their contract asks. A login overtaken by a withdrawal
installs nothing and reports nothing. The event carries nothing.

## Revocation and re-enrollment

A deactivation or a re-enrollment of the device is discovered as always: the
backend closes the socket, the renewal login is answered
`DEVICE_CREDENTIAL_REJECTED`, the session withdraws (`CredentialRefused`). The
coordinator stops the reporter, which cancels its timer and unregisters the
battery receiver; a publication still on the wire is ignored when it lands. A
publication that leaves before the tablet knows gets `401`, its renewal gets
the rejection, and that is reported once like any other route's. The backend
keeps the stored diagnostics after a revocation.

A new enrollment ends in a new `READY`: a new generation, which publishes again
with the new credential. Nothing of the old one carries over.

## Reconnection

Diagnostics follow the `/devices` socket, not Android's network callback:

```text
Wi-Fi back ──> NetworkAvailabilityChannel (Prompt 46) ──> socket attempt at once
          ──> handshake accepted ──> authority REST reads (/current)
          ──> onBackendReachable() ──> 5 s settle ──> publication
```

The socket being accepted proves the backend is reachable and the JWT valid;
by then the authority's reads are already leaving, and the settle delay keeps
the publication behind them. Repeated network or socket events change nothing:
there is one timer, and nothing is owed twice. Diagnostics never delay the
socket, the authority's REST reads or the WebRTC recovery.

On the T10A (Wi-Fi off 105 s with a change pending): the socket was accepted
5.1 s after the Wi-Fi came back, the authority reads followed, and one
publication left 20.6 s later. The wait was the 60 s minimum interval counted
from the last attempt made during the cut (an attempt that never reached the
backend still counts); without the socket trigger it would have waited for the
next backoff step, 60 s later.

## Lifecycle

| Moment | What happens |
|---|---|
| app start | nothing until the session is `READY`; the stored credential is not authority enough |
| `READY` (login + check-status) | battery receiver registered; one publication after 5 s |
| renewal login | one publication |
| foreground / background | no difference while the process runs: the receiver and the timer live in the process |
| leaving `READY` (refusal, unavailable, re-enrollment) | reporter stopped, receiver unregistered, nothing owed |
| process frozen, in Doze, or killed | nothing runs and nothing is promised; the backend keeps the last accepted diagnostics, and `reportedAt` says how old they are |
| restart | a new process, a new login, a new publication: nothing is persisted on the tablet |
| app update | a new process: the new version is published at the next `READY` |

No foreground service, `WorkManager` job, alarm or periodic task exists for
diagnostics, deliberately. They would keep a process or a wake-up alive for
secondary information; the backend already keeps the last values with their
age, and a tablet that needs assistance is running the app. Android's cached-app
freezer and Doze stop the receiver and the timer with the rest of the process;
on resume, the sticky broadcast hands the current state at once.

## Concurrency

- **Generations.** `start`, `stop` and `close` move the reporter's generation;
  an answer that comes back under an older one changes nothing (no backoff, no
  stop, no baseline), and if the current generation owes a publication it is
  scheduled then.
- **One on the wire.** Process-wide, across generations: a new generation's
  first publication waits for an old one still in flight.
- **Epoch.** The repository refuses to send under a withdrawn authorisation
  (above).
- **Closed is closed.** After `close()` a late answer, a late battery event or
  a late call does nothing.

## Security

- Informative only: a publication authorises nothing, and an `ONLINE` device
  with recent diagnostics is not thereby enabled for remote control.
- No permission was added (no location, camera, microphone, storage or
  accessibility); `ACTION_BATTERY_CHANGED` needs none.
- MediaProjection consent, the AccessibilityService, the capture, the video
  gate, the heartbeat watchdog, the control gate, the REST authority, revocation
  and session close are untouched. Diagnostics run without any of them.
- Logs: the reporter logs readings, outcomes and delays through
  `dart:developer`, in debug builds only. The HTTP interceptor logs method,
  path and status only. No Device JWT, secret, enrollment code or device id is
  ever logged; tests assert it.

## Offline

Nothing is stored on disk. A reading that cannot be published stays in memory
as the latest reading; there is no queue and no history. While offline the
reporter retries on its backoff (failing locally, without traffic), then waits;
the socket coming back starts it again.

## Tests

| Kind | File | What |
|---|---|---|
| unit | `test/features/diagnostics/domain/device_diagnostics_test.dart` | contract validation, unknown values, `isCharging` per status, use case (12) |
| unit | `test/features/diagnostics/domain/diagnostics_reporter_test.dart` | settle, grouping, step, frequency, 429, backoff, exhaustion, reconnection, login, 401, 400, 404, superseded, concurrency, generations, restart, listeners, logs (41) |
| unit (HTTP) | `test/features/diagnostics/data/diagnostics_http_contract_test.dart` | path, method, header, body keys, no identifiers, every status, timeouts, renewal, rejection, epoch (19) |
| unit (platform) | `test/features/diagnostics/data/diagnostics_platform_test.dart` | battery events (0, 100, unknown, statuses, no battery), receiver only while listened, package info (10) |
| unit | `test/features/device/data/device_login_events_test.dart` | a login is reported only when its token was installed (4) |
| app (all real blocs) | `test/app/diagnostics_reporting_test.dart` | first publication after the authority reads, no MediaProjection/accessibility, Wi-Fi cut, renewal, revocation, re-enrollment, active assistance with heartbeats, commands and a peer recovery, session end, logs (9) |
| JVM | `android/app/src/test/.../BatterySnapshotTest.kt` | status names, deduplication (7) |
| integration (real HTTP) | `test/integration/diagnostics_isolated_test.dart` | A–I against the real backend and PostgreSQL; skipped unless `DIAGNOSTICS_HARNESS` is set (7) |

## Validation (2026-12-14)

### Isolated backend, real HTTP, host (`diagnostics_isolated_test.dart`)

`remote_control_backend` 08c3824 (Prompt 41) from `git archive`, own
`npm ci` + `nest build`, bound to `127.0.0.1:3200`, `DEVICE_JWT_EXPIRES_IN=45s`,
on a disposable PostgreSQL (`embedded-postgres` 17, port 55448), behind
`tool/realtime_harness/fault_relay.js` on 3010. The client is the production
graph with the policy's numbers shrunk (settle 0.5 s, interval 2 s, backoff
2 s / 3 s). **Battery readings are simulated values and the version is fixed
(`1.4.8-host` / `48`)**: the host has neither.

| | Result |
|---|---|
| A | first publication 0.5 s after the socket; `200 applied` |
| B–D | stored exactly as sent |
| E | 78 → 81 not published; 83 published |
| F | 6 s relay cut: the attempt fails (`NetworkFailure`); one publication 1.5 s after the new socket |
| G | the backend's own `429` (`DEVICE_DIAGNOSTICS_RATE_LIMITED`, `retryAfterSeconds: 5`); the next attempt 5.0 s later, `200` with the latest reading |
| H | after 50 s idle: `401`, login `200`, the same body `200` (16 ms) |
| I | deactivation: handshake refused, login `401 DEVICE_CREDENTIAL_REJECTED`, `CredentialRefused`, receiver unregistered, nothing published in 5 s; stored values kept |
| J | `diagnostics*` columns and `CHK_devices_diagnostics_battery_level` in PostgreSQL; values survive a backend restart and the deactivation |
| K | `isOnline`, `lastConnectedAt`, `lastDisconnectedAt`, `updatedAt` and the declared `appVersion` unchanged by a publication |
| L | not exercised over the network (no remote session on the host); covered by `test/app/diagnostics_reporting_test.dart` |

### Physical tablet (T10A `LSTT10M2026081504`, Android 16)

A test build with its own `applicationId` (today: `--flavor lab`)
(`com.example.remote_control_device.p48test`, `--build-name=1.4.8
--build-number=48`), enrolled as a new device of the isolated backend through
the VS Code dev tunnel (port 3010, Public) → relay → backend. The usual app was
not touched; the test app was uninstalled afterwards. No accessibility, no
MediaProjection, no consent, no mobile-mcp, no `UiAutomation`, no
`am force-stop`. The enrollment form was filled with `adb shell input`.

**Real:** the installed version and build, the first battery reading, the
restored reading after `dumpsys battery reset`, the Wi-Fi cut
(`svc wifi disable/enable`), the JWT expiry, the deactivation.
**Simulated by Android's battery service** (`dumpsys battery set`, real
`ACTION_BATTERY_CHANGED` broadcasts with chosen values): the later level and
status changes. Nothing was simulated in the app.

| | On the T10A |
|---|---|
| A | READY 12:17:19.7 → socket 20.9 → authority reads 21.3 / 21.5 → diagnostics **25.0** (`200 applied`) |
| B | `appVersion "1.4.8"`, `appBuildNumber "48"` — the installed APK's, not `pubspec.yaml`'s `1.0.0+1` |
| C–D | `batteryLevel 100`, `isCharging true` = `dumpsys battery`: level 100, status 2 (CHARGING), USB powered |
| E | 100 → 97: nothing in 70 s; → 90: published 5.9 s later |
| D | discharging (3) → `false`; FULL (5) at 100 % → `false`; reset → real CHARGING → `true` |
| H | every publication after 45 s: `401` → login → `200`, same body |
| F | Wi-Fi off 105 s with 85 % pending: no traffic; Wi-Fi on → socket 5.1 s → authority reads → one publication 20.6 s later (60 s floor) |
| I | deactivation: socket closed, handshake refused, login `401` 17.7 s later, "Autenticación rechazada"; a change to 60 % meanwhile published nothing; stored values kept |
| K | `updatedAt` and `lastConnectedAt` unchanged by publications |
| G, L | not run on the tablet (G: host, against the same backend; L: automated tests) |

## Limitations and residual risks

- **The 60 s floor counts attempts that never left.** After a network cut the
  owed publication can wait up to 60 s past the reconnection (20.6 s on the
  T10A). Deliberate: a timeout may or may not have reached the backend.
- **No guarantee of execution.** Nothing is published while the process is
  frozen, in Doze or dead; technicians read `reportedAt` for the age.
- **Device-dependent `isCharging`.** Some devices report `CHARGING` at 100 %
  (the T10A does), others `FULL`; a device alternating between them at 100 %
  publishes at most once a minute.
- **Level granularity.** The stored level can be up to 4 points stale by
  design.
- **`404`/`409`/other `4xx` stop the generation.** A backend upgraded while the
  tablet runs is published to at the next login.
- **Unavailable authentication publishes nothing.** Only `READY` publishes;
  `AuthenticationUnavailable` retries its login first.
- **The rate limiter assumes one backend instance** (backend limitation).
- **G and L were not exercised on the tablet**; the T10A runs used Android's
  battery service to change values after the first reading.
- The diagnostics are not shown on the tablet's screen.
