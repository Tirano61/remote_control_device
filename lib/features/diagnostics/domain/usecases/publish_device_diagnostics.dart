import 'package:remote_control_device/features/diagnostics/domain/entities/battery_reading.dart';
import 'package:remote_control_device/features/diagnostics/domain/entities/device_diagnostics.dart';
import 'package:remote_control_device/features/diagnostics/domain/entities/diagnostics_publication.dart';
import 'package:remote_control_device/features/diagnostics/domain/repositories/device_diagnostics_repository.dart';
import 'package:remote_control_device/features/diagnostics/domain/services/app_build_source.dart';

/// Gathers what is known right now and publishes it.
///
/// Every publication carries everything known — the installed version and
/// build, and the battery reading it is handed — rather than only what
/// changed. The contract makes a repeated value harmless, and a complete
/// publication is what lets a lost or superseded one be made good by the next.
///
/// It decides nothing about *when*: that is `DiagnosticsReporter`'s job.
class PublishDeviceDiagnostics {
  const PublishDeviceDiagnostics({
    required AppBuildSource appBuild,
    required DeviceDiagnosticsRepository repository,
  }) : _appBuild = appBuild,
       _repository = repository;

  final AppBuildSource _appBuild;
  final DeviceDiagnosticsRepository _repository;

  Future<DiagnosticsPublication> call({
    BatteryReading battery = BatteryReading.unknown,
  }) async {
    final diagnostics = DeviceDiagnostics.fromReadings(
      app: await _appBuild.read(),
      battery: battery,
    );
    if (diagnostics.isEmpty) return const DiagnosticsNothingToPublish();
    return _repository.publish(diagnostics);
  }
}
