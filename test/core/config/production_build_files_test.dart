import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:remote_control_device/core/config/app_config.dart';

/// The files a production APK is built from, as they are versioned.
///
/// The production backend is written in three places because three tools have
/// to know it: the flutter tool compiles `config/production.json` in, Gradle
/// refuses to package anything else, and the application refuses to run with
/// anything else. Changing one alone has to fail here.
void main() {
  final gradle = File('android/app/build.gradle.kts').readAsStringSync();

  test('config/production.json is the production backend and nothing more', () {
    expect(jsonDecode(File('config/production.json').readAsStringSync()), {
      'APP_ENVIRONMENT': 'production',
      'BACKEND_BASE_URL': AppConfig.productionBackendBaseUrl,
    });
  });

  test('Gradle accepts the same backend', () {
    expect(
      RegExp(
        r'val productionBackendBaseUrl = "([^"]*)"',
      ).firstMatch(gradle)?.group(1),
      AppConfig.productionBackendBaseUrl,
    );
  });

  test('the flavor decides the signature, and only production has a private one', () {
    expect(
      RegExp(
        r'signingConfig = signingConfigs\.getByName\("(\w+)"\)',
      ).allMatches(gradle).map((match) => match.group(1)),
      ['debug', 'debug', 'production'],
    );
  });

  test('each flavor has its own application id', () {
    // Fixed here because the merged manifests only show it after a build. A
    // test copy is `--flavor lab`, never development with another id.
    expect(
      {
        for (final match in RegExp(
          r'create\("(\w+)"\) \{\s*dimension = "environment"[^}]*?'
          r'applicationId = "([^"]*)"',
        ).allMatches(gradle))
          match.group(1): match.group(2),
      },
      {
        'development': 'com.example.remote_control_device',
        'lab': 'com.example.remote_control_device.lab',
        'production': 'ar.com.balanzashook.remotecontrol',
      },
    );
  });

  test('development is the flavor of a build that names none', () {
    expect(
      File('pubspec.yaml').readAsStringSync(),
      contains(RegExp(r'^  default-flavor: development\r?$', multiLine: true)),
    );
  });

  test('the key.properties template carries no value', () {
    final properties = File('android/key.properties.example')
        .readAsLinesSync()
        .where((line) => line.isNotEmpty && !line.startsWith('#'));

    expect(properties, [
      'storeFile=',
      'storePassword=',
      'keyAlias=',
      'keyPassword=',
    ]);
  });

  test('each application has its own name', () {
    String name(String flavor) => RegExp(r'<string name="app_name">([^<]*)<')
        .firstMatch(
          File(
            'android/app/src/$flavor/res/values/strings.xml',
          ).readAsStringSync(),
        )!
        .group(1)!;

    expect(name('production'), 'Asistencia remota');
    expect(name('development'), 'DEV Asistencia remota');
    expect(name('lab'), 'LAB Asistencia remota');
  });
}
