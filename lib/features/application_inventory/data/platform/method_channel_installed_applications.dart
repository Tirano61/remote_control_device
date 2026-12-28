import 'package:flutter/services.dart';
import 'package:remote_control_device/features/application_inventory/domain/entities/application_check.dart';
import 'package:remote_control_device/features/application_inventory/domain/services/installed_applications.dart';

/// [InstalledApplications] over Android's `ApplicationInventoryChannel`, which
/// holds the list of packages.
class MethodChannelInstalledApplications implements InstalledApplications {
  MethodChannelInstalledApplications({
    MethodChannel methods = const MethodChannel(methodChannelName),
    EventChannel changes = const EventChannel(changesChannelName),
  }) : _methods = methods,
       _changes = changes.receiveBroadcastStream();

  static const String methodChannelName = 'remote_control_device/applications';
  static const String changesChannelName =
      'remote_control_device/application_changes';

  final MethodChannel _methods;
  final Stream<void> _changes;

  @override
  Stream<void> get changes => _changes;

  @override
  Future<List<ApplicationCheck>> check() async {
    try {
      final results = await _methods.invokeListMethod<Object?>('check');
      return [for (final result in results ?? const []) _parse(result)];
    } on Object {
      return const [];
    }
  }

  /// Anything that is not one of the two clear answers is a failed check.
  static ApplicationCheck _parse(Object? result) {
    final map = result is Map ? result : const <Object?, Object?>{};
    final packageId = map['packageId'];
    if (packageId is! String) return const ApplicationCheckFailed('');
    String? text(String key) => map[key] is String ? map[key] as String : null;
    return switch (map['status']) {
      'installed' => ApplicationInstalled(
        packageId,
        versionName: text('versionName'),
        versionCode: text('versionCode'),
      ),
      'notDetected' => ApplicationNotDetected(packageId),
      _ => ApplicationCheckFailed(packageId),
    };
  }
}
