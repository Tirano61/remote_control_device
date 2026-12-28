import 'package:remote_control_device/core/error/failures.dart';
import 'package:remote_control_device/core/network/api_exception.dart';
import 'package:remote_control_device/core/result/result.dart';
import 'package:remote_control_device/core/session/device_token_store.dart';
import 'package:remote_control_device/features/device/data/datasources/device_alias_remote_data_source.dart';
import 'package:remote_control_device/features/device/data/datasources/device_auth_remote_data_source.dart';
import 'package:remote_control_device/features/device/data/network/authenticated_device_request.dart';
import 'package:remote_control_device/features/device/data/repositories/failure_mapper.dart';
import 'package:remote_control_device/features/device/domain/entities/device_alias_save.dart';
import 'package:remote_control_device/features/device/domain/entities/device_identity.dart';
import 'package:remote_control_device/features/device/domain/repositories/device_alias_repository.dart';

/// Goes through the same [AuthenticatedDeviceRequest] as every other
/// device-authenticated call: an expired Device JWT costs one shared renewal
/// and one repeat. Like the inventory, it is only sent under the authorisation
/// it started under (the token store's `epoch`).
class DeviceAliasRepositoryImpl implements DeviceAliasRepository {
  const DeviceAliasRepositoryImpl({
    required DeviceAliasRemoteDataSource aliasDataSource,
    required DeviceAuthRemoteDataSource authDataSource,
    required AuthenticatedDeviceRequest authenticatedRequest,
    required DeviceTokenStore tokenStore,
  }) : _aliasDataSource = aliasDataSource,
       _authDataSource = authDataSource,
       _authenticatedRequest = authenticatedRequest,
       _tokenStore = tokenStore;

  final DeviceAliasRemoteDataSource _aliasDataSource;
  final DeviceAuthRemoteDataSource _authDataSource;
  final AuthenticatedDeviceRequest _authenticatedRequest;
  final DeviceTokenStore _tokenStore;

  @override
  Future<DeviceAliasAnswer> save(String? alias) async {
    try {
      return DeviceAliasStored(
        await _run(() => _aliasDataSource.save(alias)),
      );
    } on _AuthorisationWithdrawn {
      return const DeviceAliasRefused(AuthFailure());
    } on DeviceAliasRateLimitedException catch (limit) {
      return DeviceAliasRateLimited(limit.retryAfter);
    } on ApiException catch (exception) {
      return _mayHaveArrived(exception)
          ? const DeviceAliasUnanswered()
          : DeviceAliasRefused(mapApiException(exception));
    }
  }

  @override
  Future<Result<DeviceIdentity>> readIdentity() async {
    try {
      final model = await _run(_authDataSource.checkStatus);
      return Ok(model.toEntity());
    } on _AuthorisationWithdrawn {
      return const Err(AuthFailure());
    } on ApiException catch (exception) {
      return Err(mapApiException(exception));
    }
  }

  Future<T> _run<T>(Future<T> Function() request) {
    final epoch = _tokenStore.epoch;
    return _authenticatedRequest.run(() {
      if (!_tokenStore.hasToken || _tokenStore.epoch != epoch) {
        throw const _AuthorisationWithdrawn();
      }
      return request();
    });
  }

  /// Whether the change may have been stored in spite of [exception]. A 4xx is
  /// an answer: nothing was. So is a failed renewal, which follows the `401`
  /// the change itself got.
  static bool _mayHaveArrived(ApiException exception) => switch (exception) {
    NetworkApiException() || UnexpectedRedirectApiException() => true,
    ServerApiException(:final statusCode) =>
      statusCode == null || statusCode < 400 || statusCode >= 500,
    UnauthorizedApiException() ||
    DeviceCredentialRejectedApiException() ||
    BadRequestApiException() ||
    NotFoundApiException() ||
    ConflictApiException() ||
    TokenRenewalApiException() => false,
  };
}

/// Thrown before anything is sent. Never leaves this file.
final class _AuthorisationWithdrawn implements Exception {
  const _AuthorisationWithdrawn();
}
