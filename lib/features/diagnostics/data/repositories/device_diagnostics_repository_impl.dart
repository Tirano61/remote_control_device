import 'package:remote_control_device/core/network/api_exception.dart';
import 'package:remote_control_device/core/session/device_token_store.dart';
import 'package:remote_control_device/features/device/data/network/authenticated_device_request.dart';
import 'package:remote_control_device/features/device/data/repositories/failure_mapper.dart';
import 'package:remote_control_device/features/diagnostics/data/datasources/device_diagnostics_remote_data_source.dart';
import 'package:remote_control_device/features/diagnostics/data/models/device_diagnostics_request_model.dart';
import 'package:remote_control_device/features/diagnostics/data/network/diagnostics_rate_limit.dart';
import 'package:remote_control_device/features/diagnostics/domain/entities/device_diagnostics.dart';
import 'package:remote_control_device/features/diagnostics/domain/entities/diagnostics_publication.dart';
import 'package:remote_control_device/features/diagnostics/domain/repositories/device_diagnostics_repository.dart';

/// Publishes through the same [AuthenticatedDeviceRequest] as every other
/// device-authenticated call, so an expired Device JWT costs one shared
/// renewal and one repeat, and a refused credential ends where it always ends:
/// reported once, applied by the session.
///
/// It adds one rule of its own: **a publication is only ever sent under the
/// authorisation it started under.** The token store's `epoch` moves every
/// time authorisation is withdrawn (a refusal, a stop, a new attempt, a new
/// enrollment); it is read before the first send and checked again before
/// each one, the repeat after a renewal included. If it moved, or there is no
/// Device JWT at all, nothing is sent and the outcome is
/// [DiagnosticsNotSent]. Diagnostics never start a login of their own on a
/// device that is not authorised — the renewal only runs for a `401` answered
/// to a request that did leave, as on every other route.
class DeviceDiagnosticsRepositoryImpl implements DeviceDiagnosticsRepository {
  const DeviceDiagnosticsRepositoryImpl({
    required DeviceDiagnosticsRemoteDataSource remoteDataSource,
    required AuthenticatedDeviceRequest authenticatedRequest,
    required DeviceTokenStore tokenStore,
  }) : _remoteDataSource = remoteDataSource,
       _authenticatedRequest = authenticatedRequest,
       _tokenStore = tokenStore;

  final DeviceDiagnosticsRemoteDataSource _remoteDataSource;
  final AuthenticatedDeviceRequest _authenticatedRequest;
  final DeviceTokenStore _tokenStore;

  @override
  Future<DiagnosticsPublication> publish(DeviceDiagnostics diagnostics) async {
    final epoch = _tokenStore.epoch;
    final request = DeviceDiagnosticsRequestModel(diagnostics);
    try {
      final receipt = await _authenticatedRequest.run(() {
        if (!_tokenStore.hasToken || _tokenStore.epoch != epoch) {
          throw const _AuthorisationWithdrawn();
        }
        return _remoteDataSource.publish(request);
      });
      return DiagnosticsPublished(sent: diagnostics, applied: receipt.applied);
    } on _AuthorisationWithdrawn {
      return const DiagnosticsNotSent();
    } on DiagnosticsRateLimitedException catch (limit) {
      return DiagnosticsRateLimited(limit.retryAfter);
    } on ApiException catch (exception) {
      return DiagnosticsFailed(mapApiException(exception));
    }
  }
}

/// Thrown inside the request closure — before anything is sent — when the
/// authorisation the publication started under is gone. Never leaves this
/// file.
final class _AuthorisationWithdrawn implements Exception {
  const _AuthorisationWithdrawn();
}
