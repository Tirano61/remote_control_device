import 'package:dio/dio.dart';
import 'package:remote_control_device/core/network/api_client.dart';
import 'package:remote_control_device/core/network/device_auth_interceptor.dart';
import 'package:remote_control_device/features/device/data/models/json_parsing.dart';
import 'package:remote_control_device/features/diagnostics/data/models/device_diagnostics_receipt_model.dart';
import 'package:remote_control_device/features/diagnostics/data/models/device_diagnostics_request_model.dart';
import 'package:remote_control_device/features/diagnostics/data/network/diagnostics_rate_limit.dart';

abstract interface class DeviceDiagnosticsRemoteDataSource {
  /// Throws [DiagnosticsRateLimitedException] for the contract's `429`, and an
  /// `ApiException` for every other failure.
  Future<DeviceDiagnosticsReceiptModel> publish(
    DeviceDiagnosticsRequestModel request,
  );
}

class DeviceDiagnosticsRemoteDataSourceImpl
    implements DeviceDiagnosticsRemoteDataSource {
  const DeviceDiagnosticsRemoteDataSourceImpl(this._client);

  /// Device JWT required. The device is the token's; the body names none.
  static const String publishPath = '/device/diagnostics';

  final ApiClient _client;

  @override
  Future<DeviceDiagnosticsReceiptModel> publish(
    DeviceDiagnosticsRequestModel request,
  ) => ApiClient.guard(() async {
    final Response<dynamic> response;
    try {
      response = await _client.dio.post<dynamic>(
        publishPath,
        data: request.toJson(),
        options: Options(extra: DeviceAuthInterceptor.requiresDeviceAuth),
      );
    } on DioException catch (error) {
      // Decided here, where the route is known: the code only means something
      // as an answer to this endpoint.
      final retryAfter = diagnosticsRetryAfter(error);
      if (retryAfter != null) {
        throw DiagnosticsRateLimitedException(retryAfter);
      }
      rethrow;
    }
    return DeviceDiagnosticsReceiptModel.fromJson(asJsonObject(response.data));
  });
}
