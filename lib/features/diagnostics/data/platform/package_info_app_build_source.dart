import 'package:package_info_plus/package_info_plus.dart';
import 'package:remote_control_device/features/diagnostics/domain/entities/app_build_info.dart';
import 'package:remote_control_device/features/diagnostics/domain/services/app_build_source.dart';

/// [AppBuildSource] over `package_info_plus`, the plugin the enrollment
/// already uses for the same version name.
///
/// On Android it asks the package manager about the APK that is installed:
/// `version` is its `versionName` and `buildNumber` its `versionCode` as
/// decimal text — what `flutter build --build-name/--build-number` (or
/// `pubspec.yaml`'s `1.4.0+42`) put there. Nothing is read from
/// `pubspec.yaml` at run time, and nothing is hard-coded.
///
/// An installed APK does not change under a running process (an update
/// restarts it), so the first answer is kept. A failure is not kept: the next
/// publication asks again.
class PackageInfoAppBuildSource implements AppBuildSource {
  PackageInfoAppBuildSource({Future<PackageInfo> Function()? packageInfo})
    : _packageInfo = packageInfo ?? PackageInfo.fromPlatform;

  final Future<PackageInfo> Function() _packageInfo;
  AppBuildInfo? _known;

  @override
  Future<AppBuildInfo> read() async {
    final known = _known;
    if (known != null) return known;
    try {
      final info = await _packageInfo();
      return _known = AppBuildInfo(
        version: _nonEmpty(info.version),
        buildNumber: _nonEmpty(info.buildNumber),
      );
    } on Object {
      // Never a reason not to publish the rest: the battery goes without it.
      return AppBuildInfo.unknown;
    }
  }

  static String? _nonEmpty(String value) => value.isEmpty ? null : value;
}
