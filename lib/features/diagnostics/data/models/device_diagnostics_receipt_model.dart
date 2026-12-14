import 'package:remote_control_device/features/device/data/models/json_parsing.dart';

/// The `200` of `POST /device/diagnostics`:
///
/// ```json
/// { "applied": true, "diagnostics": { ... } }
/// ```
///
/// Only `applied` is read. `diagnostics` is what the backend now shows the
/// technicians; the tablet has no use for it, and depending on its shape would
/// only make a harmless change to it a failure here.
class DeviceDiagnosticsReceiptModel {
  const DeviceDiagnosticsReceiptModel({required this.applied});

  /// Throws a `ServerApiException` when `applied` is not a boolean: a `200`
  /// that does not look like the backend's — a captive portal's page, say —
  /// proves nothing was processed.
  factory DeviceDiagnosticsReceiptModel.fromJson(Map<String, dynamic> json) =>
      DeviceDiagnosticsReceiptModel(applied: json.requireBool('applied'));

  final bool applied;
}
