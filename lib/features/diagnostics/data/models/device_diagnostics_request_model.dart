import 'package:remote_control_device/features/diagnostics/domain/entities/device_diagnostics.dart';

/// Body of `POST /device/diagnostics`.
///
/// Only the four readings the contract lists, and only those with a value: a
/// `null` would be accepted (it keeps the stored value, exactly like an absent
/// field), but leaving it out says the same with less. Anything else — a
/// `deviceId`, a `publicId`, a token, a client timestamp — is a `400` by
/// contract, and there is no field here to put it in.
class DeviceDiagnosticsRequestModel {
  const DeviceDiagnosticsRequestModel(this._diagnostics);

  final DeviceDiagnostics _diagnostics;

  /// The keys this body can ever carry.
  static const Set<String> contractKeys = {
    'appVersion',
    'appBuildNumber',
    'batteryLevel',
    'isCharging',
  };

  Map<String, dynamic> toJson() => {
    'appVersion': ?_diagnostics.appVersion,
    // A string, as `package_info_plus` gives it: the contract refuses a JSON
    // number here.
    'appBuildNumber': ?_diagnostics.appBuildNumber,
    'batteryLevel': ?_diagnostics.batteryLevel,
    'isCharging': ?_diagnostics.isCharging,
  };
}
