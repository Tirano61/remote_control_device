import 'package:dio/dio.dart';
import 'package:remote_control_device/core/network/api_client.dart';
import 'package:remote_control_device/core/network/api_exception.dart';
import 'package:remote_control_device/core/network/device_auth_interceptor.dart';
import 'package:remote_control_device/features/webrtc/data/models/ice_configuration_model.dart';
import 'package:remote_control_device/features/webrtc/data/network/ice_configuration_rate_limit.dart';

abstract interface class IceConfigurationRemoteDataSource {
  /// Throws [IceConfigurationRateLimitedException] for the contract's `429`,
  /// and an [ApiException] for every other failure — a `ServerApiException`
  /// with no status for a `200` that is not the documented response.
  Future<IceConfigurationModel> fetch(
    String remoteSessionId, {
    CancelToken? cancelToken,
  });
}

class IceConfigurationRemoteDataSourceImpl
    implements IceConfigurationRemoteDataSource {
  const IceConfigurationRemoteDataSourceImpl(this._client);

  /// Device JWT required. The device is the token's; the path names the
  /// session, and nothing else is sent.
  static String path(String remoteSessionId) =>
      '/device/remote-sessions/${Uri.encodeComponent(remoteSessionId)}'
      '/ice-config';

  final ApiClient _client;

  @override
  Future<IceConfigurationModel> fetch(
    String remoteSessionId, {
    CancelToken? cancelToken,
  }) => ApiClient.guard(() async {
    final Response<dynamic> response;
    try {
      response = await _client.dio.get<dynamic>(
        path(remoteSessionId),
        options: Options(extra: DeviceAuthInterceptor.requiresDeviceAuth),
        cancelToken: cancelToken,
      );
    } on DioException catch (error) {
      // Decided here, where the route is known: the code only means something
      // as an answer to this endpoint.
      final retryAfter = iceConfigurationRetryAfter(error);
      if (retryAfter != null) {
        throw IceConfigurationRateLimitedException(retryAfter);
      }
      if (error.error is FormatException) {
        // A body cut short or not JSON at all. Not a network failure, and the
        // exception itself is dropped: it quotes the text it could not read.
        throw const ServerApiException(debugDetail: 'response is not JSON');
      }
      rethrow;
    }
    return iceConfigurationFromBody(response.data);
  });
}
