import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:remote_control_device/features/diagnostics/data/platform/event_channel_battery_monitor.dart';
import 'package:remote_control_device/features/diagnostics/data/platform/package_info_app_build_source.dart';
import 'package:remote_control_device/features/diagnostics/domain/entities/app_build_info.dart';
import 'package:remote_control_device/features/diagnostics/domain/entities/battery_reading.dart';

/// Prompt 48: what the platform reports, as diagnostics read it. The events
/// are the ones `BatteryStatusChannel.kt` sends; the package info is what
/// `package_info_plus` answers for the installed APK.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Map<String, Object?> event({
    Object? present = true,
    Object? level = 78,
    Object? scale = 100,
    Object? status = 'discharging',
  }) => {'present': present, 'level': level, 'scale': scale, 'status': status};

  group('battery events', () {
    test('5-6. 0 % and 100 % are readings', () {
      expect(parseBatteryEvent(event(level: 0))?.level, 0);
      expect(parseBatteryEvent(event(level: 100))?.level, 100);
    });

    test('the percentage follows Android Settings: level * 100 ~/ scale', () {
      expect(parseBatteryEvent(event(level: 39, scale: 50))?.level, 78);
      expect(parseBatteryEvent(event(level: 1, scale: 3))?.level, 33);
      expect(parseBatteryEvent(event(level: 255, scale: 255))?.level, 100);
    });

    test('7. unknown is null, never 0', () {
      for (final unknown in [
        event(level: -1),
        event(scale: -1),
        event(scale: 0),
        event(level: 101),
        event(level: 120, scale: 100),
        event(level: '78'),
        event(level: 78.5),
        event(level: null),
      ]) {
        expect(parseBatteryEvent(unknown)?.level, isNull, reason: '$unknown');
      }
    });

    test('8-11. the status Android reports, and what counts as charging', () {
      BatteryReading read(String status) =>
          parseBatteryEvent(event(status: status))!;

      expect(read('charging').status, BatteryChargeStatus.charging);
      expect(read('charging').isCharging, isTrue);
      expect(read('discharging').isCharging, isFalse);
      expect(read('notCharging').isCharging, isFalse);
      expect(read('full').status, BatteryChargeStatus.full);
      expect(read('full').isCharging, isFalse,
          reason: 'on the charger with a full battery is not charging');
      expect(read('unknown').isCharging, isNull);
      expect(read('somethingNew').isCharging, isNull);
      expect(parseBatteryEvent(event(status: null))!.isCharging, isNull);
    });

    test('no battery: neither a level nor a charging state', () {
      expect(
        parseBatteryEvent(event(present: false, status: 'charging')),
        BatteryReading.unknown,
      );
    });

    test('an event that is not a map is dropped', () {
      expect(parseBatteryEvent(null), isNull);
      expect(parseBatteryEvent('78'), isNull);
      expect(parseBatteryEvent([78]), isNull);
    });

    test('40. the receiver is registered while listened to, and only then',
        () async {
      const channel = EventChannel(EventChannelBatteryMonitor.channelName);
      final calls = <String>[];
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockStreamHandler(
        channel,
        MockStreamHandler.inline(
          onListen: (arguments, sink) {
            calls.add('listen');
            sink.success(event(level: 64, status: 'charging'));
          },
          onCancel: (arguments) => calls.add('cancel'),
        ),
      );
      addTearDown(() => messenger.setMockStreamHandler(channel, null));

      final monitor = EventChannelBatteryMonitor();
      expect(calls, isEmpty, reason: 'building it registers nothing');

      final readings = <BatteryReading>[];
      final subscription = monitor.readings.listen(readings.add);
      await pumpEventQueue();
      expect(calls, ['listen']);
      expect(readings, [
        const BatteryReading(level: 64, status: BatteryChargeStatus.charging),
      ]);

      await subscription.cancel();
      await pumpEventQueue();
      expect(calls, ['listen', 'cancel']);
    });
  });

  group('installed version', () {
    test('1-3. version and build are what the package manager reports',
        () async {
      PackageInfo.setMockInitialValues(
        appName: 'remote_control_device',
        packageName: 'com.example.remote_control_device',
        version: '1.4.0',
        buildNumber: '42',
        buildSignature: '',
      );

      expect(
        await PackageInfoAppBuildSource().read(),
        const AppBuildInfo(version: '1.4.0', buildNumber: '42'),
      );
    });

    test('4. the platform cannot say: unknown, and asked again next time',
        () async {
      var calls = 0;
      final source = PackageInfoAppBuildSource(
        packageInfo: () async {
          calls++;
          if (calls == 1) throw MissingPluginException('no platform');
          return PackageInfo(
            appName: 'remote_control_device',
            packageName: 'com.example.remote_control_device',
            version: '1.4.0',
            buildNumber: '42',
          );
        },
      );

      expect(await source.read(), AppBuildInfo.unknown);
      expect(
        await source.read(),
        const AppBuildInfo(version: '1.4.0', buildNumber: '42'),
      );
      // Known now: not asked again.
      await source.read();
      expect(calls, 2);
    });

    test('empty strings are unknown, not values', () async {
      final source = PackageInfoAppBuildSource(
        packageInfo: () async => PackageInfo(
          appName: '',
          packageName: '',
          version: '',
          buildNumber: '',
        ),
      );

      expect(await source.read(), AppBuildInfo.unknown);
    });
  });
}
