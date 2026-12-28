import 'package:equatable/equatable.dart';

/// What asking Android about one package told us.
///
/// Three answers, never two: a query that failed says nothing about whether
/// the application is there, and is never reported as its absence.
sealed class ApplicationCheck extends Equatable {
  const ApplicationCheck(this.packageId);

  final String packageId;

  @override
  List<Object?> get props => [packageId];
}

final class ApplicationInstalled extends ApplicationCheck {
  const ApplicationInstalled(
    super.packageId, {
    this.versionName,
    this.versionCode,
  });

  /// As Android gives them; `null` when it gives none.
  final String? versionName;
  final String? versionCode;

  @override
  List<Object?> get props => [packageId, versionName, versionCode];
}

final class ApplicationNotDetected extends ApplicationCheck {
  const ApplicationNotDetected(super.packageId);
}

final class ApplicationCheckFailed extends ApplicationCheck {
  const ApplicationCheckFailed(super.packageId);
}
