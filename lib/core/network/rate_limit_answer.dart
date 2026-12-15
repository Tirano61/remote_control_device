import 'package:dio/dio.dart';

/// The wait the backend asks for, when [error] is the rate-limit answer an
/// endpoint documents:
///
/// ```text
/// HTTP 429
/// body decoded as a JSON object
/// body.code == code
/// body.retryAfterSeconds   integer >= 1  (otherwise the fallback)
/// ```
///
/// `null` for anything else — notably a `429` without the code, which comes
/// from something in front of the backend (a tunnel, a proxy) and is handled
/// as any other transient answer. There is no `Retry-After` header in the
/// contract, so none is read.
Duration? rateLimitWait(
  DioException error, {
  required String code,
  required Duration fallback,
}) {
  if (error.type != DioExceptionType.badResponse) return null;
  final response = error.response;
  if (response == null || response.statusCode != 429) return null;
  final body = response.data;
  if (body is! Map || body['code'] != code) return null;
  final seconds = body['retryAfterSeconds'];
  if (seconds is int && seconds >= 1) return Duration(seconds: seconds);
  return fallback;
}
