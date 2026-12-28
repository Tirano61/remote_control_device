# remote_control_device

Flutter Android client of the assisted remote-support system. It is installed on
the tablets that can receive remote technical support.

The backend (`remote_control_backend`) is the source of truth; its contracts are
copied under [docs/backend/ENDPOINTS.md](docs/backend/ENDPOINTS.md) (REST) and
[docs/backend/REALTIME.md](docs/backend/REALTIME.md) (Socket.IO).

How the screen reaches the technician — the WebRTC roles, the Android 14
consent → foreground service → capture order, and what happens when the user
declines — is written up in
[docs/webrtc/SCREEN_SHARING.md](docs/webrtc/SCREEN_SHARING.md).

The STUN/TURN servers of each connection come from the backend, per remote
session, with temporary credentials:
[docs/ICE_TURN_INTEGRATION.md](docs/ICE_TURN_INTEGRATION.md). It needs a backend
with its Prompt 42 (`GET /device/remote-sessions/:id/ice-config`).

How the device holds and ends a remote session — including why FINALIZAR
ASISTENCIA is irreversible on the tablet even when the server cannot be reached —
is in [docs/remote_session/LIFECYCLE.md](docs/remote_session/LIFECYCLE.md).

Which Balanzas Hook applications the tablet reports as installed, how to add one,
and what is sent: [docs/applications/APPLICATION_INVENTORY.md](docs/applications/APPLICATION_INVENTORY.md).

## Development and production

Two Android flavors, which are two applications that can live on the same tablet:

| | `development` (default) | `production` |
| --- | --- | --- |
| Application id | `com.example.remote_control_device` | `ar.com.balanzashook.remotecontrol` |
| Name | DEV Asistencia remota | Asistencia remota |
| Signature | Android debug key | private keystore (`android/key.properties`) |
| Backend | any, with `--dart-define` | `https://api-soporte.balanzashook.com.ar` only |

A third flavor, `lab`, is the test copy that can be installed next to them without
touching either; never change the id of `development` for that.

Signing, building, checking, installing, updating and numbering the production
APK: [docs/ANDROID_PRODUCTION_BUILD.md](docs/ANDROID_PRODUCTION_BUILD.md).

## Backend base URL

The base URL is injected at compile time and checked in one place,
[lib/core/config/build_configuration.dart](lib/core/config/build_configuration.dart):

```bash
# development (Android emulator reaching the host machine)
flutter run --dart-define=BACKEND_BASE_URL=http://10.0.2.2:3000

# development against a backend on the LAN
flutter run --dart-define=BACKEND_BASE_URL=http://192.168.1.50:3000

# production
flutter build apk --flavor production --release --dart-define-from-file=config/production.json
```

Without the define, a development build uses `http://10.0.2.2:3000`. A production
build has no default: without its configuration, or with another backend, it does
not compile.

Debug builds allow cleartext `http://` traffic (see
`android/app/src/debug/AndroidManifest.xml`); release builds keep Android's
default cleartext block, so a production URL must be `https://` — and with it
`wss://` for the socket, since the realtime URL is derived from the same value.

The Socket.IO namespace is appended to that base URL, never configured
separately:

```text
BACKEND_BASE_URL + /devices
```

which is the form `socket_io_client` needs, because it reads the namespace from
the URL path.

## VS Code Run/Debug

[.vscode/launch.json](.vscode/launch.json) ships ready-made *Run and Debug*
configurations so the `--dart-define`s above never have to be typed by hand.
Pick one in the Run and Debug view and press F5; it runs `lib/main.dart` on the
device currently selected in VS Code:

```text
remote_control_device - Dev Tunnel         backend behind a VS Code Dev Tunnel
remote_control_device - Local Backend      physical tablet -> NestJS on the LAN
remote_control_device - Android Emulator   emulator -> host machine via 10.0.2.2
remote_control_device - Production         flutter run --release, production flavor
```

`Production` installs and runs the production application on the selected
device, against the production backend and signed with the private keystore;
there is no debugger or hot reload in that mode. The other three are the
development application. The distributable APK is built from the command line as
shown above.

`Local Backend` carries a placeholder IP (`192.168.1.100`); replace it with the
LAN address of the machine running `remote_control_backend`. `localhost`,
`127.0.0.1` and `10.0.2.2` do not reach the PC from a physical tablet.

When the Dev Tunnel URL changes, edit the `BACKEND_BASE_URL` line of that
configuration in `.vscode/launch.json` and launch again. No Dart code changes,
no configuration assets: the source of the value during debugging is still the
`--dart-define` that VS Code injects. `WEBRTC_STUN_URL` is left empty there on
purpose: it is a development aid that only counts when the backend answers that
it has no ICE server at all.

Only `launch.json` is versioned; the rest of `.vscode/` is personal and
ignored.

## Current scope

Implemented so far:

```text
prompt 1
  enrollment  ->  POST /device-enrollment/activate
  login       ->  POST /device-auth/login
  validation  ->  GET  /device-auth/check-status

prompt 2
  presence    ->  Socket.IO namespace /devices
```

The permanent `deviceId` + `deviceSecret` live in Android-Keystore-backed secure
storage; the Device JWT is kept in memory only and is re-obtained from the
permanent credential whenever the app restarts.

No HTTP answer deletes that credential. Only `POST /device-auth/login`
answering `401` with `code: DEVICE_CREDENTIAL_REJECTED` is a refusal, and even
then the credential is kept and only authorisation is withdrawn; any other
`401`, a redirect (never followed), a 5xx or a timeout leaves the device
enrolled and retrying. See
[docs/device_auth/AUTH_ERRORS.md](docs/device_auth/AUTH_ERRORS.md).

The name the user gives the tablet, and what happens when a save gets no answer:
[docs/device_auth/DEVICE_ALIAS.md](docs/device_auth/DEVICE_ALIAS.md).

Support requests, remote sessions, signaling and WebRTC are in place too. During
an assistance the technician sees the remote screen (MediaProjection) and can send
`tap`, `swipe`, `back`, `home`, `recents` and `set_text` (AccessibilityService).
`recents` and `set_text` have only been tested on the Android side so far, because the
web does not send them yet. `set_text` is why the service can retrieve window content,
which it uses only to find the focused field during an authorised assistance. See
[docs/webrtc/CONTROL_CHANNEL.md](docs/webrtc/CONTROL_CHANNEL.md).

While the session is `READY` the tablet also publishes its installed app
version and build, battery level and charging state
(`POST /device/diagnostics`): after every login and on relevant changes, at
most once a minute, informative only. See
[docs/diagnostics/DIAGNOSTICS.md](docs/diagnostics/DIAGNOSTICS.md).

Not implemented yet: kiosk mode.

## Realtime presence

The socket opens only once the device session reaches `READY`, and it
authenticates with the Device JWT alone (`auth.token`). The backend reports the
device as `ONLINE` for as long as that socket is alive — presence is never set
by this client.

Two states that look alike are kept apart on purpose:

```text
DeviceSessionBloc    is this installation a valid device?   (HTTP)
DeviceRealtimeBloc   is the channel up right now?           (Socket.IO)
```

A tablet on a weak network loses the second without losing the first. Only the
backend rejecting the *permanent* credential sends a device back to the
activation form.

### Background behaviour

The only foreground service is `MediaProjectionForegroundService`, which runs
while the screen is being shared and holds no socket of its own (see
[docs/webrtc/SCREEN_SHARING.md](docs/webrtc/SCREEN_SHARING.md#the-foreground-service)).
Outside a capture nothing holds the process, so Android may suspend it once the
app leaves the foreground: the socket then drops and the backend reports the
device `OFFLINE` until it is reopened. Diagnostics add no service, job or alarm
of their own: while the process is stopped nothing is published, and the
backend keeps the last values with their `reportedAt`.

## Checks

```bash
flutter analyze
flutter test
cd android && ./gradlew :app:testDevelopmentDebugUnitTest
```
