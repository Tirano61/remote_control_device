import 'package:dio/dio.dart';
import 'package:remote_control_device/core/network/api_client.dart';
import 'package:remote_control_device/core/network/device_auth_interceptor.dart';
import 'package:remote_control_device/features/application_inventory/data/models/application_inventory_request_model.dart';
import 'package:remote_control_device/features/application_inventory/data/network/applications_refusals.dart';
import 'package:remote_control_device/features/application_inventory/domain/entities/application_inventory.dart';
import 'package:remote_control_device/features/device/data/models/json_parsing.dart';

abstract interface class DeviceApplicationsRemoteDataSource {
  /// Whether the backend applied it. Throws
  /// [ApplicationsRateLimitedException], [ApplicationsUnknownPackageException],
  /// or an `ApiException` for every other failure.
  Future<bool> report(ApplicationInventory inventory);
}

class DeviceApplicationsRemoteDataSourceImpl
    implements DeviceApplicationsRemoteDataSource {
  const DeviceApplicationsRemoteDataSourceImpl(this._client);

  /// Device JWT required. The device is the token's; the body names none.
  static const String path = '/device/applications';

  final ApiClient _client;

  @override
  Future<bool> report(ApplicationInventory inventory) =>
      ApiClient.guard(() async {
        final Response<dynamic> response;
        try {
          response = await _client.dio.put<dynamic>(
            path,
            data: ApplicationInventoryRequestModel(inventory).toJson(),
            options: Options(extra: DeviceAuthInterceptor.requiresDeviceAuth),
          );
        } on DioException catch (error) {
          final refusal = applicationsRefusal(
            error,
            sent: {for (final app in inventory.applications) app.packageId},
          );
          if (refusal != null) throw refusal;
          rethrow;
        }
        // A 200 without it is not the backend's (a captive portal, say) and
        // proves nothing was stored.
        return asJsonObject(response.data).requireBool('applied');
      });
}
