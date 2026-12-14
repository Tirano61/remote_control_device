import 'package:remote_control_device/features/diagnostics/domain/entities/app_build_info.dart';

/// Port to the platform's description of the installed application.
abstract interface class AppBuildSource {
  /// The installed version and build. Never throws: what cannot be read is
  /// `null` in the answer.
  Future<AppBuildInfo> read();
}
