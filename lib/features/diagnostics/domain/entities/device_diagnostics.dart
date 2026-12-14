import 'package:equatable/equatable.dart';
import 'package:remote_control_device/features/diagnostics/domain/entities/app_build_info.dart';
import 'package:remote_control_device/features/diagnostics/domain/entities/battery_reading.dart';

/// One diagnostics publication: the readings `POST /device/diagnostics`
/// accepts, each already checked against the contract
/// (`docs/backend/ENDPOINTS.md`, "POST /device/diagnostics").
///
/// A reading that is unknown, or that the backend would reject, is `null`
/// here and absent on the wire. The contract makes that safe — a field that is
/// not sent keeps its stored value — and it is what keeps one odd value (a
/// build name with a space, a level of `-1`) from costing the whole
/// publication a `400`.
///
/// It carries readings and nothing else: no device id, no public id, no
/// credential, no token, no client time. The device is the one of the Device
/// JWT, and the time is the backend's.
final class DeviceDiagnostics extends Equatable {
  const DeviceDiagnostics._({
    this.appVersion,
    this.appBuildNumber,
    this.batteryLevel,
    this.isCharging,
  });

  /// Builds the publication from what the platform reported, dropping every
  /// value the contract would refuse.
  factory DeviceDiagnostics.fromReadings({
    AppBuildInfo app = AppBuildInfo.unknown,
    BatteryReading battery = BatteryReading.unknown,
  }) {
    final version = app.version;
    final build = app.buildNumber;
    final level = battery.level;
    return DeviceDiagnostics._(
      appVersion: version != null && isValidAppVersion(version)
          ? version
          : null,
      appBuildNumber: build != null && isValidAppBuildNumber(build)
          ? build
          : null,
      batteryLevel: level != null && isValidBatteryLevel(level) ? level : null,
      isCharging: battery.isCharging,
    );
  }

  /// `versionName`, 1–64 characters of one-line printable text.
  final String? appVersion;

  /// `versionCode` as text, 1–32 characters of `0-9 A-Z a-z . _ + -`.
  final String? appBuildNumber;

  /// Battery percentage, `0`–`100`.
  final int? batteryLevel;

  /// `true` only while Android reports `CHARGING`; see
  /// [BatteryChargeStatus.isCharging].
  final bool? isCharging;

  /// Nothing to publish: the contract answers `400` to a body without a
  /// single value.
  bool get isEmpty =>
      appVersion == null &&
      appBuildNumber == null &&
      batteryLevel == null &&
      isCharging == null;

  static const int appVersionMaxLength = 64;
  static const int appBuildNumberMaxLength = 32;

  /// The backend's own pattern for `appVersion`
  /// (`DIAGNOSTICS_APP_VERSION_PATTERN`): no control or format character
  /// (`\p{C}`, which includes bidi overrides and zero-width characters), no
  /// line or paragraph separator, no whitespace at either end.
  static final RegExp _appVersionPattern = RegExp(
    r'^[^\s\p{C}](?:[^\p{C}\p{Zl}\p{Zp}]*[^\s\p{C}])?$',
    unicode: true,
  );

  static final RegExp _appBuildNumberPattern = RegExp(r'^[0-9A-Za-z._+-]+$');

  /// Whether the backend accepts [value] as `appVersion`.
  ///
  /// The length is counted in UTF-16 code units, which is never fewer than the
  /// characters the backend counts: anything that passes here passes there.
  static bool isValidAppVersion(String value) =>
      value.isNotEmpty &&
      value.length <= appVersionMaxLength &&
      _appVersionPattern.hasMatch(value);

  /// Whether the backend accepts [value] as `appBuildNumber`.
  static bool isValidAppBuildNumber(String value) =>
      value.isNotEmpty &&
      value.length <= appBuildNumberMaxLength &&
      _appBuildNumberPattern.hasMatch(value);

  static bool isValidBatteryLevel(int value) => value >= 0 && value <= 100;

  @override
  List<Object?> get props => [appVersion, appBuildNumber, batteryLevel, isCharging];

  @override
  String toString() =>
      'DeviceDiagnostics(app ${appVersion ?? '-'}+${appBuildNumber ?? '-'}, '
      'battery ${batteryLevel ?? '-'}%, charging ${isCharging ?? '-'})';
}
