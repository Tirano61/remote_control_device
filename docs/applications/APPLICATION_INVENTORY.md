# Balanzas Hook application inventory

The tablet tells the backend which Balanzas Hook applications it has installed
and their versions, with `PUT /device/applications`. Technicians see it in the
console, with the commercial names the backend gives them.

Contract: [ENDPOINTS.md](../backend/ENDPOINTS.md#put-deviceapplications) and
[APPLICATION_CATALOG.md](../backend/APPLICATION_CATALOG.md), copied from
`remote_control_backend` 6bd62fc.

## What is sent

```json
{ "applications": [
  { "packageId": "com.dramirez.jaguar2", "installed": true, "versionName": "3.4.1", "versionCode": "18" },
  { "packageId": "com.dramirez.yaguar", "installed": false }
] }
```

One entry for each package this version checks, and nothing else: no other
application, no commercial name, no device id, no time. The device is the one of
the Device JWT.

The user is told on the activation screen and on the main screen
(`ApplicationInventoryNotice`). No permission was added. `QUERY_ALL_PACKAGES` is
not used, so Android 11 and later keep the other applications hidden from the
inventory; on Android 7 to 10 there is no such filter, but the code still asks only
about its own list.

## Packages this version checks

| Asistencia remota | Checks |
|---|---|
| 1.1.0+2 (first with inventory), 1.2.0+3 | `com.dramirez.agropen_hook`, `com.dramirez.haciendawifi`, `com.dramirez.jaguar2`, `com.dramirez.jaguarblewifi`, `com.dramirez.nueveplatoscestari`, `com.dramirez.st.remoto`, `com.dramirez.st7mixer`, `com.dramirez.st_hacienda_palermo`, `com.dramirez.yaguar` |
| 1.2.1+4, 1.2.2+5 | the nine above and `com.balanzashook.feedmanga`, `com.darioramirez.st456_administrador`, `com.dramirez.balanzagarra`, `com.dramirez.certificaciones`, `com.dramirez.cuatroplatosejes`, `com.dramirez.g1.ble`, `com.dramirez.h1_elite`, `com.dramirez.hookgpsscan`, `com.dramirez.jaguarakron`, `com.dramirez.jaguarbleombu`, `com.dramirez.st407administrador`, `com.dramirez.st457_wifi`, `com.dramirez.stonemixer`, `com.dramirez.tg30arg`, `com.example.dramirez.garrraspuertoserie`, `com.example.garra_ble_flutter_apk`, `com.example.rotoenfardadora_ble_wifi`, `st455.wifi_celdainalambricaysmarttv` |

The whole catalog. TeamFlow and the `.debug` variants are not in it, and a test
keeps them out.

### Adding one

1. Add it to the backend's catalog and **deploy the backend first**. A version that
   checks a package the backend does not know has its whole inventory refused.
2. Copy the backend's `docs/APPLICATION_CATALOG.md` over
   `docs/backend/APPLICATION_CATALOG.md`.
3. Add the package to `HookApplicationPackages.kt` and to `<queries>` in
   `AndroidManifest.xml`, in the same order.
4. Add a row to the table above and raise the version.

To leave a catalog package out on purpose, name it in `leftOutOnPurpose` in
`application_catalog_files_test.dart`; the console shows it as `UNKNOWN`.

### What catches a difference

| Difference | Gradle (any APK) | `application_catalog_files_test.dart` |
|---|---|---|
| checked but not declared (it would look not installed) | stops | fails |
| declared but not checked | stops | fails |
| checked but not in the catalog copy | stops | fails |
| in the catalog copy but not checked | allowed | fails unless left out on purpose |

They compare with the **copy** of the catalog. Neither knows what is deployed.

## Detection

`ApplicationInventoryChannel` asks `PackageManager.getPackageInfo(id, 0)` about each
package, on a background queue.

| Android answers | Result | Sent |
|---|---|---|
| the package | installed | `installed: true` with its version |
| `NameNotFoundException` | not detected | `installed: false` |
| any other exception, or the channel fails | failed | **nothing, for any package** |

The contract has no "could not be checked", and each inventory replaces the
previous one whole: leaving one package out would erase what was known about it. So
when one check fails nothing is sent, the backend keeps its last inventory with its
date, and the check is retried.

A version the backend would refuse (empty, over 64 characters, control characters)
is left out, which means "unknown". The application still counts as installed.

"Not detected" is about the Android user the app runs in. An application installed
only in a work profile or for another user is not seen.

## When

`ApplicationInventoryReporter` runs only while the device session is `READY`.

| Reason | What it does |
|---|---|
| session `READY` (enrollment, app start) and every login | checks and sends (the contract asks for one after each login; the Device JWT lasts 24 h) |
| one of the packages installed, updated or removed | checks, sends if something changed |
| the app back in the foreground | the same |
| the `/devices` socket connected again | the same, and retries at once whatever had failed |

Every reason waits 5 s, so several changes become one inventory and the remote
session's own reads go first. There is at least one minute between two sends. No
timer, heartbeat, video frame or remote command causes one.

## Answers

| Answer | Then |
|---|---|
| `200`, `applied: true` | nothing until something changes |
| `200`, `applied: false` | not retried; the next reason sends again even with nothing new, because what is stored may not be this one |
| `401` | the shared Device JWT renewal, and the same inventory once more. If refused again, nothing until the next login |
| `429` with the code | waits `retryAfterSeconds` (1 s to 10 min), then checks again |
| no network, timeout, `5xx`, `408`, `429` without the code | retried after 1, 2, 5, 10 and 20 min, then waits for a reason |
| `400 DEVICE_APPLICATIONS_UNKNOWN_PACKAGE` | see below |
| other `400`, `404` (older backend) | nothing until the next login |

After a request without an answer the backend may or may not have stored it. The
next inventory is therefore sent even if it matches the last accepted one.

### Unknown packages

Today the backend refuses the **whole** inventory if one package is not in its
catalog, and stores nothing. The app then:

- writes the package ids to the tablet's log, in release builds too (`adb logcat`,
  `application inventory: the backend catalog does not have packages...`). No token
  and no device identifier;
- does not resend, whatever changes on the tablet or the network;
- tries once after the next login (at most a day later, or when the app starts).
  That is what picks up a corrected catalog. An updated app starts a new process, so
  it reports by itself.

The backend's last stored inventory stays. The app does not drop the unknown
packages and send the rest: that would be a workaround the contract does not have.
**This may change** if the backend's contract does, for example to store the known
packages and list the ones it ignored; `InventoryPackagesUnknown` in the reporter is
the place.

## Order, and the risk that remains

The backend orders inventories by when it **receives** them, and the request has no
sequence number or client time. The app helps by never having two on the wire: a
change during a send is checked again when the answer arrives, and goes in the next
one.

What the app cannot rule out:

- **A delayed request.** One that timed out on the tablet may still be travelling. If
  it reaches the backend after the next one, the old state wins. The next send is at
  least a minute later, so this needs a delay longer than that.
- **A restart.** The one-minute gap is kept in memory. If the process dies with a
  request travelling, the new one sends about 5 s after it is `READY`, and the old
  request could arrive later.

In both cases the console shows an old state until the next *change*, login or app
start: the app believes the newer one is stored. With the current token, that is at
most about a day while the app keeps running. Closing the gap needs a field in the
contract that says which inventory is newer.

## The assistance does not depend on it

Nothing in the remote session, signaling, WebRTC, screen consent, accessibility or
their coordinators knows the inventory exists. Failing, refused or unanswered, it
changes nothing there (`application_inventory_reporting_test.dart`). It shows no
dialog and asks for nothing.

## Validation (2026-12-28)

Dart unit, app-level and widget tests, and JVM tests in both flavors. Against a real
backend (141925b, a temporary copy on `127.0.0.1`) with a disposable PostgreSQL,
`test/integration/application_inventory_isolated_test.dart`: installed, updated,
removed, unusable version, failed query, offline, lost answer, expired token, unknown
package, the nine packages accepted, `429` and a deactivated device. There, what is
installed and the network faults are simulated; HTTP, authentication and storage are
real.

Production APK built and inspected: nine packages in `<queries>`, the same
permissions as before.

### On a physical T10A (Android 16)

A release build of this branch with its own application id, next to the untouched
production app; a disposable backend (141925b) on the LAN, and one extra dummy package
in both catalogs to install, update and remove.

- First inventory: the nine packages, with the versions and codes `dumpsys package`
  shows. TeamFlow and the debug variants on the same tablet were not sent.
- The dummy installed, updated during a connection cut, and uninstalled: each change
  reached the backend by itself, the last one as `NOT_DETECTED`.
- Reconnection without changes: nothing sent.
- With the inventory answering `503` (three failed sends, a retry pending): request,
  PERMITIR, capture consent, `ACTIVE`, video and the `home` and `back` commands worked.
  With the service back, the next opening of the app sent the inventory.
- The notice is complete on both screens, in portrait.

A second run the same day, 1.1.0 (2), with the session `ACTIVE` and sending video:

| | |
| --- | --- |
| dummy installed, backend answering `503` | send failed 6 s later |
| retry after 1 min, never answered | session, video and commands went on |
| backend back, next retry 75 s later | `applied: true`, dummy `INSTALLED` 1.0.0 (1) |
| dummy uninstalled after the session | `NOT_DETECTED` 39 s later |

Over those two and a half minutes the technician received 519 frames and lost no
packet, and the seven commands (`home`, `back`, `recents`) were acknowledged.

Not observed there: landscape, the production APK of this branch, and
remote_control_web (the technician was the harness).

## Validation of the 27 packages (2026-12-29)

1.2.1+4, against the catalog of `remote_control_backend` 6bd62fc:

- the ids in its code, in its document and in this version are the same 27;
- `flutter analyze`, the Dart tests of the inventory and of the three lists, and the
  JVM tests of `ApplicationInventoryTest` (development flavor);
- development debug APK built, so the Gradle check ran, and inspected: 27 packages in
  `<queries>`, and the same permissions as the 1.1.0 (2) development APK.

1.2.2+5, the same list: production APK built and inspected. 27 packages in `<queries>`,
the same permissions as the 1.2.0 (3) production APK, and the production signature.

That APK on the physical T10A (Android 16), installed over 1.2.0 (3), with the production
backend and remote_control_web: the enrollment and the accessibility service were kept,
Feed Manga (`com.balanzashook.feedmanga`), installed afterwards, appeared in the console,
and so did the applications that are not installed. The console was read by the owner.
Of the eighteen new applications, only Feed Manga has been seen detected on a device.

## Limitations

- While the process is frozen or closed, changes are noticed when the app is opened
  or reconnects.
- After the retries run out, a failed check waits for a new reason.
- Only the last inventory exists; the backend keeps no history.
