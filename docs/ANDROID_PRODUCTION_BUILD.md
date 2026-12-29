# Android production build (Prompt 50)

How the APK that goes onto real tablets is configured, signed, built, checked,
installed and updated, and how it is kept apart from the development one.

```bash
flutter build apk --flavor production --release --dart-define-from-file=config/production.json
```

Result: `build/app/outputs/flutter-apk/app-production-release.apk`. It needs
`android/key.properties` ([Signing](#signing)).

---

## Two applications

| | Development | Production |
| --- | --- | --- |
| Flavor | `development` (the default) | `production` (always asked for) |
| Application id | `com.example.remote_control_device` | `ar.com.balanzashook.remotecontrol` |
| Name on the tablet | DEV Asistencia remota | Asistencia remota |
| Launcher icon | Balanzas Hook | the same ([Launcher icon and logo](#launcher-icon-and-logo)) |
| Name in the accessibility settings | DEV Control remoto de asistencia | Control remoto de asistencia |
| Build types | debug, profile, release | release only |
| Signature | the machine's Android debug key | the private keystore of `android/key.properties` |
| `APP_ENVIRONMENT` | absent, or `development` | `production` |
| `BACKEND_BASE_URL` | any; without it, `http://10.0.2.2:3000` | `https://api-soporte.balanzashook.com.ar`, nothing else |
| `WEBRTC_STUN_URL` | optional | refused |
| Cleartext `http://` | debug builds only | blocked |

Android tells installations apart by application id, so both can be on the same
tablet, each with its own storage, Keystore keys, enrollment, permissions and
accessibility service.

The development application kept its id and its signature: a build of this
version updates the one already installed, which keeps its enrollment. Only its
name changed.

The Kotlin package (`namespace`) is `com.example.remote_control_device` in all of them.
It names classes, not the application, so the production component is
`ar.com.balanzashook.remotecontrol/com.example.remote_control_device.MainActivity`.

`default-flavor: development` in `pubspec.yaml` is what keeps `flutter run` and
`flutter build apk` working without `--flavor`.

## Test copies: the lab flavor

To try something on a tablet without touching the applications already on it:

```bash
flutter build apk --flavor lab --debug --dart-define=BACKEND_BASE_URL=http://192.168.0.10:3000
```

It is a development build called *LAB Asistencia remota*, with the id
`com.example.remote_control_device.lab` and the debug signature. Android treats it
as a third application, and uninstalling it takes nothing from the other two. It is
for a disposable backend, and is refused with the production one.

**Never change the `applicationId` of `development` to get a copy.** The tests of
`android_screen_capture_test.dart` read the merged manifests that the last builds
left in `build/`. A copy built as development leaves its manifest there, undoing the
edit does not remove it, and the suite fails until development is built again.
`lab` writes to `labDebug`, `labProfile` and `labRelease`, which no test reads.
Three things hold that:

- Gradle refuses to package `development` with another id;
- `production_build_files_test.dart` fixes the id of each flavor;
- if a foreign manifest is there anyway, the test says which file it is and which
  build replaces it.

Those manifests are as old as the last build of their flavor: after changing a
manifest or a plugin, build before trusting the tests. Without a build they are
skipped, not passed.

## What stops a wrong build

`android/app/build.gradle.kts` checks these before any task runs. The build ends
in seconds, with the reason, and leaves no APK.

| Attempt | Outcome |
| --- | --- |
| production without `--dart-define-from-file` | `APP_ENVIRONMENT` and `BACKEND_BASE_URL` are missing |
| production with another backend, Dev Tunnels included | `BACKEND_BASE_URL tiene que ser ...` |
| production with any other define (STUN, TURN, a credential) | named as not admitted; its value is not printed |
| production without `android/key.properties`, or with it incomplete | says which properties are missing |
| keystore not found, wrong password, wrong alias, damaged file | says which of them |
| the Android debug keystore, or an expired certificate | refused |
| `config/production.json` without `--flavor production` | refused: it would be a development application |
| `development` with another application id | refused: test copies are `--flavor lab` |
| `lab` with the production backend | refused |
| `--flavor production` with `--debug` or `--profile` | that build does not exist. Flutter explains it badly: it asks for a `--flavor` |

Every APK, development included, is also refused if the Balanzas Hook packages it
checks, the ones it declares in `<queries>` and the backend's catalog do not match:
[APPLICATION_INVENTORY.md](applications/APPLICATION_INVENTORY.md#what-catches-a-difference).

There is no fallback to the debug signature: the flavor decides the signature, and
production only knows the private one.

The application repeats the backend checks when it starts
(`lib/core/config/build_configuration.dart`). If they fail it shows *Esta versión
de la aplicación está mal compilada* and opens no connection and no storage.

Changing the production backend means changing it in `config/production.json`,
`AppConfig.productionBackendBaseUrl` and `build.gradle.kts`.
`test/core/config/production_build_files_test.dart` fails if they differ.

No TURN address and no credential is compiled in. The ICE servers come from the
backend for each session, as described in
[ICE_TURN_INTEGRATION.md](ICE_TURN_INTEGRATION.md).

## Signing

Copy `android/key.properties.example` to `android/key.properties` and fill it in:

```properties
storeFile=D:/keys/example.jks
storePassword=...
keyAlias=...
keyPassword=...
```

`storeFile` is an absolute path, or relative to `android/app`. On Windows write it
with `/`, or with `\\`.

Git ignores `key.properties`, `*.jks`, `*.keystore`, `*.p12`, `*.pfx`, `*.apk` and
`*.aab`. Development needs none of this.

**Keep a copy of the keystore and its passwords somewhere else.** Android only
installs an update signed with the same key. If it is lost, the only way on is to
uninstall the application from every tablet and enroll each one again.

## Checking an APK

With the Android SDK build tools (`apksigner` needs `JAVA_HOME`; the JDK of Android
Studio will do):

```bash
apksigner verify --verbose --print-certs build/app/outputs/flutter-apk/app-production-release.apk
aapt2 dump badging build/app/outputs/flutter-apk/app-production-release.apk
sha256sum build/app/outputs/flutter-apk/app-production-release.apk
```

Expected:

- `Verifies`, one signer, whose certificate SHA-256 is
  `8268a22a03b951d1b7c9dbfdb0e7c84ad218ce0d808cae67de8338fe8b65dec8`. That value is
  public: it is in every APK signed with the key. A signer called
  `CN=Android Debug` is a development APK;
- `package: name='ar.com.balanzashook.remotecontrol'` with the intended
  `versionCode` and `versionName`, and no `application-debuggable`.

`build/` may still hold an `app-release.apk` or `app-debug.apk` from before the
flavors. Those are development applications; the production one always has
`production` in its file name.

## Launcher icon and logo

The corporate artwork is in `assets/`, as Balanzas Hook supplied it:

| File | What it is | How it gets into the APK |
| --- | --- | --- |
| `assets/logo.png` | the logo of the activation form and of the main screen | a Flutter asset, the only one `pubspec.yaml` declares |
| `assets/icon/icon.png` | the launcher icon of both applications | as Android resources made by `flutter_launcher_icons`; not as a Flutter asset, so it is not in the APK twice |

### The icon

Both flavors take it from `android/app/src/main/res`; neither `src/development`
nor `src/production` has an icon of its own. In the launcher the two applications
look the same, and their names tell them apart.

The generator writes these files, and they are versioned:

| Files | For |
| --- | --- |
| `mipmap-{mdpi,hdpi,xhdpi,xxhdpi,xxxhdpi}/ic_launcher.png`, 48 to 192 px | Android 7, and launchers without adaptive icons: the artwork as it is, square |
| `drawable-{mdpi,…,xxxhdpi}/ic_launcher_foreground.png`, 108 to 432 px | the foreground layer of the adaptive icon |
| `mipmap-anydpi-v26/ic_launcher.xml` | the adaptive icon, Android 8 and later |
| `values/colors.xml` | `ic_launcher_background`, the background layer |

From Android 8 each launcher cuts the icon to its own shape: circle, squircle,
rounded square, teardrop. Of the 108 dp of the icon, only a circle of 66 dp in
the middle is never cut. So:

- the foreground is the artwork itself, and the background is the artwork's own
  navy, `#161C44`: the edge between them cannot be seen;
- the foreground is inset 12 % (`adaptive_icon_foreground_inset`). Without it the
  lobes of the heart reach 39.6 dp from the centre, and a round mask cuts them; at
  12 % they reach 30.1 dp. The generator's default, 16 %, would only make the
  drawing smaller.

There is no monochrome layer: with Android 13 themed icons on, the launcher shows
this one in colour. A themed icon needs the drawing alone, white on transparent,
which is another file.

### Changing the artwork

1. Replace `assets/icon/icon.png`, keeping its name: square, opaque, at least
   432 px (the current one is 1254 px).
2. If the new background is another colour, write it in
   `adaptive_icon_background` in `pubspec.yaml`. If the drawing reaches further
   out, work out the inset again. With `r` the distance from the centre to the
   farthest point of the drawing, divided by the width of the image, it has to
   hold that `r × 108 × (1 − 2 × inset) ≤ 33`.
3. Generate the resources:

   ```bash
   dart run flutter_launcher_icons
   ```

4. `git status` should list only files under `android/app/src/main/res`. The
   generator also rewrites the `android:icon` line of `AndroidManifest.xml` with
   the value it already has: if the manifest shows up as modified, undo that
   rather than commit it.
5. `flutter test test/core/config/launcher_icon_files_test.dart`. It fails if a
   size, the inset or the colour do not match `pubspec.yaml`, or if a flavor has
   an icon of its own.
6. Build, check the APK (below), look at the icon on a tablet, and raise
   `versionCode` before handing it out ([Versions](#versions)).

To change the logo, replace `assets/logo.png`, keeping its name; nothing is
generated. `BrandLogo` fits it whole into a square of a fifth of the screen's
shortest side, between 96 and 160 dp (155 dp on the T10A), so a logo of another
shape is neither stretched nor cut. The current one has a transparent margin,
which works as the space around it; a logo without one looks larger in the same
square.

The application's colours are the logo's (`lib/app/app_theme.dart`): its navy
`#292A61` for buttons, fields and the title, the orange `#E9521D` of its ring only
as a stroke under the title, and screens of `#EAEAEF`, that navy at 10 % over
white. The logo has a white outline around the ring: on pure white it disappears,
on a near-white it shows as a faint halo, and on this light grey it reads as a
border. `test/app/app_theme_test.dart` checks those colours against the logo file,
so a new logo with other colours fails there until the theme follows.

The logo goes above the content in portrait and beside it in landscape
(`BrandLogoLayout`). Beside, because a live assistance already fills most of a
T10A turned sideways, and a logo on top would push *FINALIZAR ASISTENCIA* off the
screen. `remote_session_panel_test.dart` holds that button on screen.

### Checking the icon in an APK

```bash
aapt2 dump badging build/app/outputs/flutter-apk/app-production-release.apk
aapt2 dump resources build/app/outputs/flutter-apk/app-production-release.apk | grep -A7 "mipmap/ic_launcher"
```

Expected: the application's name, and every `application-icon-*` pointing at one
XML file, the adaptive icon. `mipmap/ic_launcher` has a PNG for each of the five
densities and that XML for `anydpi-v26`.

A release build shortens the paths of its resources (`res/BW.xml` instead of
`res/mipmap-anydpi-v26/ic_launcher.xml`); the second command says which file is
which. To see the inset:

```bash
aapt2 dump xmltree --file res/BW.xml build/app/outputs/flutter-apk/app-production-release.apk
```

aapt2 prints it as a fraction: `0.120000%` is 12 %.

## Versions

`pubspec.yaml` holds both numbers:

```yaml
version: 1.2.1+4   # versionName 1.2.1, versionCode 4
```

- `versionCode`, after the `+`, is what Android compares. **Raise it for every APK
  that is handed out**: Android does not install a lower one over a higher one.
- `versionName` is for people: from `1.2.1+4`, `1.2.2+5` for a fix, `1.3.0+5` for new functionality.

Change it in `pubspec.yaml` and commit it, rather than passing `--build-number`, so
that each APK corresponds to a commit. The tablet reports both numbers to the
backend ([DIAGNOSTICS.md](diagnostics/DIAGNOSTICS.md)), which shows which tablets
are still on an old version.

## Installing for the first time

1. Install the APK, by opening the file on the tablet or from a computer:

   ```bash
   adb install build/app/outputs/flutter-apk/app-production-release.apk
   ```

2. A technician creates the device in the **production** console and generates its
   activation code.
3. On the tablet, open *Asistencia remota* and enter the identifier and the code.
   The enrollment of the development application is not shared: it belongs to
   another backend, and production starts empty.
4. Enable *Control remoto de asistencia* in Android's accessibility settings. The
   user does it by hand. From Android 13, if the APK was opened on the tablet, the
   service may be greyed out until *Allow restricted settings* is chosen in the
   application's info screen.

With both applications on one tablet, check the name before enabling the
accessibility service, and do not hold an assistance in both at once: neither was
made to share the screen or the touches with the other.

## Updating

Raise the version, build, check, and install over the previous one:

```bash
adb install -r build/app/outputs/flutter-apk/app-production-release.apk
```

The enrollment is kept. **Do not uninstall first**: that deletes the device
credential, and the tablet has to be enrolled again.

Afterwards, check on the tablet that it says *Control remoto: habilitado*. Android
may turn the accessibility service off when an application is updated, and only the
user can turn it on again.

## Validation

2026-12-18, Windows 11, Flutter 3.41.6, Android build tools 36.1.0:

- `flutter analyze` with no issues, the Dart suite, and the JVM tests in both
  flavors;
- development debug and production release built in the project; development release
  built in an isolated copy with no `key.properties`;
- ids, names, versions, permissions and components of the APKs; the production
  signature with `apksigner`, different from the debug one;
- 24 allowed and refused combinations of signing and defines, in the isolated copy
  with throwaway keystores, and the main ones again through `flutter build apk`;
- inside the production APK: the production backend and no development one, and
  neither of the two signing passwords;
- R8, which only release builds run, kept the names of the activity, the two
  services and the `flutter_webrtc` classes the screen capture looks up by name.

Not done yet:

- **nothing was installed, and no APK has run.** The physical validations in the
  other documents were made on debug builds. This is a release build, with R8 and
  ahead-of-time Dart, so enrollment, screen, remote control and reconnection have
  to be gone through on a tablet;
- nothing connected to the production backend. It has to include its Prompt 42
  (`ice-config`), or the tablet answers no offer;
- the manifest does not turn off Android's automatic backup, as before this change.
  The credential is encrypted with a Keystore key that never leaves the tablet, so a
  restored copy cannot be read. `flutter_secure_storage` is expected to clear it and
  the tablet to ask to be enrolled again. That was not tested.

### Logo and launcher icon (Prompt 52)

2026-12-21, Windows 11, Flutter 3.41.6, Android build tools 36.1.0:

- `flutter analyze` with no issues, and the Dart suite: 2245 passed, 50 skipped
  (after the colours of the logo became the theme);
- both screens drawn in widget tests with the real Roboto font, at the T10A's size
  (1200 × 1920 px at 248 dpi) in both orientations and on a phone. On the T10A,
  *FINALIZAR ASISTENCIA* stays on screen in the tallest live state in both
  orientations;
- the adaptive icon put together from the generated files under a circle, a
  squircle, a rounded square and a teardrop: none of them cuts the drawing;
- development debug and production release built in the project. In both APKs the
  ten icon images are pixel for pixel the generated ones, the inset is 12 % and the
  background `#161C44`; of the two corporate files, only `logo.png` is in
  `flutter_assets`. The production APK
  is still `ar.com.balanzashook.remotecontrol`, signed with the certificate
  `8268a22a…5dec8`;
- the development APK on an emulator the size of the T10A (Android 37 beta, Pixel
  Launcher): the icon in the app drawer and the dock, round and whole; the system
  splash screen; the activation screen in both orientations, and with the keyboard
  open in landscape.

Afterwards, at the user's request, the production APK with the logo's colours was
installed over the one on the T10A with `adb install -r`: same id and certificate,
the accessibility service still enabled and bound. How it looks there is for the
user to check on the tablet.
