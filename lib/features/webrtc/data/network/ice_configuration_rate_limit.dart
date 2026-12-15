import 'package:dio/dio.dart';
import 'package:remote_control_device/core/network/rate_limit_answer.dart';

/// The application error code of the `429` the ice-config endpoints answer
/// (`docs/backend/ENDPOINTS.md`, "Application error codes").
const String iceConfigurationRateLimitedCode = 'ICE_CONFIG_RATE_LIMITED';

/// How long to wait when the `429` carries the code but no usable
/// `retryAfterSeconds`: the interval at which the backend gives the device one
/// more request.
const Duration iceConfigurationRateLimitFallback = Duration(seconds: 3);

/// The backend refused a request because this device made too many. Nothing was
/// issued, and the next one is accepted after [retryAfter].
final class IceConfigurationRateLimitedException implements Exception {
  const IceConfigurationRateLimitedException(this.retryAfter);

  final Duration retryAfter;

  @override
  String toString() =>
      'IceConfigurationRateLimitedException(${retryAfter.inSeconds} s)';
}

/// The wait the backend asks for, when [error] is its rate-limit answer; see
/// [rateLimitWait].
Duration? iceConfigurationRetryAfter(DioException error) => rateLimitWait(
  error,
  code: iceConfigurationRateLimitedCode,
  fallback: iceConfigurationRateLimitFallback,
);
