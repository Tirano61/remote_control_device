import 'package:flutter_test/flutter_test.dart';
import 'package:remote_control_device/core/config/app_config.dart';
import 'package:remote_control_device/core/config/build_configuration.dart';

void main() {
  const productionUrl = 'https://api-soporte.balanzashook.com.ar';

  AppConfig valid(BuildDefines defines, AppEnvironment environment) {
    final configuration = resolveBuildConfiguration(defines);
    expect(configuration, isA<ValidBuildConfiguration>());
    configuration as ValidBuildConfiguration;
    expect(configuration.environment, environment);
    return configuration.config;
  }

  List<String> problems(BuildDefines defines) {
    final configuration = resolveBuildConfiguration(defines);
    expect(configuration, isA<InvalidBuildConfiguration>());
    return (configuration as InvalidBuildConfiguration).problems;
  }

  group('development', () {
    test('with no define at all it is what it always was', () {
      for (final flavor in [null, 'development', 'lab']) {
        final config = valid(
          BuildDefines(flavor: flavor),
          AppEnvironment.development,
        );
        expect(config.backendBaseUrl, 'http://10.0.2.2:3000');
        expect(config.webRtcStunUrl, isEmpty);
      }
    });

    test('takes any backend and the development STUN server', () {
      for (final url in [
        'http://192.168.1.50:3000',
        'https://example-3000.brs.devtunnels.ms',
      ]) {
        final config = valid(
          BuildDefines(
            flavor: 'development',
            backendBaseUrl: url,
            webRtcStunUrl: 'stun:stun.example:3478',
          ),
          AppEnvironment.development,
        );
        expect(config.backendBaseUrl, url);
        expect(config.webRtcStunUrl, 'stun:stun.example:3478');
      }
    });

    test('is not built with the production configuration', () {
      for (final flavor in [null, 'development', 'lab']) {
        expect(
          problems(
            BuildDefines(
              flavor: flavor,
              appEnvironment: 'production',
              backendBaseUrl: productionUrl,
            ),
          ).single,
          contains('--flavor production'),
        );
      }
    });
  });

  group('production', () {
    test('takes the production backend and nothing else', () {
      final config = valid(
        const BuildDefines(
          flavor: 'production',
          appEnvironment: 'production',
          backendBaseUrl: productionUrl,
        ),
        AppEnvironment.production,
      );
      expect(config.backendBaseUrl, productionUrl);
      expect(
        config.deviceRealtimeUrl,
        'https://api-soporte.balanzashook.com.ar/devices',
      );
      expect(config.webRtcStunUrl, isEmpty);
    });

    test('without its configuration file it does not run', () {
      // `--flavor production` alone: the old default would be the emulator's.
      expect(
        problems(const BuildDefines(flavor: 'production')).single,
        contains('config/production.json'),
      );
      expect(
        problems(
          const BuildDefines(
            flavor: 'production',
            backendBaseUrl: productionUrl,
          ),
        ).single,
        contains('config/production.json'),
      );
    });

    test('has no default backend', () {
      for (final url in [null, '', '  ']) {
        expect(
          problems(
            BuildDefines(
              flavor: 'production',
              appEnvironment: 'production',
              backendBaseUrl: url,
            ),
          ).single,
          contains('Falta BACKEND_BASE_URL'),
        );
      }
    });

    test('refuses every other backend, https ones included', () {
      for (final url in [
        AppConfig.defaultBackendBaseUrl,
        'http://192.168.1.50:3000',
        'http://api-soporte.balanzashook.com.ar',
        'https://example-3000.brs.devtunnels.ms',
        'https://api.example.com',
        '$productionUrl.example.com',
        '$productionUrl:8443',
        '$productionUrl/api',
        '$productionUrl/',
      ]) {
        expect(
          problems(
            BuildDefines(
              flavor: 'production',
              appEnvironment: 'production',
              backendBaseUrl: url,
            ),
          ).single,
          contains('no es el backend de producción'),
          reason: url,
        );
      }
    });

    test('takes no ICE server from the build', () {
      expect(
        problems(
          const BuildDefines(
            flavor: 'production',
            appEnvironment: 'production',
            backendBaseUrl: productionUrl,
            webRtcStunUrl: 'stun:stun.example:3478',
          ),
        ).single,
        contains('WEBRTC_STUN_URL'),
      );
    });
  });

  test('an unknown environment is an error, not a development build', () {
    for (final flavor in ['development', 'production']) {
      expect(
        problems(
          BuildDefines(flavor: flavor, appEnvironment: 'Production'),
        ).single,
        contains('no es un entorno conocido'),
      );
    }
  });
}
