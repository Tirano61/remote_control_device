import 'package:remote_control_device/features/diagnostics/domain/entities/device_diagnostics.dart';
import 'package:remote_control_device/features/diagnostics/domain/entities/diagnostics_publication.dart';

/// `POST /device/diagnostics`, with the device's own Device JWT.
abstract interface class DeviceDiagnosticsRepository {
  /// Sends [diagnostics] once (twice if the Device JWT had to be renewed) and
  /// says how it ended. Never throws.
  Future<DiagnosticsPublication> publish(DeviceDiagnostics diagnostics);
}
