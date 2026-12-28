import 'package:dio/dio.dart';
import 'package:remote_control_device/core/network/api_client.dart';
import 'package:remote_control_device/core/network/api_exception.dart';
import 'package:remote_control_device/core/network/device_auth_interceptor.dart';
import 'package:remote_control_device/core/network/rate_limit_answer.dart';
import 'package:remote_control_device/features/device/data/models/json_parsing.dart';

/// The application error code of `PUT /device/alias`.
const String deviceAliasRateLimitedCode = 'DEVICE_ALIAS_RATE_LIMITED';

/// How long to wait when the `429` carries the code but no usable
/// `retryAfterSeconds`: over the 6 s the contract gives back one change in.
const Duration deviceAliasRateLimitFallback = Duration(seconds: 10);

final class DeviceAliasRateLimitedException implements Exception {
  const DeviceAliasRateLimitedException(this.retryAfter);

  final Duration retryAfter;
}

abstract interface class DeviceAliasRemoteDataSource {
  /// The alias as stored. Throws [DeviceAliasRateLimitedException], or an
  /// `ApiException` for every other failure.
  Future<String?> save(String? alias);
}

class DeviceAliasRemoteDataSourceImpl implements DeviceAliasRemoteDataSource {
  const DeviceAliasRemoteDataSourceImpl(this._client);

  /// Device JWT required. The device is the token's; the body names none.
  static const String path = '/device/alias';

  final ApiClient _client;

  @override
  Future<String?> save(String? alias) => ApiClient.guard(() async {
    final Response<dynamic> response;
    try {
      response = await _client.dio.put<dynamic>(
        path,
        // Always present: a body without it is a 400, not a removal.
        data: {'alias': alias},
        options: Options(extra: DeviceAuthInterceptor.requiresDeviceAuth),
      );
    } on DioException catch (error) {
      final wait = rateLimitWait(
        error,
        code: deviceAliasRateLimitedCode,
        fallback: deviceAliasRateLimitFallback,
      );
      if (wait != null) throw DeviceAliasRateLimitedException(wait);
      rethrow;
    }
    // A 200 without it is not the backend's (a captive portal, say) and
    // proves nothing was stored.
    final body = asJsonObject(response.data);
    final stored = body['alias'];
    if (!body.containsKey('alias') || stored is! String?) {
      throw const ServerApiException(
        debugDetail: 'missing or invalid field "alias"',
      );
    }
    return stored;
  });
}
