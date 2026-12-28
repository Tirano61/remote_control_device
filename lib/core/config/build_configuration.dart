import 'package:flutter/services.dart' show appFlavor;
import 'package:remote_control_device/core/config/app_config.dart';

/// Build profile, chosen at compile time with `--dart-define=APP_ENVIRONMENT=`
/// and tied to the Android flavor of the same name. The `lab` flavor, a test
/// copy with its own application id, is a development build too.
///
/// * `development` — the default when the define is absent: no
///   `BACKEND_BASE_URL` means the emulator's host machine, and any URL (a LAN
///   address, a Dev Tunnel) is accepted.
/// * `production` — what `config/production.json` builds, with
///   `--flavor production`. Nothing is assumed, and one backend is accepted.
enum AppEnvironment { development, production }

/// The compile-time values this application reads, exactly as the build got
/// them.
///
/// Kept apart from [AppConfig] so that the rules of [resolveBuildConfiguration]
/// can be tested with any combination, not only with the one this test run was
/// compiled with.
class BuildDefines {
  const BuildDefines({
    this.flavor,
    this.appEnvironment = '',
    this.backendBaseUrl,
    this.webRtcStunUrl = '',
  });

  /// The values of this very build.
  static const BuildDefines current = BuildDefines(
    flavor: appFlavor,
    appEnvironment: String.fromEnvironment(appEnvironmentName),
    backendBaseUrl: bool.hasEnvironment(backendBaseUrlName)
        ? String.fromEnvironment(backendBaseUrlName)
        : null,
    webRtcStunUrl: String.fromEnvironment(webRtcStunUrlName),
  );

  static const String labFlavor = 'lab';
  static const String appEnvironmentName = 'APP_ENVIRONMENT';
  static const String backendBaseUrlName = 'BACKEND_BASE_URL';
  static const String webRtcStunUrlName = 'WEBRTC_STUN_URL';

  /// The Android flavor, which Flutter compiles in by itself. `null` where
  /// there is none, and then the build counts as a development one.
  final String? flavor;

  /// Raw `APP_ENVIRONMENT`; empty when the build was not given one.
  final String appEnvironment;

  /// Raw `BACKEND_BASE_URL`, or `null` when the build was not given one at
  /// all — which is not the same as being given an empty one.
  final String? backendBaseUrl;

  /// Raw `WEBRTC_STUN_URL`; empty when absent.
  final String webRtcStunUrl;
}

/// The outcome of reading the defines: a configuration the application can
/// run with, or the reasons why there is none.
sealed class BuildConfiguration {
  const BuildConfiguration();
}

final class ValidBuildConfiguration extends BuildConfiguration {
  const ValidBuildConfiguration({
    required this.environment,
    required this.config,
  });

  final AppEnvironment environment;
  final AppConfig config;
}

/// The build cannot run. [problems] are written for whoever built it; they
/// name defines, never a secret, because a define is never a secret.
final class InvalidBuildConfiguration extends BuildConfiguration {
  const InvalidBuildConfiguration(this.problems);

  final List<String> problems;
}

/// Turns the defines into the configuration of the application.
///
/// `android/app/build.gradle.kts` applies the same rules before anything is
/// compiled, so an APK that fails here should not exist. This is the second
/// lock: a production application never falls back to a development backend,
/// however it was built.
BuildConfiguration resolveBuildConfiguration(BuildDefines defines) {
  final environmentName = defines.appEnvironment.trim();
  final AppEnvironment environment;
  switch (environmentName) {
    case '' || 'development':
      environment = AppEnvironment.development;
    case 'production':
      environment = AppEnvironment.production;
    default:
      // A typo must not quietly produce a development build.
      return InvalidBuildConfiguration([
        '${BuildDefines.appEnvironmentName}="$environmentName" no es un '
            'entorno conocido: tiene que ser development o production.',
      ]);
  }

  final flavor = defines.flavor ?? AppEnvironment.development.name;
  final flavorEnvironment = flavor == BuildDefines.labFlavor
      ? AppEnvironment.development.name
      : flavor;
  if (flavorEnvironment != environment.name) {
    return InvalidBuildConfiguration([
      'El flavor $flavor no corresponde al entorno ${environment.name}. '
          'Producción se compila con --flavor production y '
          '--dart-define-from-file=config/production.json.',
    ]);
  }

  if (environment == AppEnvironment.development) {
    return ValidBuildConfiguration(
      environment: environment,
      config: AppConfig(
        backendBaseUrl:
            defines.backendBaseUrl ?? AppConfig.defaultBackendBaseUrl,
        webRtcStunUrl: defines.webRtcStunUrl,
      ),
    );
  }

  final backend = defines.backendBaseUrl?.trim() ?? '';
  final problems = <String>[
    if (backend.isEmpty)
      'Falta ${BuildDefines.backendBaseUrlName}: una compilación de '
          'producción no tiene ninguna URL por defecto.'
    else if (backend != AppConfig.productionBackendBaseUrl)
      '${BuildDefines.backendBaseUrlName}="$backend" no es el backend de '
          'producción: tiene que ser ${AppConfig.productionBackendBaseUrl}.',
    if (defines.webRtcStunUrl.trim().isNotEmpty)
      '${BuildDefines.webRtcStunUrlName} es una ayuda de desarrollo: en '
          'producción los servidores ICE los da el backend en cada '
          'negociación.',
  ];
  if (problems.isNotEmpty) return InvalidBuildConfiguration(problems);

  return ValidBuildConfiguration(
    environment: environment,
    config: AppConfig(backendBaseUrl: backend),
  );
}
