import 'package:flutter_test/flutter_test.dart';
import 'package:remote_control_device/features/diagnostics/domain/entities/app_build_info.dart';
import 'package:remote_control_device/features/diagnostics/domain/entities/battery_reading.dart';
import 'package:remote_control_device/features/diagnostics/domain/entities/device_diagnostics.dart';
import 'package:remote_control_device/features/diagnostics/domain/entities/diagnostics_publication.dart';
import 'package:remote_control_device/features/diagnostics/domain/usecases/publish_device_diagnostics.dart';

import '../../../fakes/diagnostics_fakes.dart';

/// Prompt 48: what one publication may carry, checked against the backend's
/// own rules (`PublishDeviceDiagnosticsDto`, backend 08c3824).
void main() {
  group('appVersion (versionName)', () {
    test('real version names pass as they are', () {
      for (final version in [
        '1.0.0',
        '1.4',
        '1.4.0-beta.2+7',
        '2026.12 beta',
        'v1',
        'a' * 64,
      ]) {
        expect(
          DeviceDiagnostics.isValidAppVersion(version),
          isTrue,
          reason: version,
        );
      }
    });

    test('what the backend refuses is refused here', () {
      for (final version in [
        '',
        ' 1.0',
        '1.0 ',
        '1.0\n',
        '1.0\r\n2',
        '1.0\t',
        '1.0\u202E', // right-to-left override (bidi)
        '1.\u200B0', // zero-width space
        '1.0\u2028', // line separator
        '1.0\u2029', // paragraph separator
        '\u00001.0',
        'a' * 65,
      ]) {
        expect(
          DeviceDiagnostics.isValidAppVersion(version),
          isFalse,
          reason: version.codeUnits.toString(),
        );
      }
    });
  });

  group('appBuildNumber (versionCode)', () {
    test('a versionCode and the wider build formats pass', () {
      for (final build in ['1', '42', '2147483647', '1.4.0.42', '42-hotfix',
        'b_7+x', '1' * 32]) {
        expect(
          DeviceDiagnostics.isValidAppBuildNumber(build),
          isTrue,
          reason: build,
        );
      }
    });

    test('spaces, other symbols, empty and over 32 are refused', () {
      for (final build in ['', '4 2', ' 42', '42!', '42/1', 'ñ', '1' * 33]) {
        expect(
          DeviceDiagnostics.isValidAppBuildNumber(build),
          isFalse,
          reason: build,
        );
      }
    });
  });

  group('readings to a publication', () {
    test('1-3. the installed version and build go as they were read', () {
      final diagnostics = DeviceDiagnostics.fromReadings(
        app: const AppBuildInfo(version: '1.4.0', buildNumber: '42'),
      );
      expect(diagnostics.appVersion, '1.4.0');
      expect(diagnostics.appBuildNumber, '42');
    });

    test('4. an unknown or invalid version is left out, the rest stays', () {
      final unknown = DeviceDiagnostics.fromReadings(
        app: const AppBuildInfo(buildNumber: '42'),
        battery: const BatteryReading(level: 50),
      );
      expect(unknown.appVersion, isNull);
      expect(unknown.appBuildNumber, '42');
      expect(unknown.batteryLevel, 50);

      final invalid = DeviceDiagnostics.fromReadings(
        app: const AppBuildInfo(version: ' 1.0', buildNumber: '4 2'),
        battery: const BatteryReading(level: 50),
      );
      expect(invalid.appVersion, isNull);
      expect(invalid.appBuildNumber, isNull);
      expect(invalid.batteryLevel, 50);
    });

    test('5-7. 0 and 100 are readings; unknown is absent, never 0', () {
      expect(
        DeviceDiagnostics.fromReadings(
          battery: const BatteryReading(level: 0),
        ).batteryLevel,
        0,
      );
      expect(
        DeviceDiagnostics.fromReadings(
          battery: const BatteryReading(level: 100),
        ).batteryLevel,
        100,
      );
      expect(
        DeviceDiagnostics.fromReadings(
          battery: BatteryReading.unknown,
        ).batteryLevel,
        isNull,
      );
    });

    test('8-11. isCharging is true only for CHARGING; full and plugged-but-not-'
        'charging are false; unknown is absent', () {
      bool? charging(BatteryChargeStatus status) => DeviceDiagnostics.fromReadings(
        battery: BatteryReading(level: 80, status: status),
      ).isCharging;

      expect(charging(BatteryChargeStatus.charging), isTrue);
      expect(charging(BatteryChargeStatus.discharging), isFalse);
      expect(charging(BatteryChargeStatus.notCharging), isFalse);
      expect(charging(BatteryChargeStatus.full), isFalse);
      expect(charging(BatteryChargeStatus.unknown), isNull);
    });

    test('nothing known is an empty publication', () {
      expect(DeviceDiagnostics.fromReadings().isEmpty, isTrue);
      expect(
        DeviceDiagnostics.fromReadings(
          battery: const BatteryReading(status: BatteryChargeStatus.full),
        ).isEmpty,
        isFalse,
      );
    });
  });

  group('PublishDeviceDiagnostics', () {
    test('45. a partial reading is published with what is known', () async {
      final repository = FakeDeviceDiagnosticsRepository();
      final publish = PublishDeviceDiagnostics(
        appBuild: FakeAppBuildSource(AppBuildInfo.unknown),
        repository: repository,
      );

      await publish(battery: const BatteryReading(level: 31));

      expect(repository.published, [
        DeviceDiagnostics.fromReadings(
          battery: const BatteryReading(level: 31),
        ),
      ]);
      expect(repository.published.single.appVersion, isNull);
      expect(repository.published.single.isCharging, isNull);
    });

    test('nothing known: nothing is sent', () async {
      final repository = FakeDeviceDiagnosticsRepository();
      final publish = PublishDeviceDiagnostics(
        appBuild: FakeAppBuildSource(AppBuildInfo.unknown),
        repository: repository,
      );

      expect(await publish(), const DiagnosticsNothingToPublish());
      expect(repository.published, isEmpty);
    });

    test('the version is read at publication time, with the battery handed in',
        () async {
      final repository = FakeDeviceDiagnosticsRepository();
      final appBuild = FakeAppBuildSource(
        const AppBuildInfo(version: '1.4.0', buildNumber: '42'),
      );
      final publish = PublishDeviceDiagnostics(
        appBuild: appBuild,
        repository: repository,
      );

      final outcome = await publish(
        battery: const BatteryReading(
          level: 78,
          status: BatteryChargeStatus.charging,
        ),
      );

      expect(appBuild.readCount, 1);
      expect(outcome, isA<DiagnosticsPublished>());
      final sent = repository.published.single;
      expect(sent.appVersion, '1.4.0');
      expect(sent.appBuildNumber, '42');
      expect(sent.batteryLevel, 78);
      expect(sent.isCharging, isTrue);
    });
  });
}
