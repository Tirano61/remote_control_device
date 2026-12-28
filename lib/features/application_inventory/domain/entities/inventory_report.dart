import 'package:equatable/equatable.dart';
import 'package:remote_control_device/core/error/failures.dart';

/// How one attempt to report the inventory ended.
sealed class InventoryReport extends Equatable {
  const InventoryReport();

  @override
  List<Object?> get props => const [];
}

/// `200`. With [applied] `false` the backend had already stored one it
/// received later, and nothing of this one: not an error, and not retried.
final class InventoryProcessed extends InventoryReport {
  const InventoryProcessed({required this.applied});

  final bool applied;

  @override
  List<Object?> get props => [applied];
}

/// `429 DEVICE_APPLICATIONS_RATE_LIMITED`. Nothing was stored.
final class InventoryRateLimited extends InventoryReport {
  const InventoryRateLimited(this.retryAfter);

  final Duration retryAfter;

  @override
  List<Object?> get props => [retryAfter];
}

/// `400 DEVICE_APPLICATIONS_UNKNOWN_PACKAGE`: this version checks packages the
/// backend's catalog does not have. Nothing was stored, not even the known
/// ones, and the same inventory would be refused again.
final class InventoryPackagesUnknown extends InventoryReport {
  const InventoryPackagesUnknown(this.packageIds);

  /// Only packages this device sent.
  final List<String> packageIds;

  @override
  List<Object?> get props => [packageIds];
}

/// The request never left: no Device JWT, or the authorisation it started
/// under was withdrawn.
final class InventoryNotSent extends InventoryReport {
  const InventoryNotSent();
}

/// Any other ending, as the categories the rest of the application uses.
final class InventoryFailed extends InventoryReport {
  const InventoryFailed(this.failure);

  final Failure failure;

  @override
  List<Object?> get props => [failure];
}
