import 'package:dio/dio.dart';
import 'package:remote_control_device/core/network/rate_limit_answer.dart';

/// The application error code of the `429` `POST /device/diagnostics` answers
/// when the device publishes too often (`docs/backend/ENDPOINTS.md`,
/// "Application error codes").
const String diagnosticsRateLimitedCode = 'DEVICE_DIAGNOSTICS_RATE_LIMITED';

/// How long to wait when the `429` carries the code but no usable
/// `retryAfterSeconds`. The contract always sends one; this only keeps a
/// malformed answer from turning into an immediate retry.
const Duration diagnosticsRateLimitFallback = Duration(seconds: 60);

/// The backend refused a publication because this device published too
/// often. Nothing was stored, and the next one is accepted after [retryAfter].
///
/// Not an `ApiException`: it is not a failure of the call to be reported to
/// anybody, only a time to wait, and only diagnostics can receive it.
final class DiagnosticsRateLimitedException implements Exception {
  const DiagnosticsRateLimitedException(this.retryAfter);

  final Duration retryAfter;

  @override
  String toString() =>
      'DiagnosticsRateLimitedException(${retryAfter.inSeconds} s)';
}

/// The wait the backend asks for, when [error] is its rate-limit answer; see
/// [rateLimitWait].
Duration? diagnosticsRetryAfter(DioException error) => rateLimitWait(
  error,
  code: diagnosticsRateLimitedCode,
  fallback: diagnosticsRateLimitFallback,
);
