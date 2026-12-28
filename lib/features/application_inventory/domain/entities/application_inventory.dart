import 'package:equatable/equatable.dart';
import 'package:remote_control_device/features/application_inventory/domain/entities/application_check.dart';

/// One application of an [ApplicationInventory]: found or not, and its version
/// when it was found and the version is one the backend accepts.
final class ReportedApplication extends Equatable {
  const ReportedApplication({
    required this.packageId,
    required this.installed,
    this.versionName,
    this.versionCode,
  });

  final String packageId;
  final bool installed;
  final String? versionName;
  final String? versionCode;

  @override
  List<Object?> get props => [packageId, installed, versionName, versionCode];
}

/// Everything this version of the application checks, each with its result:
/// the body of `PUT /device/applications` (`docs/backend/ENDPOINTS.md`).
///
/// It is always **complete**. Each inventory replaces the previous one whole
/// and a package left out of it stops being known, so there is no way to send
/// "this one could not be checked": [fromChecks] gives none instead, and the
/// backend keeps the last one it has.
final class ApplicationInventory extends Equatable {
  const ApplicationInventory._(this.applications);

  /// `null` when any check failed, or there is none at all.
  static ApplicationInventory? fromChecks(Iterable<ApplicationCheck> checks) {
    final applications = <ReportedApplication>[];
    for (final check in checks) {
      switch (check) {
        case ApplicationCheckFailed():
          return null;
        case ApplicationNotDetected(:final packageId):
          applications.add(
            ReportedApplication(packageId: packageId, installed: false),
          );
        case ApplicationInstalled(
          :final packageId,
          :final versionName,
          :final versionCode,
        ):
          applications.add(
            ReportedApplication(
              packageId: packageId,
              installed: true,
              versionName: _acceptedOrNull(versionName, isValidVersionName),
              versionCode: _acceptedOrNull(versionCode, isValidVersionCode),
            ),
          );
      }
    }
    if (applications.isEmpty) return null;
    // One order, so that two inventories saying the same are equal.
    applications.sort((a, b) => a.packageId.compareTo(b.packageId));
    return ApplicationInventory._(List.unmodifiable(applications));
  }

  final List<ReportedApplication> applications;

  int get installedCount =>
      applications.where((application) => application.installed).length;

  static const int versionNameMaxLength = 64;

  /// The backend's own rule: one line of printable text, no whitespace at
  /// either end. A value it would refuse costs the whole inventory a `400`, so
  /// it is sent as unknown instead.
  static final RegExp _versionNamePattern = RegExp(
    r'^[^\s\p{C}](?:[^\p{C}\p{Zl}\p{Zp}]*[^\s\p{C}])?$',
    unicode: true,
  );
  static final RegExp _versionCodePattern = RegExp(r'^(?:0|[1-9][0-9]{0,18})$');

  static bool isValidVersionName(String value) =>
      value.length <= versionNameMaxLength &&
      _versionNamePattern.hasMatch(value);

  static bool isValidVersionCode(String value) =>
      _versionCodePattern.hasMatch(value);

  static String? _acceptedOrNull(String? value, bool Function(String) valid) =>
      value != null && valid(value) ? value : null;

  @override
  List<Object?> get props => [applications];
}
