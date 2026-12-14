import 'package:equatable/equatable.dart';

/// The version of the application that is actually installed, as the platform
/// reports it — never a value compiled into the code.
///
/// On Android `1.4.0+42` in `pubspec.yaml` becomes `versionName` `1.4.0`
/// ([version]) and `versionCode` `42` ([buildNumber]), and those are what the
/// package manager answers for the installed APK.
final class AppBuildInfo extends Equatable {
  const AppBuildInfo({this.version, this.buildNumber});

  /// The platform could not say.
  static const AppBuildInfo unknown = AppBuildInfo();

  /// `versionName`, e.g. `1.4.0`. `null` when unavailable.
  final String? version;

  /// `versionCode` as decimal text, e.g. `42`. `null` when unavailable.
  final String? buildNumber;

  @override
  List<Object?> get props => [version, buildNumber];

  @override
  String toString() => 'AppBuildInfo(${version ?? '?'}+${buildNumber ?? '?'})';
}
