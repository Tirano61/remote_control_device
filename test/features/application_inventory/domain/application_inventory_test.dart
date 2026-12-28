import 'package:flutter_test/flutter_test.dart';
import 'package:remote_control_device/features/application_inventory/domain/entities/application_check.dart';
import 'package:remote_control_device/features/application_inventory/domain/entities/application_inventory.dart';

import '../../../fakes/application_inventory_fakes.dart';

void main() {
  ReportedApplication only(ApplicationCheck check) =>
      ApplicationInventory.fromChecks([check])!.applications.single;

  test('installed carries its version; not detected carries none', () {
    final inventory = ApplicationInventory.fromChecks(tabletChecks())!;

    expect(inventory.installedCount, 1);
    expect(inventory.applications, const [
      ReportedApplication(
        packageId: jaguarId,
        installed: true,
        versionName: '3.4.1',
        versionCode: '18',
      ),
      ReportedApplication(packageId: remotoId, installed: false),
      ReportedApplication(packageId: yaguarId, installed: false),
    ]);
  });

  test('one failed check: no inventory at all, rather than a false absence', () {
    expect(
      ApplicationInventory.fromChecks([
        ...tabletChecks(),
        const ApplicationCheckFailed('com.dramirez.st7mixer'),
      ]),
      isNull,
    );
    expect(ApplicationInventory.fromChecks(const []), isNull);
  });

  test('the order Android answers in does not make it a different inventory',
      () {
    expect(
      ApplicationInventory.fromChecks(tabletChecks().reversed),
      ApplicationInventory.fromChecks(tabletChecks()),
    );
  });

  test('a version the backend would refuse is unknown, and still installed',
      () {
    for (final name in [null, '', ' 3.4', '3.4 ', 'a\nb', 'a\u200bb', '9' * 65]) {
      final app = only(
        ApplicationInstalled(jaguarId, versionName: name, versionCode: '18'),
      );
      expect(app.installed, isTrue);
      expect(app.versionName, isNull, reason: '"$name"');
      expect(app.versionCode, '18');
    }
    for (final code in [null, '', '-1', '018', '1.0', '1' * 20]) {
      final app = only(
        ApplicationInstalled(jaguarId, versionName: '1', versionCode: code),
      );
      expect(app.versionCode, isNull, reason: '"$code"');
    }
  });

  test('versions the backend accepts go as they are', () {
    for (final name in ['3.4.1', '1.0.25-beta', 'versión 2 (nueva)', '9' * 64]) {
      expect(only(ApplicationInstalled(jaguarId, versionName: name)).versionName,
          name);
    }
    for (final code in ['0', '18', '9223372036854775807']) {
      expect(only(ApplicationInstalled(jaguarId, versionCode: code)).versionCode,
          code);
    }
  });
}
