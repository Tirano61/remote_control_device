import 'package:remote_control_device/core/network/api_exception.dart';
import 'package:remote_control_device/core/session/device_token_store.dart';
import 'package:remote_control_device/features/application_inventory/data/datasources/device_applications_remote_data_source.dart';
import 'package:remote_control_device/features/application_inventory/data/network/applications_refusals.dart';
import 'package:remote_control_device/features/application_inventory/domain/entities/application_inventory.dart';
import 'package:remote_control_device/features/application_inventory/domain/entities/inventory_report.dart';
import 'package:remote_control_device/features/application_inventory/domain/repositories/device_applications_repository.dart';
import 'package:remote_control_device/features/device/data/network/authenticated_device_request.dart';
import 'package:remote_control_device/features/device/data/repositories/failure_mapper.dart';

/// Reports through the same [AuthenticatedDeviceRequest] as every other
/// device-authenticated call: an expired Device JWT costs one shared renewal
/// and one repeat.
///
/// Like diagnostics, an inventory is only sent under the authorisation it
/// started under: the token store's `epoch` is checked before each send, the
/// repeat after a renewal included.
class DeviceApplicationsRepositoryImpl implements DeviceApplicationsRepository {
  const DeviceApplicationsRepositoryImpl({
    required DeviceApplicationsRemoteDataSource remoteDataSource,
    required AuthenticatedDeviceRequest authenticatedRequest,
    required DeviceTokenStore tokenStore,
  }) : _remoteDataSource = remoteDataSource,
       _authenticatedRequest = authenticatedRequest,
       _tokenStore = tokenStore;

  final DeviceApplicationsRemoteDataSource _remoteDataSource;
  final AuthenticatedDeviceRequest _authenticatedRequest;
  final DeviceTokenStore _tokenStore;

  @override
  Future<InventoryReport> report(ApplicationInventory inventory) async {
    final epoch = _tokenStore.epoch;
    try {
      final applied = await _authenticatedRequest.run(() {
        if (!_tokenStore.hasToken || _tokenStore.epoch != epoch) {
          throw const _AuthorisationWithdrawn();
        }
        return _remoteDataSource.report(inventory);
      });
      return InventoryProcessed(applied: applied);
    } on _AuthorisationWithdrawn {
      return const InventoryNotSent();
    } on ApplicationsRateLimitedException catch (limit) {
      return InventoryRateLimited(limit.retryAfter);
    } on ApplicationsUnknownPackageException catch (refusal) {
      return InventoryPackagesUnknown(refusal.packageIds);
    } on ApiException catch (exception) {
      return InventoryFailed(mapApiException(exception));
    }
  }
}

/// Thrown before anything is sent. Never leaves this file.
final class _AuthorisationWithdrawn implements Exception {
  const _AuthorisationWithdrawn();
}
