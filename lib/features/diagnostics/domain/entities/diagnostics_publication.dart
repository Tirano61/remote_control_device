import 'package:equatable/equatable.dart';
import 'package:remote_control_device/core/error/failures.dart';
import 'package:remote_control_device/features/diagnostics/domain/entities/device_diagnostics.dart';

/// How one attempt to publish diagnostics ended.
///
/// A sealed set rather than a `Result`, because two of its outcomes are not
/// failures in the application's sense: a `429` comes with the time to wait,
/// and a publication that never left carries no failure at all.
sealed class DiagnosticsPublication extends Equatable {
  const DiagnosticsPublication();

  @override
  List<Object?> get props => const [];
}

/// `200`. The backend processed the publication.
///
/// [applied] `false` is the contract's "superseded": the backend had already
/// stored a publication it received later, so nothing of this one was stored.
/// It is not an error and is never retried; the next publication brings the
/// values.
final class DiagnosticsPublished extends DiagnosticsPublication {
  const DiagnosticsPublished({required this.sent, required this.applied});

  /// Exactly what went on the wire.
  final DeviceDiagnostics sent;

  final bool applied;

  @override
  List<Object?> get props => [sent, applied];
}

/// Nothing was known, so nothing was sent: `{}` is a `400` by contract.
final class DiagnosticsNothingToPublish extends DiagnosticsPublication {
  const DiagnosticsNothingToPublish();
}

/// `429 DEVICE_DIAGNOSTICS_RATE_LIMITED`. Nothing was stored; the backend
/// accepts the next publication after [retryAfter].
final class DiagnosticsRateLimited extends DiagnosticsPublication {
  const DiagnosticsRateLimited(this.retryAfter);

  final Duration retryAfter;

  @override
  List<Object?> get props => [retryAfter];
}

/// The request never left: there was no Device JWT, or the authorisation it
/// started under was withdrawn before it could be sent (or sent again after a
/// renewal). Nothing reached the backend, and nothing was learnt about it.
final class DiagnosticsNotSent extends DiagnosticsPublication {
  const DiagnosticsNotSent();
}

/// Any other ending, as the categories the rest of the application uses.
final class DiagnosticsFailed extends DiagnosticsPublication {
  const DiagnosticsFailed(this.failure);

  final Failure failure;

  @override
  List<Object?> get props => [failure];
}
