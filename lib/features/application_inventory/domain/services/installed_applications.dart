import 'package:remote_control_device/features/application_inventory/domain/entities/application_check.dart';

/// Port to Android's package manager, limited to the Balanzas Hook
/// applications this version declares.
abstract interface class InstalledApplications {
  /// One result per declared package. Never throws: a platform that cannot
  /// answer at all gives an empty list, which is not an inventory.
  Future<List<ApplicationCheck>> check();

  /// One of those packages was installed, updated or removed. Broadcast, and
  /// watched only while somebody listens.
  Stream<void> get changes;
}

/// A platform without a package manager (a unit test on the host).
final class NoInstalledApplications implements InstalledApplications {
  const NoInstalledApplications();

  @override
  Future<List<ApplicationCheck>> check() async => const [];

  @override
  Stream<void> get changes => const Stream<void>.empty();
}
