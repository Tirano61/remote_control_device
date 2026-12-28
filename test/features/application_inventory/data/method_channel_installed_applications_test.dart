import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:remote_control_device/features/application_inventory/data/platform/method_channel_installed_applications.dart';
import 'package:remote_control_device/features/application_inventory/domain/entities/application_check.dart';

import '../../../fakes/application_inventory_fakes.dart';

void main() {
  final messenger =
      TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;
  const methods = MethodChannel(
    MethodChannelInstalledApplications.methodChannelName,
  );
  const changes = EventChannel(
    MethodChannelInstalledApplications.changesChannelName,
  );

  tearDown(() {
    messenger
      ..setMockMethodCallHandler(methods, null)
      ..setMockStreamHandler(changes, null);
  });

  Future<List<ApplicationCheck>> answering(Object? Function() answer) {
    messenger.setMockMethodCallHandler(methods, (call) async {
      expect(call.method, 'check');
      return answer();
    });
    return MethodChannelInstalledApplications().check();
  }

  test('installed, not detected and failed', () async {
    expect(
      await answering(
        () => [
          {
            'packageId': jaguarId,
            'status': 'installed',
            'versionName': '3.4.1',
            'versionCode': '18',
          },
          {
            'packageId': remotoId,
            'status': 'installed',
            'versionName': null,
            'versionCode': '53',
          },
          {'packageId': yaguarId, 'status': 'notDetected'},
          {'packageId': 'com.dramirez.st7mixer', 'status': 'failed'},
        ],
      ),
      [
        jaguar(),
        const ApplicationInstalled(remotoId, versionCode: '53'),
        const ApplicationNotDetected(yaguarId),
        const ApplicationCheckFailed('com.dramirez.st7mixer'),
      ],
    );
  });

  test('anything else is a failed check, never an absence', () async {
    expect(
      await answering(
        () => [
          {'packageId': jaguarId, 'status': 'new status'},
          {'packageId': jaguarId},
          {'status': 'installed'},
          'nonsense',
        ],
      ),
      everyElement(isA<ApplicationCheckFailed>()),
    );
  });

  test('a platform that fails or is not there answers nothing', () async {
    expect(
      await answering(() => throw PlatformException(code: 'dead')),
      isEmpty,
    );
    messenger.setMockMethodCallHandler(methods, null);
    expect(await MethodChannelInstalledApplications().check(), isEmpty);
  });

  test('changes are watched only while somebody listens', () async {
    final log = <String>[];
    MockStreamHandlerEventSink? sink;
    messenger.setMockStreamHandler(
      changes,
      MockStreamHandler.inline(
        onListen: (_, events) {
          log.add('listen');
          sink = events;
        },
        onCancel: (_) => log.add('cancel'),
      ),
    );
    final applications = MethodChannelInstalledApplications();
    expect(log, isEmpty);
    var heard = 0;
    final subscription = applications.changes.listen((_) => heard++);
    await Future<void>.delayed(Duration.zero);
    sink!.success(null);
    await Future<void>.delayed(Duration.zero);
    expect(heard, 1);
    await subscription.cancel();
    expect(log, ['listen', 'cancel']);
  });
}
