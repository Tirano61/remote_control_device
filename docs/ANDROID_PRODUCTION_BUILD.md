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

The Kotlin package (`namespace`) is `com.example.remote_control_device` in both.
It names classes, not the application, so the production component is
`ar.com.balanzashook.remotecontrol/com.example.remote_control_device.MainActivity`.

`default-flavor: development` in `pubspec.yaml` is what keeps `flutter run` and
`flutter build apk` working without `--flavor`.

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
| `--flavor production` with `--debug` or `--profile` | that build does not exist. Flutter explains it badly: it asks for a `--flavor` |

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

## Versions

`pubspec.yaml` holds both numbers:

```yaml
version: 1.0.0+1   # versionName 1.0.0, versionCode 1
```

- `versionCode`, after the `+`, is what Android compares. **Raise it for every APK
  that is handed out**: Android does not install a lower one over a higher one.
- `versionName` is for people: `1.0.1+2` for a fix, `1.1.0+3` for new functionality.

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
