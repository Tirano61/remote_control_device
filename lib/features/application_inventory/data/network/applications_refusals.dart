import 'package:dio/dio.dart';
import 'package:remote_control_device/core/network/rate_limit_answer.dart';

/// The two application error codes of `PUT /device/applications`
/// (`docs/backend/ENDPOINTS.md`, "Application error codes").
const String applicationsRateLimitedCode = 'DEVICE_APPLICATIONS_RATE_LIMITED';
const String applicationsUnknownPackageCode =
    'DEVICE_APPLICATIONS_UNKNOWN_PACKAGE';

/// How long to wait when the `429` carries the code but no usable
/// `retryAfterSeconds`.
const Duration applicationsRateLimitFallback = Duration(seconds: 60);

final class ApplicationsRateLimitedException implements Exception {
  const ApplicationsRateLimitedException(this.retryAfter);

  final Duration retryAfter;
}

final class ApplicationsUnknownPackageException implements Exception {
  const ApplicationsUnknownPackageException(this.packageIds);

  final List<String> packageIds;
}

/// The contract's own refusal behind [error], or `null` when it is anything
/// else.
///
/// [sent] are the packages of the request. The unknown ones are kept only if
/// they are among them, so nothing but our own package ids can reach a log.
Exception? applicationsRefusal(DioException error, {required Set<String> sent}) {
  final wait = rateLimitWait(
    error,
    code: applicationsRateLimitedCode,
    fallback: applicationsRateLimitFallback,
  );
  if (wait != null) return ApplicationsRateLimitedException(wait);

  final response = error.response;
  final body = response?.data;
  if (response?.statusCode != 400 ||
      body is! Map ||
      body['code'] != applicationsUnknownPackageCode) {
    return null;
  }
  final unknown = body['unknownPackageIds'];
  return ApplicationsUnknownPackageException([
    if (unknown is List)
      for (final packageId in unknown)
        if (packageId is String && sent.contains(packageId)) packageId,
  ]);
}
