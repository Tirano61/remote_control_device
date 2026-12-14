import 'package:dio/dio.dart';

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

/// The wait the backend asks for, when [error] is its rate-limit answer:
///
/// ```text
/// HTTP 429
/// body decoded as a JSON object
/// body.code == DEVICE_DIAGNOSTICS_RATE_LIMITED
/// body.retryAfterSeconds   integer >= 1  (otherwise the fallback)
/// ```
///
/// `null` for anything else — notably a `429` without the code, which comes
/// from something in front of the backend (a tunnel, a proxy) and is handled
/// as any other transient answer. There is no `Retry-After` header in the
/// contract, so none is read.
Duration? diagnosticsRetryAfter(DioException error) {
  if (error.type != DioExceptionType.badResponse) return null;
  final response = error.response;
  if (response == null || response.statusCode != 429) return null;
  final body = response.data;
  if (body is! Map || body['code'] != diagnosticsRateLimitedCode) return null;
  final seconds = body['retryAfterSeconds'];
  if (seconds is int && seconds >= 1) return Duration(seconds: seconds);
  return diagnosticsRateLimitFallback;
}
