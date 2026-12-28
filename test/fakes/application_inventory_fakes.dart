import 'dart:async';

import 'package:remote_control_device/features/application_inventory/domain/entities/application_check.dart';
import 'package:remote_control_device/features/application_inventory/domain/entities/application_inventory.dart';
import 'package:remote_control_device/features/application_inventory/domain/entities/inventory_report.dart';
import 'package:remote_control_device/features/application_inventory/domain/repositories/device_applications_repository.dart';
import 'package:remote_control_device/features/application_inventory/domain/services/installed_applications.dart';

const String jaguarId = 'com.dramirez.jaguar2';
const String remotoId = 'com.dramirez.st.remoto';
const String yaguarId = 'com.dramirez.yaguar';

ApplicationInstalled jaguar([String version = '3.4.1', String code = '18']) =>
    ApplicationInstalled(jaguarId, versionName: version, versionCode: code);

/// Jaguar BT installed, the other two not.
List<ApplicationCheck> tabletChecks([ApplicationCheck? first]) => [
  first ?? jaguar(),
  const ApplicationNotDetected(remotoId),
  const ApplicationNotDetected(yaguarId),
];

/// Android's package manager, as the channel reports it.
class FakeInstalledApplications implements InstalledApplications {
  FakeInstalledApplications([List<ApplicationCheck>? checks])
    : checks = checks ?? tabletChecks();

  List<ApplicationCheck> checks;
  int checkCount = 0;

  /// When set, a check waits for it and then answers what was installed when
  /// it was asked.
  Completer<void>? gate;

  final StreamController<void> _changes = StreamController<void>.broadcast();

  bool get isWatching => _changes.hasListener;

  @override
  Future<List<ApplicationCheck>> check() async {
    checkCount++;
    final answer = checks;
    await gate?.future;
    return answer;
  }

  @override
  Stream<void> get changes => _changes.stream;

  /// A package was installed, updated or removed. [checks] `null` leaves what
  /// is installed as it was.
  Future<void> change([List<ApplicationCheck>? checks]) async {
    if (checks != null) this.checks = checks;
    _changes.add(null);
    await Future<void>.delayed(Duration.zero);
  }

  Future<void> close() => _changes.close();
}

/// Records every inventory and answers from a script; when it is empty, the
/// inventory is applied. With [hold] set, each waits for [release].
class FakeDeviceApplicationsRepository implements DeviceApplicationsRepository {
  final List<ApplicationInventory> sent = [];
  final List<InventoryReport> answers = [];

  bool hold = false;
  final List<Completer<InventoryReport>> _held = [];

  int inFlight = 0;
  int maxInFlight = 0;

  @override
  Future<InventoryReport> report(ApplicationInventory inventory) async {
    sent.add(inventory);
    inFlight++;
    if (inFlight > maxInFlight) maxInFlight = inFlight;
    try {
      if (hold) {
        final completer = Completer<InventoryReport>();
        _held.add(completer);
        return await completer.future;
      }
      if (answers.isNotEmpty) return answers.removeAt(0);
      return const InventoryProcessed(applied: true);
    } finally {
      inFlight--;
    }
  }

  void release([
    InventoryReport answer = const InventoryProcessed(applied: true),
  ]) => _held.removeAt(0).complete(answer);
}
